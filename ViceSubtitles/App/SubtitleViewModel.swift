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
    /// 电台中/英文名拆分（V4 两行排版 + 主题色/logo 按英文名匹配）。
    @Published private(set) var stationNameZH: String?
    @Published private(set) var stationNameEN: String?
    @Published private(set) var contentTitle: String?
    @Published private(set) var libraryKind: LibraryKind?
    /// 警察对讲当前机构（地点关键词命中切换，未命中粘性保留，默认 VCPD）。
    @Published private(set) var policeAgency: PoliceAgency = .viceCity
    @Published private(set) var inputLevel: Float = 0
    @Published private(set) var subtitleDatabaseReady = false
    /// 最近一次引擎诊断快照（诊断页实时分数/状态）。
    @Published private(set) var lastDiagnostic: RecognitionDiagnostic?

    /// 诊断日志（导出调参用，见 Diagnostics/DiagnosticLog.swift）。
    let diagnosticLog = DiagnosticLog.shared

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
    /// 最近确认的电台英文名：广告/新闻/映射不到的歌保留它，
    /// 映射到的歌与 DJ 串场会更新它（切台跟随，V4）。
    private var lastRadioStationEN: String?
    private var lastRadioStationZH: String?
    /// 上次被筛选过滤的内容键，日志去重（避免每 step 刷屏）。
    private var lastFilteredKey: String?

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
        // 识别源筛选（全部/基础包/警用）：不符的匹配直接忽略，
        // 保留上一行字幕；识别中切换设置即时生效。
        let recognitionSource = RecognitionSource(
            rawValue: UserDefaults.standard.string(
                forKey: "settings.recognitionSource") ?? "") ?? .all
        guard recognitionSource.accepts(match.library) else {
            logFiltered(match, reason: "识别源=\(recognitionSource.displayName)")
            return
        }

        // 真引擎事件带 trackN，按库查对应字幕库；Mock 演示无 trackN，
        // 走内置演示字幕。
        let store = match.trackN != nil ? subtitleStores[match.library] : nil

        // 轨信息（电台名/标题/类别）：引擎不返回，查字幕库 tracks 表。
        let info = match.trackN.flatMap { store?.trackInfo(trackN: $0) }
        var title = match.title ?? info?.title
        var displayEN: String?
        var displayZH: String?

        switch match.library {
        case .radio:
            // 广告/新闻多台共用，tracks 里的 station_en 不可信：
            // 不更新电台，保留上一确认电台（无则显示未识别）。
            if info?.category == "advert" || info?.category == "news" {
                displayEN = lastRadioStationEN
                displayZH = lastRadioStationZH
            } else if let en = info?.stationNameEN ?? match.stationName {
                let split = StationNames.splitName(
                    english: en, chinese: info?.stationNameZH)
                displayEN = split.en
                displayZH = split.zh
            } else {
                displayEN = lastRadioStationEN
                displayZH = lastRadioStationZH
            }
        case .music:
            // 歌曲查 radio 库 DJ 介绍片段 slug 映射所属电台，
            // 切台后新歌立即带出新电台名/图标，不再卡上一台。
            // 跨台同名歌（4 首）优先与上一电台一致的候选；
            // 映射不到（包内无介绍片段）保留上一电台。
            let candidates = title.map {
                subtitleStores[.radio]?.stations(forSongTitle: $0) ?? []
            } ?? []
            let chosen = candidates.first { $0 == lastRadioStationEN }
                ?? candidates.first
            if let chosen {
                let split = StationNames.splitName(english: chosen, chinese: nil)
                displayEN = split.en
                displayZH = split.zh
            } else {
                displayEN = lastRadioStationEN
                displayZH = lastRadioStationZH
            }
        case .police:
            displayZH = "警察对讲"
        case .npc:
            displayEN = lastRadioStationEN
            displayZH = lastRadioStationZH
        }
        if title == nil { title = info?.title }

        // 电台/频道筛选（nil=全部）：只显示指定频道。
        // 警用对讲不属于任何频道，设了筛选时一并过滤；
        // 广告/新闻/NPC 沿用上一确认电台判断（切台后由 DJ/歌曲纠正）。
        if let filterEN = UserDefaults.standard.string(
                forKey: "settings.stationFilterEN"),
           !filterEN.trimmingCharacters(in: .whitespaces).isEmpty {
            let passes = match.library != .police
                && displayEN.map {
                    StationNames.normalizedKey($0)
                        == StationNames.normalizedKey(filterEN)
                } == true
            guard passes else {
                logFiltered(
                    match,
                    reason: "频道筛选=\(filterEN)，当前=\(displayEN ?? "未识别")")
                if isRecognizing {
                    statusText = "筛选中：只看 \(StationNames.chineseName(for: filterEN) ?? filterEN)"
                }
                return
            }
        }

        // 通过筛选才提交状态与上一电台记忆。
        currentMatch = match
        libraryKind = match.library
        if match.library == .radio || match.library == .music,
           let displayEN {
            lastRadioStationEN = displayEN
            lastRadioStationZH = displayZH
        }
        lastFilteredKey = nil
        if isRecognizing, statusText.hasPrefix("筛选中") {
            statusText = engineKind == .mock
                ? "演示识别中（Mock 引擎，麦克风电平为真实输入）" : "识别中"
        }
        let stationName: String? = {
            switch (displayZH, displayEN) {
            case let (zh?, en?) where zh != en: return "\(zh)（\(en)）"
            case let (zh?, _): return zh
            case let (_, en?): return en
            default: return nil
            }
        }()
        stationNameZH = displayZH
        stationNameEN = displayEN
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

        // 警察对讲：当前行地点关键词 → 切换警徽机构；
        // 当前行未命中时看前后行（调度常先报地点再报案情），
        // 都未命中保留上一个机构，不闪回默认。
        if match.library == .police {
            let candidates = [current] + lines
            for line in candidates.compactMap({ $0 }) {
                if let agency = PoliceAgency.match(
                    textEN: line.textEN, textZH: line.textZH) {
                    if agency != policeAgency {
                        policeAgency = agency
                        diagnosticLog.log(
                            "POLICE", "机构切换 \(agency.nameZH)（\(agency.nameEN)）")
                    }
                    break
                }
            }
        }

        if let current, let index = lines.firstIndex(of: current) {
            previousLine = index > 0 ? lines[index - 1] : nil
            nextLine = index + 1 < lines.count ? lines[index + 1] : nil
        } else {
            previousLine = nil
            nextLine = nil
        }
    }

    /// 被识别源/频道筛选过滤的匹配：只记日志（去重），不更新字幕。
    private func logFiltered(_ match: RecognitionMatch, reason: String) {
        let key = "\(match.library.rawValue):\(match.trackN ?? -1):\(reason)"
        guard key != lastFilteredKey else { return }
        lastFilteredKey = key
        diagnosticLog.log("FILTER", "已过滤 \(match.contentID) \(reason)")
    }
}
