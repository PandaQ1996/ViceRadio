import Foundation

/// 真识别引擎：经 ObjC++ 桥（Native/VSEngineBridge）调用移植自开源安卓
/// 项目 cuicui-V5/gtavi-radio-zh-android 的 C++ 指纹引擎
/// （源码在 Native/Engine/，来源与授权见 Engine/NOTICE）。
///
/// 数据流与线程模型（与上游 RecognitionController 对齐）：
/// - prepare()（主线程）：在 Documents/ResourcePacks/base/ 下递归定位
///   radio/music/npc 三库（层级容错，见 AppPaths.locateBasePacks），
///   逐库打开 fp_index.bin + 读 subtitles.sqlite 的 durations 喂索引，
///   建 session（22050 Hz 单声道）-> configure（见下方调参注释）
///   -> configureAdvanced(极限高敏/自动多麦) -> 挂 npc conversations.bin。
///   资源包缺失时抛错明确提示先下载，不崩溃。prepare 可后台调用。
/// - feed()（音频采集队列，单生产者）：PCM 直推引擎 SPSC ring，非阻塞。
/// - worker 队列定时 step（250ms）：快照 LOCKED 且有轨号时映射成
///   RecognitionMatch 回调。非 LOCKED 不发事件（上层保留上一行）。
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
    /// step 节拍 250ms。2026-12-21 真机日志（16273 步）：匹配耗时
    /// 中位 114.5ms、p90 142.4ms，250ms 节拍下 worker 占用约半，
    /// 步进不是瓶颈；再加密只会叠 CPU/发热并触发引擎 throttle 降级。
    /// 识别慢主因是切台后重新 discovery 的票数门槛与电平偏低（见下）。
    /// 识别参数从 UserDefaults 读取（与 AppSettings 同键）：五档预设 + 三滑杆可调，
    /// 默认 极限+ = 8 票 / 1.45 / 350ms，麦克风 3.5× / -78dB / 0ms。
    private static func settingDouble(_ key: String, _ fallback: Double) -> Double {
        (UserDefaults.standard.object(forKey: key) as? Double) ?? fallback
    }

    private var stepInterval: TimeInterval {
        let ms = Self.settingDouble("settings.stepIntervalMs", 350)
        return min(0.75, max(0.25, ms / 1000.0))
    }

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
                "基础资源包未就绪，缺失 \(names) 库。请先在「资源包」页下载基础资源包（约 143 MiB）。"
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
        // 调参（2026-12-21 真机日志 16273 步）：LOCKED 4485 / LOST 10946，
        // 电平中位 -25.1dB 偏低，锁定票数中位仅 5（靠 continuation/coast
        // 维持），说明 minVotes=14 的 normal discovery 门槛过严——切台后
        // 长时间 LOST、重锁慢。但上游 9/1.55 又会把包里没有的歌硬锁到
        // 同名/相近歌（BABY、Dance With Me 误认，V4 教训）。
        // 取中间值 minVotes=11、margin=1.65：discovery 更易过，
        // margin 仍高于上游防硬认；noisy(>=7 票 2 倍)/low-vote rescue
        // 路径不变。micGain 2.5->3.5（约 +2.9dB）补偿 -25dB 低电平，
        // 极限高敏的软 AGC 兜底防削波。coast/silenceDb 沿用上游。
        // 若真机出现误认回升，先把 margin 往 1.75 回调，不要先加票数。
        // 0.2.0(5)：麦克风参数只对麦克风生效；Xbox 串流用固定 profile（P0 已实测通过的值），
        // 不受界面上的灵敏度档/三滑杆/麦克风滑杆影响。
        let audioChoice = AudioInputChoice(
            rawValue: UserDefaults.standard.string(forKey: "settings.audioInputChoice") ?? "") ?? .microphone
        let usingXboxStream = audioChoice == .xboxStream
        let configuredMinVotes = usingXboxStream
            ? 8 : Int(Self.settingDouble("settings.minVotes", 8).rounded())
        let configuredMargin = usingXboxStream ? 1.45 : Self.settingDouble("settings.margin", 1.45)
        let configuredMicGain = usingXboxStream ? 3.5 : Self.settingDouble("settings.micGain", 3.5)
        let configuredSilenceDb = usingXboxStream ? -78.0 : Self.settingDouble("settings.silenceDb", -78)
        session.configure(
            withSilenceDb: configuredSilenceDb,
            minVotes: max(4, configuredMinVotes),
            margin: configuredMargin,
            micGain: configuredMicGain,
            broadcastCoastSeconds: 12.0
        )
        let preset = RecognitionSensitivityPreset(
            rawValue: UserDefaults.standard.string(forKey: "settings.sensitivityPreset") ?? "")
            ?? .extremePlus
        let sensitivity: VSSensitivityMode = usingXboxStream ? .extreme : preset.sensitivityMode
        let safeMono = usingXboxStream
            ? false
            : (UserDefaults.standard.object(forKey: "settings.micSafeMono") as? Bool ?? false)
        session.configureAdvanced(with: sensitivity,
                                  micPolicy: safeMono ? .safeMono : .autoAdaptive)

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

        // 警用对讲：开关开启且包已下载才 attach；失败降级不影响基础识别。
        // 挂载开销在 prepare（后台队列）：durations 全量扫描 + 索引 mmap；
        // 每 step 警用匹配与基础匹配在引擎 WorkerPool 并行，日志实测
        // 挂载前后匹配中位 115.0->113.7ms，无可测增量，不做逐 step 开关
        // （桥约束 setPoliceEnabled 不得与 step 并发）。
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
        let interval = stepInterval
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(20)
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
            timestamp: Date(),
            candidateCount: Int(snapshot.candCount),
            candidateTopTrackN: snapshot.candTopTrackN > 0 ? Int(snapshot.candTopTrackN) : nil,
            candidateTopVotes: Int(snapshot.candTopVotes),
            candidateRunnerTrackN: snapshot.candRunnerTrackN > 0 ? Int(snapshot.candRunnerTrackN) : nil,
            candidateRunnerVotes: Int(snapshot.candRunnerVotes)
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
            // 延迟补偿：真机实测字幕约滞后 0.2s（2m 距离），位置前移 0.15s 抵消采集+步进延迟；
            // 另加用户可调同步偏移（正数让字幕提前）。
            offsetSeconds: snapshot.posSec + 0.15
                + (UserDefaults.standard.string(forKey: "settings.audioInputChoice")
                    == AudioInputChoice.xboxStream.rawValue
                    ? 0 : Self.settingDouble("settings.syncOffsetMs", 0) / 1000.0),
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
