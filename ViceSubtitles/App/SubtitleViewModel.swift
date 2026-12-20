import Foundation

/// 识别引擎选择：Mock 演示 / Native 真引擎（C++ 指纹引擎，需基础资源包）。
enum EngineKind: String, CaseIterable, Identifiable {
    case mock
    case native

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mock: return "Mock 演示引擎"
        case .native: return "C++ 指纹引擎"
        }
    }
}

/// 主界面状态与识别流水线编排：
/// AudioCapture(PCM 帧) -> RecognitionEngine(匹配事件)
/// -> SubtitleStore(按 library+trackN+offset 查字幕) -> UI。
final class SubtitleViewModel: ObservableObject {
    // MARK: - UI 状态

    @Published private(set) var isRecognizing = false
    @Published private(set) var statusText = "未开始"
    @Published private(set) var currentMatch: RecognitionMatch?
    @Published private(set) var currentLine: SubtitleLine?
    @Published private(set) var previousLine: SubtitleLine?
    @Published private(set) var nextLine: SubtitleLine?
    @Published private(set) var stationName: String?
    @Published private(set) var contentTitle: String?
    @Published private(set) var libraryKind: LibraryKind?
    @Published private(set) var inputLevel: Float = 0
    @Published private(set) var subtitleDatabaseReady = false
    /// 最近一次引擎诊断快照（诊断页实时分数/状态）。
    @Published private(set) var lastDiagnostic: RecognitionDiagnostic?

    /// 诊断日志（导出调参用，见 Diagnostics/DiagnosticLog.swift）。
    let diagnosticLog = DiagnosticLog()

    /// 切换引擎需在停止状态下进行（识别中切换会被忽略并提示）。
    @Published var engineKind: EngineKind = .mock {
        didSet {
            if isRecognizing {
                engineKind = oldValue
                statusText = "识别中不能切换引擎，请先停止。"
            }
        }
    }

    // MARK: - 组件

    private let audioCapture = AudioCapture()
    private var engine: RecognitionEngine?
    /// radio/music/npc 各一份字幕库（资源包未下载时为空）。
    private var subtitleStores: [LibraryKind: SubtitleStore] = [:]

    init() {
        reloadSubtitleStore()
    }

    // MARK: - 启停识别

    func toggleRecognition() {
        if isRecognizing {
            stopRecognition()
        } else {
            startRecognition()
        }
    }

    func startRecognition() {
        guard !isRecognizing else { return }
        statusText = "正在准备…"

        let engine: RecognitionEngine
        switch engineKind {
        case .mock:
            engine = MockRecognitionEngine()
        case .native:
            engine = NativeRecognitionEngine()
        }
        self.engine = engine
        engine.onMatch = { [weak self] match in
            // 引擎回调可在任意队列，统一切主线程更新 UI。
            DispatchQueue.main.async {
                self?.handleMatch(match)
            }
        }
        engine.onDiagnostic = { [weak self] diagnostic in
            // 日志在回调队列直接写（DiagnosticLog 线程安全），
            // UI 状态切主线程。
            self?.diagnosticLog.logDiagnostic(diagnostic)
            DispatchQueue.main.async {
                self?.lastDiagnostic = diagnostic
            }
        }
        diagnosticLog.log(
            "ENGINE",
            "准备识别 引擎=\(engineKind.displayName) 字幕库就绪=\(subtitleDatabaseReady)"
        )

        do {
            try engine.prepare()
            if let native = engine as? NativeRecognitionEngine, let warning = native.lastWarning {
                diagnosticLog.log("ENGINE", "警告：\(warning)")
            }
        } catch {
            statusText = error.localizedDescription
            diagnosticLog.log("ERROR", "引擎准备失败：\(error.localizedDescription)")
            self.engine = nil
            return
        }

        Task { @MainActor in
            let granted = await self.audioCapture.requestPermission()
            guard granted else {
                self.diagnosticLog.log("ERROR", "麦克风权限被拒绝")
                self.statusText = AudioCaptureError.microphonePermissionDenied.localizedDescription
                engine.stop()
                self.engine = nil
                return
            }
            self.audioCapture.onPCMFrame = { [weak engine] pcm, sampleRate in
                engine?.feed(pcm: pcm, sampleRate: sampleRate)
            }
            do {
                try self.audioCapture.start()
                try engine.start()
                self.isRecognizing = true
                self.diagnosticLog.log("ENGINE", "识别已开始 采样率=\(Int(AudioCapture.targetSampleRate))Hz 单声道")
                self.statusText = self.engineKind == .mock
                    ? "演示识别中（Mock 引擎，麦克风电平为真实输入）"
                    : "识别中"
                self.observeInputLevel()
            } catch {
                self.audioCapture.stop()
                engine.stop()
                self.engine = nil
                self.diagnosticLog.log("ERROR", "启动识别失败：\(error.localizedDescription)")
                self.statusText = error.localizedDescription
            }
        }
    }

