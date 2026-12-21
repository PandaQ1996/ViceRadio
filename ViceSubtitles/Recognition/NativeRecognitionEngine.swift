import Foundation

/// 真识别引擎：经 ObjC++ 桥（Native/VSEngineBridge）调用移植自开源安卓
/// 项目 cuicui-V5/gtavi-radio-zh-android 的 C++ 指纹引擎
/// （源码在 Native/Engine/，来源与授权见 Engine/NOTICE）。
///
/// 数据流与线程模型（与上游 RecognitionController 对齐）：
/// - prepare()（主线程）：在 Documents/ResourcePacks/base/ 下递归定位
///   radio/music/npc 三库（层级容错，见 AppPaths.locateBasePacks），
///   逐库打开 fp_index.bin + 读 subtitles.sqlite 的 durations 喂索引，
///   建 session（22050 Hz 单声道）-> configure(minVotes=9, margin=1.55)
///   -> configureAdvanced(极限高敏/自动多麦) -> 挂 npc conversations.bin。
///   资源包缺失时抛错明确提示先下载，不崩溃。
/// - feed()（音频采集队列，单生产者）：PCM 直推引擎 SPSC ring，非阻塞。
/// - worker 队列定时 step（420ms，极限高敏节拍；上游警用 250/极限 420/
///   否则 500）：快照 LOCKED 且有轨号时映射成 RecognitionMatch 回调。
///   非 LOCKED 不发事件（与上游 UI 一致：未锁定不显示字幕）；
///   位置插值/单调钳位一期不做，靠 420ms 节拍刷新，真机再评估。
/// - stop()：停 worker 定时器并等当前 step 跑完，reset 引擎状态；
///   索引/session 保留，可再次 start。销毁顺序：上层先停采集（feed），
///   再 stop 本引擎，最后释放。
final class NativeRecognitionEngine: RecognitionEngine {
    var onMatch: ((RecognitionMatch) -> Void)?
    var onDiagnostic: ((RecognitionDiagnostic) -> Void)?

    /// 最近一次 step 快照（诊断/调试展示用，worker 队列写入）。
    private(set) var lastSnapshot: VSStepSnapshot?
    /// 非致命警告（如 conversations.bin 挂载失败已降级），prepare 后可读。
    private(set) var lastWarning: String?

    private(set) var isReady = false

    /// 基础库顺序固定 radio/music/npc；警用库启用时逻辑下标为 3
    /// （上游 police 不进 session indices，单独 attach，libIndex 回报 3）。
    private static let libraryOrder: [LibraryKind] = [.radio, .music, .npc]
    /// 本次 prepare 实际启用的库序列（含 police 时末尾追加），libIndex 按此映射。
    private var activeLibraryOrder: [LibraryKind] = [.radio, .music, .npc]
    /// 采集格式（与 AudioCapture.targetSampleRate 对齐）：22050 单声道，
    /// 引擎内部重采样到 11025 Hz 做指纹匹配。
    private static let inputSampleRate = 22050
    private static let inputChannels = 1
    /// step 节拍：极限高敏 420ms（上游节拍，落在 250-500ms 区间）。
    private static let stepInterval: TimeInterval = 0.25

    private var indices: [VSFingerprintIndex] = []
    private var session: VSEngineSession?
    /// prepare 时打开的字幕库（读 durations 用；保留供上层复用查字幕）。
    private(set) var subtitleStores: [LibraryKind: SubtitleStore] = [:]

    private let workerQueue = DispatchQueue(label: "com.pandaq.vicesubtitles.recognition-worker")
    private var stepTimer: DispatchSourceTimer?
    private let stateLock = NSLock()
    private var isRunning = false

    // MARK: - 生命周期