    func stopRecognition() {
        levelTimer?.invalidate()
        levelTimer = nil
        audioCapture.stop()
        engine?.stop()
        engine = nil
        isRecognizing = false
        inputLevel = 0
        lastDiagnostic = nil
        lastLoggedStationKey = nil
        diagnosticLog.log("ENGINE", "识别已停止")
        statusText = "已停止"
    }

    // MARK: - 字幕库

    /// 资源包导入完成/删除后调用，重新定位并打开三库 subtitles.sqlite。
    func reloadSubtitleStore() {
        var stores: [LibraryKind: SubtitleStore] = [:]
        var located = AppPaths.locateBasePacks()
        if let police = AppPaths.locatePacks(
            in: AppPaths.packDirectory(for: .police))[.police] {
            located[.police] = police
        }
        for (library, files) in located {
            if let store = try? SubtitleStore(databaseURL: files.subtitleDatabaseURL, library: library) {
                stores[library] = store
            }
        }
        subtitleStores = stores
        subtitleDatabaseReady = [.radio, .music, .npc].allSatisfy { stores[$0] != nil }
    }

    // MARK: - 内部

    private var levelTimer: Timer?
    /// 电平日志节流计数：0.15s 一 tick，每 7 tick（约 1s）写一条。
    private var levelLogTick = 0
    /// 上次写入日志的认出内容键（库:轨:台名），变化才写 MATCH 行。
    private var lastLoggedStationKey: String?
    /// 最近识别到的电台名：放歌锁音乐库时头部保留电台名/台标（歌手名进标题）。
    private var lastRadioStationName: String?

    private func observeInputLevel() {
        levelTimer?.invalidate()
        levelLogTick = 0
        // AudioCapture 的 inputLevel 已在主线程更新，这里定时同步到 UI 状态。
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isRecognizing {
                self.inputLevel = self.audioCapture.inputLevel
                self.levelLogTick += 1
                if self.levelLogTick % 7 == 0 {
                    self.diagnosticLog.logInputLevel(
                        uiLevel: self.inputLevel,
                        engineLevelDb: self.lastDiagnostic?.levelDb
                    )
                }
            }
        }
    }

    private func handleMatch(_ match: RecognitionMatch) {
        currentMatch = match
        libraryKind = match.library

        // 真引擎事件带 trackN，按库查对应字幕库；Mock 演示无 trackN，
        // 走内置演示字幕。
        let store = match.trackN != nil ? subtitleStores[match.library] : nil

        // 电台名/标题：优先引擎返回，缺失时查字幕库 tracks 表补齐。
        var stationName = match.stationName
        var title = match.title
        if stationName == nil || title == nil,
           let trackN = match.trackN,
           let info = store?.trackInfo(trackN: trackN) {
            stationName = stationName ?? info.stationName
            title = title ?? info.title
        }
        // 引擎直接返回的英文电台名查译名表补中文（字幕库返回的已格式化，
        // 含中文会被 StationNames 原样放行；music/npc 不翻译）。
        if match.library == .radio, let raw = stationName {
            stationName = StationNames.displayName(forRawName: raw)
            lastRadioStationName = stationName
        }
        // 放歌锁音乐库：stationName 实为歌手名，头部保留最近电台名/台标。
        if match.library == .music {
            if title == nil { title = stationName }
            // 无最近电台时头部留空显示「尚未识别到电台」，不用歌名冒充电台。
            stationName = lastRadioStationName
        }
        // 警用库 tracks 无台名/标题，头部固定显示「警察对讲」。
        if match.library == .police, stationName == nil {
            stationName = "警察对讲"
        }
        self.stationName = stationName
        self.contentTitle = title

        // 认出内容变化才写日志（同一轨连续 step 不刷屏）。
        let stationKey = "\(match.library.rawValue):\(match.trackN ?? -1):\(stationName ?? "")"
        if stationKey != lastLoggedStationKey {
            lastLoggedStationKey = stationKey
            diagnosticLog.logStationChange(
                stationName: stationName,
                library: match.library,
                trackN: match.trackN,
                title: title
            )
        }

        // 当前字幕行 + 前后行：优先真实字幕库，无库时用内置演示字幕。
        let lines: [SubtitleLine]
        if let store, let trackN = match.trackN {
            lines = store.lines(trackN: trackN, around: match.offsetSeconds)
        } else {
            lines = SampleSubtitles.lines(for: match.contentID)
        }
        // 活跃行：最后一个 a <= offset 且 offset < b（SubtitleStore.line）；
        // 落在行间空隙时保留最近上一行，避免 UI 闪空。
        let current = match.trackN.flatMap { store?.line(trackN: $0, at: match.offsetSeconds) }
            ?? lines.last { $0.startSeconds <= match.offsetSeconds }
            ?? SampleSubtitles.line(contentID: match.contentID, at: match.offsetSeconds)

        currentLine = current
        if let current, let index = lines.firstIndex(of: current) {
            previousLine = index > 0 ? lines[index - 1] : nil
            nextLine = index + 1 < lines.count ? lines[index + 1] : nil
        } else {
            previousLine = nil
            nextLine = nil
        }
    }
}