    func prepare() throws {
        if isReady { return }

        let located = AppPaths.locateBasePacks()
        let missing = Self.libraryOrder.filter { located[$0] == nil }
        guard missing.isEmpty else {
            let names = missing.map { "\($0.displayName)（\($0.rawValue)）" }.joined(separator: "、")
            throw RecognitionError.fingerprintDatabaseMissing(
                "基础资源包未就绪，缺失 \(names) 库。请先在「资源包」页下载基础资源包（约 141 MiB）。"
            )
        }

        var openedIndices: [VSFingerprintIndex] = []
        var stores: [LibraryKind: SubtitleStore] = [:]
        for library in Self.libraryOrder {
            // missing 已校验为空，这里必有值；仍用 guard 兜底不 force unwrap。
            guard let files = located[library] else {
                throw RecognitionError.fingerprintDatabaseMissing(
                    "\(library.rawValue) 库文件定位失败，请重新下载基础资源包。"
                )
            }
            let index: VSFingerprintIndex
            do {
                index = try VSFingerprintIndex.open(atPath: files.fingerprintIndexURL.path)
            } catch {
                throw RecognitionError.engineNotReady(
                    "\(library.displayName)指纹索引打开失败：\(error.localizedDescription)"
                )
            }
            let store: SubtitleStore
            do {
                store = try SubtitleStore(databaseURL: files.subtitleDatabaseURL, library: library)
            } catch {
                throw RecognitionError.engineNotReady(
                    "\(library.displayName)字幕库打开失败：\(error.localizedDescription)"
                )
            }
            // durations 1-based 全量载入，建 session 前喂给索引。
            let durations = store.loadTrackDurations()
            index.setTrackDurations(durations.map { NSNumber(value: $0) })
            openedIndices.append(index)
            stores[library] = store
        }

        let session = VSEngineSession(
            indices: openedIndices,
            libRoles: Self.libraryOrder.map { NSNumber(value: $0.engineRole.rawValue) },
            inputSampleRate: Self.inputSampleRate,
            channels: Self.inputChannels
        )
        // V4 提高锁定门槛：上游 minVotes=9/margin=1.55 会把资源包里
        // 没有的歌硬锁到同名/相近歌（如 BABY、Dance With Me 误认）。
        // minVotes=14、margin=1.8，低置信宁可未识别不硬认；
        // coast=12s、silenceDb=-70、micGain=2.5 沿用上游默认。
        session.configure(
            withSilenceDb: -70,
            minVotes: 14,
            margin: 1.8,
            micGain: 2.5,
            broadcastCoastSeconds: 12.0
        )
        session.configureAdvanced(with: .extreme, micPolicy: .autoAdaptive)

        // NPC 对话上下文（conversations.bin）：增强项，挂载失败降级继续。
        lastWarning = nil
        if let conversationsURL = located[.npc]?.conversationsURL {
            do {
                try session.attachNpcConversations(atPath: conversationsURL.path)
            } catch {
                lastWarning = "NPC 对话上下文挂载失败（已降级为无上下文识别）：\(error.localizedDescription)"
            }
        } else {
            lastWarning = "npc 包内未找到 conversations.bin，NPC 对话上下文未启用（不影响基础识别）。"
        }

        // 警用对讲（二期）：开关开启且包已下载才 attach；失败降级不影响基础识别。
        // 识别源选「基础资源包」时不挂载警用库（省内存/算力）；
        // 选「警用无线电」但未开启/未下载时明确警告。
        activeLibraryOrder = Self.libraryOrder
        let recognitionSource = RecognitionSource(
            rawValue: UserDefaults.standard.string(
                forKey: "settings.recognitionSource") ?? "") ?? .all
        let policeEnabled = recognitionSource != .base
            && UserDefaults.standard.bool(forKey: "resourcePacks.policeEnabled")
        if policeEnabled,
           let policeFiles = AppPaths.locatePacks(
               in: AppPaths.packDirectory(for: .police))[.police] {
            do {
                let policeStore = try SubtitleStore(
                    databaseURL: policeFiles.subtitleDatabaseURL, library: .police)
                let durations = policeStore.loadTrackDurations()
                try session.attachPolicePack(
                    withFpIndexPath: policeFiles.fingerprintIndexURL.path,
                    packDirectory: policeFiles.directory.path,
                    durations: durations.map { NSNumber(value: $0) },
                    policeLibIndex: Self.libraryOrder.count
                )
                session.setPoliceEnabled(true)
                stores[.police] = policeStore
                activeLibraryOrder = Self.libraryOrder + [.police]
            } catch {
                lastWarning = "警用包挂载失败（已降级为无警用识别）：\(error.localizedDescription)"
            }
        } else if recognitionSource == .police {
            lastWarning = "识别源为警用无线电，但警用库未开启或资源包未下载，请在「资源包」页开启并下载警用对讲库。"
        } else if policeEnabled {
            lastWarning = "警用库已开启但资源包未下载，请在「资源包」页下载警用对讲库。"
        }

        indices = openedIndices
        subtitleStores = stores
        self.session = session
        isReady = true
    }

    func start() throws {
        guard isReady, let session else {
            throw RecognitionError.engineNotReady("指纹库尚未加载，请先下载基础资源包后重试。")
        }
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRunning else { return }
        session.reset()
        isRunning = true

        let timer = DispatchSource.makeTimerSource(queue: workerQueue)
        timer.schedule(
            deadline: .now() + Self.stepInterval,
            repeating: Self.stepInterval,
            leeway: .milliseconds(50)
        )
        timer.setEventHandler { [weak self] in
            self?.performStep()
        }
        stepTimer = timer
        timer.resume()
    }

    func stop() {
        stateLock.lock()
        let wasRunning = isRunning
        isRunning = false
        let timer = stepTimer
        stepTimer = nil
        stateLock.unlock()

        timer?.cancel()
        if wasRunning {
            // 等正在执行的 step 跑完，避免与 reset/释放并发。
            workerQueue.sync {}
            session?.reset()
        }
    }

    deinit {
        stop()
    }

    // MARK: - 喂音频（采集队列，单生产者）

    func feed(pcm: [Float], sampleRate: Double) {
        guard isRunning, let session, !pcm.isEmpty else { return }
        // session 按 22050 单声道创建；采样率不符直接丢弃
        // （格式变化应销毁重建 session，AudioCapture 固定 22050 不会触发）。
        guard Int(sampleRate.rounded()) == Self.inputSampleRate else { return }
        pcm.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            session.pushInterleavedFloat(baseAddress, frames: buffer.count)
        }
    }

    // MARK: - worker step

    private func performStep() {
        guard isRunning, let session else { return }
        let snapshot = session.step(atTime: ProcessInfo.processInfo.systemUptime)
        lastSnapshot = snapshot

        // 诊断快照每次 step 都发（含未锁定），诊断页/日志靠它调参。
        let diagLibIndex = Int(snapshot.libIndex)
        onDiagnostic?(RecognitionDiagnostic(
            stateText: Self.stateText(snapshot.state),
            isLocked: snapshot.state == .locked,
            library: activeLibraryOrder.indices.contains(diagLibIndex)
                ? activeLibraryOrder[diagLibIndex] : nil,
            trackN: snapshot.trackN > 0 ? Int(snapshot.trackN) : nil,
            positionSeconds: snapshot.posSec,
            confidence: snapshot.confidence,
            votes: Int(snapshot.votes),
            levelDb: snapshot.levelDb,
            matchMs: snapshot.matchMs,
            matchStage: Int(snapshot.matchStage),
            timestamp: Date()
        ))

        // 只在 LOCKED 且有轨号时发事件；SEARCHING/SWITCHING/LOST
        // 不发（上层保留上一行或自行清屏，与上游非 LOCKED 清字幕一致）。
        guard snapshot.state == .locked, snapshot.trackN > 0 else { return }
        let libIndex = Int(snapshot.libIndex)
        guard activeLibraryOrder.indices.contains(libIndex) else { return }
        let library = activeLibraryOrder[libIndex]
        let trackN = Int(snapshot.trackN)

        onMatch?(RecognitionMatch(
            contentID: "\(library.rawValue):\(trackN)",
            library: library,
            trackN: trackN,
            // 延迟补偿：真机实测字幕约滞后 0.2s（2m 距离），位置前移 0.15s 抵消采集+步进延迟。
            offsetSeconds: snapshot.posSec + 0.15,
            confidence: snapshot.confidence,
            votes: Int(snapshot.votes)
        ))
    }

    private static func stateText(_ state: VSRecognitionState) -> String {
        switch state {
        case .searching: return "SEARCHING"
        case .switching: return "SWITCHING"
        case .locked: return "LOCKED"
        case .lost: return "LOST"
        @unknown default: return "UNKNOWN(\(state.rawValue))"
        }
    }

    /// 排空引擎诊断日志（调试展示用；任意线程，内部转 worker 队列串行化）。
    func drainDebugReport() -> String {
        workerQueue.sync { session?.drainDebugReport() ?? "" }
    }
}
