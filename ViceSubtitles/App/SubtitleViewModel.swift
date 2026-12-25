import Foundation
import UIKit
import Combine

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

/// 识别音频输入源（0.2.0 P0）：麦克风（现有）/ Xbox 串流（xHome 只取音频，实验性）。
enum RecognitionAudioSource {
    case microphone
    case xboxStream
}

/// 0.2.6：叠加条条目（来源标识 + 当前句 + 是否待确认预热；npC 另带说话人标签与配色下标）。
struct DisplayOverlayItem: Identifiable, Equatable {
    let id: String
    let track: DisplayTrack
    let line: SubtitleLine
    let sourceLabel: String
    let isPending: Bool
    /// 仅路人：说话人显示标签（无 speaker 数据时兜底「路人」，不编造角色名）。
    let speaker: String?
    /// 仅路人：按说话人/轨号稳定分色的下标（0..<OverlaySpeakerStyle.paletteCount）。
    let speakerColorIndex: Int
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
    /// 语音间歇（行间空隙/切歌空档/暂时无匹配）：保持上一句弱化显示，
    /// 不弹「正在聆听/检测中」字样；新行到达自动恢复正常亮度。
    @Published private(set) var isSubtitleGap = false
    @Published private(set) var previousLine: SubtitleLine?
    @Published private(set) var nextLine: SubtitleLine?
    @Published private(set) var stationName: String?
    /// 电台中/英文名拆分（V4 两行排版 + 主题色/logo 按英文名匹配）。
    @Published private(set) var stationNameZH: String?
    @Published private(set) var stationNameEN: String?
    /// 广告弱提示（0.1.13，方案 A）：radio 库 advert 轨识别中为 true。
    /// 此时电台名半透明 + 标签行加「广告」chip，不改徽章与状态底；
    /// 非广告轨 / 其他库 / 停止识别即复位，DJ/ident/歌曲回来自动纠台。
    @Published private(set) var isAdBreak = false
    @Published private(set) var contentTitle: String?
    @Published private(set) var libraryKind: LibraryKind?
    /// 警察对讲当前机构（地点关键词命中切换，未命中粘性保留，默认 VCPD）。
    @Published private(set) var policeAgency: PoliceAgency = .viceCity
    /// 警用对讲历史（0.1.17 可滚动历史）：不含当前句，按时间正序，最多保留
    /// 最近 30 条已播报的警用字幕；警用界面可上下滚动翻看更早的句子。
    @Published private(set) var policeHistory: [SubtitleLine] = []
    @Published private(set) var radioHistory: [SubtitleLine] = []
    /// 歌词流上下文（0.1.23）：当前句之前的歌词（同轨/跨轨历史）与之后可预览的同轨歌词。
    @Published private(set) var pastLines: [SubtitleLine] = []
    @Published private(set) var upcomingLines: [SubtitleLine] = []
    private var radioLineHistory: [SubtitleLine] = []
    /// 最近一次被接受的匹配时刻（0.1.23 防歌曲/电台 ident 亚秒交替闪跳）。
    private var lastAcceptedMatchAt: Date?
    private var lastOffsetKey: String?
    private var lastOffsetSeconds: Double = 0
    @Published private(set) var inputLevel: Float = 0
    /// 0.1.25 NPC 路人对话浮层：独立于主字幕（不替换电台/歌曲/警用行、不做 TTS），
    /// 仅在设置开启且 npc 库带 conversations.bin 上下文时更新。
    @Published private(set) var npcOverlayLine: SubtitleLine?
    /// 0.1.25 聆听态标记：当前歌曲无人声歌词（纯音乐/哼唱等非歌词 cue）。
    @Published private(set) var currentTrackInstrumental = false
    /// 0.1.25 前奏倒计时：已锁定歌曲但首句歌词未到，距下一句歌词秒数。
    @Published private(set) var secondsToNextLyric: Double?
    @Published private(set) var subtitleDatabaseReady = false
    /// 最近一次引擎诊断快照（诊断页实时分数/状态）。
    @Published private(set) var lastDiagnostic: RecognitionDiagnostic?

    // MARK: - 0.2.6 显示优先级（三路独立 + 主画面/叠加条）

    /// 当前主画面轨道（nil = 0 路活跃，待机/聆听态）；视图据此决定渲染电台/警用/路人全屏。
    @Published private(set) var displayMainTrack: DisplayTrack?
    /// 底部固定预留区的叠加条（按排序，最多 2 条）。
    @Published private(set) var displayOverlays: [DisplayOverlayItem] = []
    /// 主画面为路人对话时的当前句与说话人标签。
    @Published private(set) var npcMainLine: SubtitleLine?
    @Published private(set) var npcMainSpeaker: String?

    /// 单路展示快照：电台/音乐 与 警用 各自独立保存，主画面切换时回放，互不覆盖。
    private struct TrackDisplaySnapshot {
        var currentLine: SubtitleLine?
        var previousLine: SubtitleLine?
        var nextLine: SubtitleLine?
        var pastLines: [SubtitleLine]
        var upcomingLines: [SubtitleLine]
        var stationName: String?
        var stationNameZH: String?
        var stationNameEN: String?
        var contentTitle: String?
        var libraryKind: LibraryKind?
        var isAdBreak: Bool
        var policeAgency: PoliceAgency
        var isGap: Bool
        var currentTrackInstrumental: Bool
        var secondsToNextLyric: Double?
        var currentMatch: RecognitionMatch?
        var policeHistory: [SubtitleLine]

        init(currentLine: SubtitleLine? = nil, previousLine: SubtitleLine? = nil,
             nextLine: SubtitleLine? = nil, pastLines: [SubtitleLine] = [],
             upcomingLines: [SubtitleLine] = [], stationName: String? = nil,
             stationNameZH: String? = nil, stationNameEN: String? = nil,
             contentTitle: String? = nil, libraryKind: LibraryKind? = nil,
             isAdBreak: Bool = false, policeAgency: PoliceAgency = .viceCity,
             isGap: Bool = false, currentTrackInstrumental: Bool = false,
             secondsToNextLyric: Double? = nil, currentMatch: RecognitionMatch? = nil,
             policeHistory: [SubtitleLine] = []) {
            self.currentLine = currentLine
            self.previousLine = previousLine
            self.nextLine = nextLine
            self.pastLines = pastLines
            self.upcomingLines = upcomingLines
            self.stationName = stationName
            self.stationNameZH = stationNameZH
            self.stationNameEN = stationNameEN
            self.contentTitle = contentTitle
            self.libraryKind = libraryKind
            self.isAdBreak = isAdBreak
            self.policeAgency = policeAgency
            self.isGap = isGap
            self.currentTrackInstrumental = currentTrackInstrumental
            self.secondsToNextLyric = secondsToNextLyric
            self.currentMatch = currentMatch
            self.policeHistory = policeHistory
        }
    }

    private var radioSnapshot = TrackDisplaySnapshot()
    private var policeSnapshot = TrackDisplaySnapshot()
    private let displayArbiter = DisplayPriorityArbiter()
    /// 路人路最近一次命中的字幕行与原始 speaker（叠加条/主画面共用）。
    private var lastNpcTrackLine: SubtitleLine?
    private var lastNpcSpeakerRaw: String?

    /// 诊断日志（导出调参用，见 Diagnostics/DiagnosticLog.swift）。
    let diagnosticLog = DiagnosticLog.shared

    /// 切换引擎需在停止状态下进行（识别中切换会被忽略并提示）。
    /// 0.2.0(8)：引擎选择持久化；Xbox 串流路径会自动切到 C++ 指纹引擎。
    /// 0.2.3（真机反馈第 1 条）：新装默认即为 C++ 指纹引擎——此前默认 Mock，资源包就绪后
    /// 仍一直走 Mock 演示（MOCK-LOCKED）；Mock 仅在设置里手动选择时用于演示界面。
    @Published var engineKind: EngineKind = {
        // 0.2.4：默认值解析收口到 RecognitionEngineDefault（纯逻辑，由自动化测试保证默认 != Mock）。
        let raw = RecognitionEngineDefault.resolvedRawValue(
            stored: UserDefaults.standard.string(forKey: RecognitionEngineDefault.storageKey))
        return EngineKind(rawValue: raw) ?? .native
    }() {
        didSet {
            if isRecognizing {
                engineKind = oldValue
                statusText = "识别中不能切换引擎，请先停止。"
                return
            }
            UserDefaults.standard.set(engineKind.rawValue, forKey: "settings.engineKind")
        }
    }

    // MARK: - 组件

    private let audioCapture = AudioCapture()
    /// 0.2.0 P0：本次（或下次 beginCapture）是否使用 Xbox 串流音频；xboxAudioActive 表示当前正以 Xbox 音频识别。
    private var xboxSourceRequested = false
    /// 当前识别是否使用 Xbox 串流音频（公开只读，主界面用于显示真实音频源）。
    @Published private(set) var xboxAudioActive = false
    /// 主界面显示用：当前正在以 Xbox 串流音频识别。
    var isUsingXboxAudio: Bool { isRecognizing && xboxAudioActive }
    /// 0.2.0(5)：Xbox 串流识别中断线（不静默回退麦克风，显示重连 / 切回麦克风两个选择）。
    @Published private(set) var xboxStreamLost = false
    @Published private(set) var xboxStreamLostDetail = ""
    private var xboxPhaseCancellable: AnyCancellable?
    private var packUpdateCancellable: AnyCancellable?
    /// 一键「连接 Xbox 并开始识别」或掉线后重连：串流就绪后自动以串流音频开始识别。
    private var xboxAutoStartPending = false
    private var engine: RecognitionEngine?
    /// 后台 prepare 进行中（防重复点开始；prepare 含警用库挂载）。
    private(set) var isPreparing = false
    /// radio/music/npc 各一份字幕库（资源包未下载时为空）。
    private var subtitleStores: [LibraryKind: SubtitleStore] = [:]

    init() {
        reloadSubtitleStore()
        // 监听串流阶段：串流就绪后自动开始（一键连接 / 掉线重连）；识别中断线则暂停并给出选择，
        // 绝不静默切回麦克风。
        xboxPhaseCancellable = XboxStreamController.shared.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                self?.handleXboxPhaseChange(phase)
            }
        packUpdateCancellable = NotificationCenter.default.publisher(
            for: PackComponentUpdater.didInstallNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reloadSubtitleStore()
            }
    }

    private func handleXboxPhaseChange(_ phase: XboxStreamPhase) {
        switch phase {
        case .streaming:
            if xboxAutoStartPending {
                xboxAutoStartPending = false
                xboxStreamLost = false
                if engineKind != .native {
                    diagnosticLog.log("ENGINE", "Xbox 串流已就绪：引擎自动切换 \(engineKind.displayName) → C++ 指纹引擎")
                    engineKind = .native
                }
                statusText = "Xbox 串流已就绪，正在开始识别…"
                diagnosticLog.log("XBOX-STREAM", "串流就绪，自动开始识别（引擎=\(engineKind.displayName)）")
                startRecognition(source: .xboxStream)
            }
        case .failed(let message):
            let wasPending = xboxAutoStartPending
            xboxAutoStartPending = false
            if isRecognizing && xboxAudioActive {
                stopRecognition()
                xboxStreamLost = true
                xboxStreamLostDetail = message
                statusText = "Xbox 串流已断开"
                diagnosticLog.log("XBOX-STREAM", "识别中串流失败：\(message)")
            } else if wasPending {
                xboxStreamLost = true
                xboxStreamLostDetail = message
                statusText = "Xbox 串流连接失败"
            }
        case .idle:
            // 手动停止识别时 stopRecognition 会先把 xboxAudioActive 置 false，再断开会话；
            // 因此这里只捕获「识别中仍为串流源但会话已结束」的异常掉线。
            if isRecognizing && xboxAudioActive {
                stopRecognition()
                xboxStreamLost = true
                xboxStreamLostDetail = "主机会话已结束"
                statusText = "Xbox 串流已断开"
                diagnosticLog.log("XBOX-STREAM", "识别中串流会话结束（未主动停止）")
            }
        case .connecting:
            if xboxAutoStartPending { statusText = "正在连接 Xbox 串流…" }
        }
    }

    /// 掉线后「重连」：重新建连，就绪后自动恢复以串流音频识别。
    func reconnectXboxAfterLoss() {
        xboxStreamLost = false
        xboxStreamLostDetail = ""
        xboxAutoStartPending = true
        statusText = "正在重连 Xbox 串流…"
        diagnosticLog.log("XBOX-STREAM", "用户选择重连 Xbox 串流")
        XboxStreamController.shared.connectAndStream()
    }

    /// 掉线后「切回麦克风」：明确由用户选择，不自动回退；记住选择并直接开始麦克风识别。
    func switchToMicrophoneAfterLoss() {
        xboxStreamLost = false
        xboxStreamLostDetail = ""
        xboxAutoStartPending = false
        UserDefaults.standard.set(AudioInputChoice.microphone.rawValue,
                                  forKey: "settings.audioInputChoice")
        diagnosticLog.log("XBOX-STREAM", "用户选择切回麦克风识别")
        // 给设置对象同步一次（主界面使用同一 UserDefaults 键）。
        if !isRecognizing && !isPreparing {
            startRecognition(source: .microphone)
        }
    }

    /// 一键连接：由连接面板在开始建连时调用，标记“就绪后自动开始识别”。
    func armXboxAutoStart() {
        xboxStreamLost = false
        xboxStreamLostDetail = ""
        xboxAutoStartPending = true
    }

    func cancelXboxAutoStart() {
        xboxAutoStartPending = false
        if !isRecognizing {
            xboxStreamLost = false
            xboxStreamLostDetail = ""
        }
    }

    // MARK: - 启停识别

    func toggleRecognition() {
        if isRecognizing {
            stopRecognition()
        } else {
            startRecognition()
        }
    }

    /// 主界面「开始识别」：已连接 Xbox 串流时自动改用串流音频；未连接仍使用 iPad 麦克风。
    /// （此前固定走麦克风，导致连接串流后在主界面点开始仍是麦克风在听电视外放；
    /// 2026-12-23 日志：串流期间开始识别走了 AVAudioSessionCategoryRecord + MicrophoneBuiltIn。）
    func startRecognition() {
        // 0.2.0(5)：按显式选择（默认麦克风，记住上次选择）走对应音源，不再自动判断。
        let raw = UserDefaults.standard.string(forKey: "settings.audioInputChoice") ?? ""
        let choice = AudioInputChoice(rawValue: raw) ?? .microphone
        startRecognition(source: choice == .xboxStream ? .xboxStream : .microphone)
    }

    /// 0.2.0 P0：source = .xboxStream 时用 Xbox xHome 串流音频（XboxPCMSink）代替麦克风，
    /// 固定要求 C++ 指纹引擎且串流已就绪；停止识别时断开串流并删除主机会话（默认方案：不待机常连）。
    func startRecognition(source: RecognitionAudioSource) {
        guard !isRecognizing, !isPreparing else {
            diagnosticLog.log("ENGINE", "开始识别被忽略：isRecognizing=\(isRecognizing) isPreparing=\(isPreparing)")
            return
        }
        if source == .xboxStream {
            // 0.2.0(8)：串流音频只能由 C++ 指纹引擎处理。此前默认 Mock 引擎时这里直接 return，
            // 冷启动一键连接串流后引擎一直不启动（日志 12:13:47 连上、12:14:19 手动切引擎才开始）。
            if engineKind != .native {
                diagnosticLog.log("ENGINE", "串流音源需要 C++ 指纹引擎：自动切换 \(engineKind.displayName) → C++ 指纹引擎")
                engineKind = .native
            }
            guard XboxStreamController.shared.isStreaming else {
                statusText = "Xbox 串流尚未就绪，请先在 Xbox 串流页连接主机"
                diagnosticLog.log("ENGINE", "串流未就绪，未开始识别")
                return
            }
        }
        xboxSourceRequested = (source == .xboxStream)
        // 0.2.0(6)：记录「本次实际识别音源」，引擎按它套用串流固定 profile，
        // 不再按界面上的选择判断（避免登录面板打开、尚未开始识别时误判）。
        UserDefaults.standard.set(source == .xboxStream, forKey: "settings.xboxAudioActive")
        if source == .xboxStream {
            // 引擎 prepare 从 UserDefaults 读取音源选择以套用串流固定 profile；
            // 这里同步一次（含从 P0 测试页直接启动的路径）。
            UserDefaults.standard.set(AudioInputChoice.xboxStream.rawValue,
                                      forKey: "settings.audioInputChoice")
            xboxStreamLost = false
        }
        // 每次开始前重新定位字幕库：警用包常在 App 启动后才导入就绪，
        // 只靠 init/基础包状态变化刷新会漏掉 police store——引擎 prepare
        // 自己定位得到警用库能认出轨，UI 却无库可查、字幕/内容全空
        // （2026-12-21 日志：10:54 警用就绪、11:02 开始识别未重启）。
        reloadSubtitleStore()
        subtitleStores[.radio]?.prewarmSongStationMap()
        isPreparing = true
        statusText = "正在准备识别引擎…"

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
            // 0.1.25 候选投票诊断：切主线程补全候选名（查警用库轨标题，带缓存）
            // 后再写日志 + 更新诊断页，两侧都能看到候选名/票数/领先幅度。
            DispatchQueue.main.async {
                guard let self else { return }
                let enriched = self.enrichDiagnostic(diagnostic)
                self.diagnosticLog.logDiagnostic(enriched)
                self.lastDiagnostic = enriched
            }
        }
        diagnosticLog.log(
            "ENGINE",
            "准备识别 引擎=\(engineKind.displayName) 字幕库就绪=\(subtitleDatabaseReady)"
        )

        // prepare 含警用库挂载（112.8 万轨 durations 扫描 + 大索引 mmap），
        // 放后台队列，别堵主线程让「开始」看起来卡死。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try engine.prepare()
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.engine === engine else { return }
                    self.isPreparing = false
                    self.xboxSourceRequested = false
                    self.statusText = error.localizedDescription
                    self.diagnosticLog.log(
                        "ERROR", "引擎准备失败：\(error.localizedDescription)")
                    self.engine = nil
                }
                return
            }
            DispatchQueue.main.async {
                guard let self, self.engine === engine else { return }
                if let native = engine as? NativeRecognitionEngine,
                   let warning = native.lastWarning {
                    self.diagnosticLog.log("ENGINE", "警告：\(warning)")
                }
                self.beginCapture(engine: engine)
            }
        }
    }

    private func beginCapture(engine: RecognitionEngine) {
        Task { @MainActor in
            // 权限弹窗期间用户可能已点停止（engine 被置空/换新），
            // 回来先确认还是同一个 engine，否则不要启动采集。
            guard self.engine === engine else {
                engine.stop()
                return
            }
            // 0.2.0 P0：Xbox 串流音频源（xHome 只取音频）：不请求麦克风权限、不启动 AVAudioEngine，
            // 直接把 tap 重采样后的 22050 Hz 单声道 PCM 喂给引擎。
            if self.xboxSourceRequested {
                self.xboxSourceRequested = false
                guard self.engineKind == .native, XboxStreamController.shared.isStreaming else {
                    self.isPreparing = false
                    self.setIdleTimerDisabled(false)
                    self.statusText = "Xbox 串流音频未就绪，已取消开始"
                    self.diagnosticLog.log("ERROR", "Xbox 串流音频未就绪，取消开始识别")
                    engine.stop()
                    self.engine = nil
                    return
                }
                XboxPCMSink.shared.setHandler { [weak engine] pcm, sampleRate in
                    engine?.feed(pcm: pcm, sampleRate: sampleRate)
                }
                do {
                    try engine.start()
                    self.isPreparing = false
                    self.isRecognizing = true
                    self.xboxAudioActive = true
                    self.setIdleTimerDisabled(true)
                    self.diagnosticLog.log(
                        "ENGINE",
                        "识别已开始 音频源=Xbox 串流（xHome 只取音频，48kHz 立体声→重采样 22050Hz 单声道） 参数 \(self.captureParamLine())")
                    self.statusText = "识别中（Xbox 串流音频）"
                    self.observeInputLevel()
                } catch {
                    self.isPreparing = false
                    self.setIdleTimerDisabled(false)
                    XboxPCMSink.shared.setHandler(nil)
                    engine.stop()
                    self.engine = nil
                    self.diagnosticLog.log("ERROR", "Xbox 串流音频启动识别失败：\(error.localizedDescription)")
                    self.statusText = error.localizedDescription
                }
                return
            }
            let granted = await self.audioCapture.requestPermission()
            guard granted else {
                self.isPreparing = false
                self.setIdleTimerDisabled(false)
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
                self.isPreparing = false
                self.isRecognizing = true
                // 锁屏（0.1.16）：识别期间禁用自动锁屏（原 2 分钟自动锁屏打断外放监听），
                // 停止/启动失败/权限被拒/准备失败时一律恢复，避免退出识别后仍常亮。
                self.setIdleTimerDisabled(true)
                // 0.1.25：日志记录本次实际生效的参数（五档预设 + 三滑杆 + 麦克风三滑杆），
                // 不再写死旧值；排查时以日志中的参数为准。
                self.diagnosticLog.log(
                    "ENGINE",
                    "识别已开始 采样率=\(Int(AudioCapture.targetSampleRate))Hz 单声道 参数 \(self.captureParamLine())")
                self.statusText = self.engineKind == .mock
                    ? "演示识别中（Mock 引擎，麦克风电平为真实输入）"
                    : "识别中"
                self.observeInputLevel()
            } catch {
                self.isPreparing = false
                self.setIdleTimerDisabled(false)
                self.audioCapture.stop()
                engine.stop()
                self.engine = nil
                self.diagnosticLog.log("ERROR", "启动识别失败：\(error.localizedDescription)")
                self.statusText = error.localizedDescription
            }
        }
    }

    /// 本次生效的识别/麦克风参数格式化（0.1.25 起以日志中的参数为准）。
    private func captureParamLine() -> String {
        // 串流固定 profile：不读取界面上的麦克风参数（须与 NativeRecognitionEngine.prepare 保持一致）。
        if UserDefaults.standard.bool(forKey: "settings.xboxAudioActive") {
            return "minVotes=8 margin=1.45 step=350ms micGain=3.5 silenceDb=-78 syncOffset=0ms 灵敏度=极限+（串流固定 profile，麦克风参数不生效）"
        }
        let defaults = UserDefaults.standard
        func param(_ key: String, _ fallback: Double) -> Double {
            (defaults.object(forKey: key) as? Double) ?? fallback
        }
        let presetRaw = defaults.string(forKey: "settings.sensitivityPreset")
            ?? RecognitionSensitivityPreset.extremePlus.rawValue
        let presetName = RecognitionSensitivityPreset(rawValue: presetRaw)?.displayName
            ?? RecognitionSensitivityPreset.extremePlus.displayName
        let safeMono = defaults.bool(forKey: "settings.micSafeMono")
        let measurement = (defaults.object(forKey: "settings.micMeasurementMode") as? Bool) ?? true
        return String(
            format: "minVotes=%d margin=%.2f step=%dms micGain=%.1f silenceDb=%.0f syncOffset=%.0fms 灵敏度=%@ 麦策略=%@ 测量模式=%@ coast=12s",
            Int(param("settings.minVotes", 8).rounded()),
            param("settings.margin", 1.45),
            Int(param("settings.stepIntervalMs", 350).rounded()),
            param("settings.micGain", 3.5),
            param("settings.silenceDb", -78),
            param("settings.syncOffsetMs", 0),
            presetName,
            safeMono ? "安全单麦" : "自动多麦",
            measurement ? "开" : "关")
    }

    func stopRecognition() {
        xboxSourceRequested = false
        xboxStreamLost = false
        if xboxAudioActive {
            xboxAudioActive = false
            XboxPCMSink.shared.setHandler(nil)
            XboxStreamController.shared.stopSession(reason: "识别停止")
        }
        levelTimer?.invalidate()
        levelTimer = nil
        audioCapture.stop()
        engine?.stop()
        engine = nil
        isPreparing = false
        isRecognizing = false
        setIdleTimerDisabled(false)
        provisionalStationUntil = nil
        isSubtitleGap = false
        lastMatchAt = nil
        inputLevel = 0
        npcOverlayDismissWorkItem?.cancel()
        npcOverlayDismissWorkItem = nil
        npcOverlayLine = nil
        npcMainLine = nil
        npcMainSpeaker = nil
        lastNpcLineID = nil
        lastNpcTrackLine = nil
        lastNpcSpeakerRaw = nil
        displayArbiter.reset()
        displayMainTrack = nil
        displayOverlays = []
        radioSnapshot = TrackDisplaySnapshot()
        policeSnapshot = TrackDisplaySnapshot()
        currentTrackInstrumental = false
        secondsToNextLyric = nil
        lastDiagnostic = nil
        lastLoggedStationKey = nil
        lastDisplayedTrackKey = nil
        lastRadioStationEN = nil
        lastRadioStationZH = nil
        isAdBreak = false
        policeLineHistory.removeAll()
        policeHistory = []
        radioLineHistory.removeAll()
        radioHistory = []
        pastLines = []
        upcomingLines = []
        lastAcceptedMatchAt = nil
        policeMatchCache.removeAll()
        lastPoliceMatchAt = nil
        cachedInfoKey = nil
        cachedInfo = nil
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
        candidateTitleCache.removeAll()
        subtitleDatabaseReady = [.radio, .music, .npc].allSatisfy { stores[$0] != nil }
    }

    // MARK: - 内部

    /// 识别期间禁用系统自动锁屏（主线程调用；非主线程转主线程）。
    private func setIdleTimerDisabled(_ disabled: Bool) {
        if Thread.isMainThread {
            UIApplication.shared.isIdleTimerDisabled = disabled
        } else {
            DispatchQueue.main.async {
                UIApplication.shared.isIdleTimerDisabled = disabled
            }
        }
    }

    /// 未映射歌曲的电台暂挂截止时刻（0.1.16 防闪烁）：
    /// 切到无映射歌曲时不立刻清空电台，先沿用上一确认电台，宽限期内若
    /// ident/DJ/映射到的歌确认就转正；到期仍无确认才清为未识别。
    private var provisionalStationUntil: Date?
    /// 电台暂挂宽限（秒）：覆盖 ident↔歌曲交替抖动（日志实测亚秒级交替）
    /// 与切台后 DJ 认台前奏，同时不至于把旧台挂太久。
    private static let unmappedSongStationGrace: TimeInterval = 6.0

    private var levelTimer: Timer?
    /// 电平日志节流计数：0.15s 一 tick，每 7 tick（约 1s）写一条。
    private var levelLogTick = 0
    /// 上次写入日志的认出内容键（库:轨:台名），变化才写 MATCH 行。
    private var lastLoggedStationKey: String?
    /// 最近确认的电台英文名：DJ 串场/映射到的歌更新它，
    /// 广告/新闻沿用它；未映射歌曲切歌时清掉，不报错台。
    private var lastRadioStationEN: String?
    private var lastRadioStationZH: String?
    /// 警用对讲跨轨历史（0.1.13）：实测每轨基本单句（一次会话 15 次匹配
    /// 落在 15 个不同 trackN），同轨没有相邻 cue，旧实现警用界面永远
    /// 没有前后行。这里保留最近几条已确认的警用播报，用来补「上一句」弱化行；
    /// 电台/歌曲或停止识别即清空，不跨会话串台。
    private var policeLineHistory: [(trackN: Int, line: SubtitleLine)] = []
    /// 警用每 cue 匹配缓存（0.1.17）：同一 cue 每 step/每次重绘不重复匹配。
    private struct PoliceCueResult { let hit: PoliceAgency.Hit? }
    private var policeMatchCache: [Int64: PoliceCueResult] = [:]
    /// 最近一次警用地名命中时刻（粘性 90s 衰减计时起点）。
    private var lastPoliceMatchAt: Date?
    /// 警用机构粘性衰减阈值（秒）。
    private static let policeStickyTimeout: TimeInterval = 90
    /// 上次已显示的轨键（库:轨）：判断是否切歌/切轨。
    private var lastDisplayedTrackKey: String?
    /// trackInfo 单轨缓存：同一轨每 step（250ms）重复查 SQL 无意义。
    private var cachedInfoKey: String?
    private var cachedInfo: ContentInfo?
    /// 缺库懒刷新节流键：同一库只补刷一次，避免每 step 重定位。
    private var lazyReloadAttemptedLibrary: LibraryKind?
    /// 上次被筛选过滤的内容键，日志去重（避免每 step 刷屏）。
    private var lastFilteredKey: String?
    /// 最近一次有效匹配时刻：超过阈值无匹配视为间歇（弱化上一句）。
    private var lastMatchAt: Date?
    /// 0.1.25 NPC 浮层自动收起任务 + 当前浮层行 id（防重复刷新同句）。
    private var npcOverlayDismissWorkItem: DispatchWorkItem?
    /// 0.2.4：NPC 诊断日志节流（避免连续命中刷屏）。
    private var lastNpcDisabledLogAt: Date?
    private var lastNpcMissingLogAt: Date?
    private var lastNpcLineID: Int64?
    /// 0.1.25 候选轨标题缓存（主线程访问；换资源包/重载字幕库时清空）。
    private var candidateTitleCache: [Int: String] = [:]

    private func observeInputLevel() {
        levelTimer?.invalidate()
        levelLogTick = 0
        // AudioCapture 的 inputLevel 已在主线程更新，这里定时同步到 UI 状态。
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isRecognizing {
                // 电台暂挂到期（0.1.16）：未映射歌曲持续超过宽限期仍无确认，
                // 清空电台（显示「尚未识别到电台」），不把旧台名一直挂着。
                if let until = self.provisionalStationUntil, Date() >= until {
                    self.provisionalStationUntil = nil
                    if self.radioSnapshot.libraryKind == .music {
                        self.radioSnapshot.stationName = nil
                        self.radioSnapshot.stationNameZH = nil
                        self.radioSnapshot.stationNameEN = nil
                        self.lastRadioStationEN = nil
                        self.lastRadioStationZH = nil
                        self.lastLoggedStationKey = nil
                        self.diagnosticLog.log(
                            "MATCH", "歌曲未映射且暂挂超时，清除电台显示")
                        self.refreshDisplayLayout()
                    }
                }
                // 警用粘性衰减（0.1.17）：90s 无任何地名证据就回落默认 VCPD，
                // 避免跨区或关电台后旧机构一直挂着。
                if self.policeSnapshot.libraryKind == .police,
                   self.policeSnapshot.policeAgency != .viceCity,
                   let last = self.lastPoliceMatchAt,
                   Date().timeIntervalSince(last) > Self.policeStickyTimeout {
                    self.policeSnapshot.policeAgency = .viceCity
                    self.lastPoliceMatchAt = nil
                    self.diagnosticLog.log("POLICE", "粘性衰减：90s 无地名证据，回落默认 罪恶城警局")
                }
                // 0.2.6：显示优先级时间推进（过期退场 / hold 到期 / 叠加条提前退 / 待确认预热收敛）。
                self.refreshDisplayLayout()
                // 间歇判定：已有字幕且 >2.5s 无新匹配 → 弱化保持上一句，
                // 不切回聆听提示；匹配恢复时 handleMatch 清除。
                if self.currentLine != nil, let last = self.lastMatchAt,
                   Date().timeIntervalSince(last) > 2.5, !self.isSubtitleGap {
                    self.isSubtitleGap = true
                }
                self.inputLevel = self.xboxAudioActive ? XboxPCMSink.shared.snapshot().level : self.audioCapture.inputLevel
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
        // 0.1.25：NPC 路人对话走独立浮层，不替换电台/歌曲/警用主字幕，不做 TTS。
        if match.library == .npc {
            handleNpcMatch(match)
            return
        }

        // 真引擎事件带 trackN，按库查对应字幕库；Mock 演示无 trackN，
        // 走内置演示字幕。库缺失时懒刷新一次（识别中导入警用包等场景，
        // 引擎已能认、UI 无库会字幕全空）。
        if match.trackN != nil, subtitleStores[match.library] == nil,
           lazyReloadAttemptedLibrary != match.library {
            lazyReloadAttemptedLibrary = match.library
            reloadSubtitleStore()
        }
        let store = match.trackN != nil ? subtitleStores[match.library] : nil

        // 轨信息（电台名/标题/类别）：引擎不返回，查字幕库 tracks 表；
        // 同一轨缓存，位置推进不重查。
        let infoKey = match.trackN.map { "\(match.library.rawValue):\($0)" }
        let info: ContentInfo?
        if let infoKey, infoKey == cachedInfoKey {
            info = cachedInfo
        } else {
            info = match.trackN.flatMap { store?.trackInfo(trackN: $0) }
            cachedInfoKey = infoKey
            cachedInfo = info
        }
        let isTrackChange = infoKey != nil && infoKey != lastDisplayedTrackKey
        // 0.1.23 防闪跳（0.1.19 日志 21:07:43–21:08:34）：歌曲轨与电台 ident 轨
        // 亚秒级交替时优先保持歌曲轨，避免歌词/电台 0.5s 反复横跳；真正切台时
        // 歌曲停止命中，超过 1.2s 后电台 ident 会被正常接受。
        if let lastKey = lastDisplayedTrackKey, let infoKey, infoKey != lastKey,
           match.library == .radio, radioSnapshot.libraryKind == .music,
           let lastAt = lastAcceptedMatchAt,
           Date().timeIntervalSince(lastAt) < 1.2 {
            return
        }
        var title = match.title ?? info?.title
        var displayEN: String?
        var displayZH: String?
        // 广告弱提示（0.1.13，方案 A）：与下方保留上一电台的分支同判据。
        let isAdvert = match.library == .radio && info?.category == "advert"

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
            // 歌曲→电台映射优先于上一电台：切台后新歌立即带出新台名，
            // 不再卡上一台。跨台同名歌（4 个 slug）映射本身有歧义，
            // 才用上一电台消歧。
            // 未映射（180 首无 DJ 介绍片段）：切歌即清旧台显示未识别，
            // 避免切台后整首歌挂错台（如日志 You Might Think 挂 V-Rock、
            // 实际 Vice City FM）；同一首歌延续锁定则保持当前显示不闪。
            // 后续 DJ 串场/ident 会把电台补回来。
            let candidates = title.map {
                subtitleStores[.radio]?.stations(forSongTitle: $0) ?? []
            } ?? []
            // 0.1.24 跨台同名平局（baby/candy/forever_more/dance_with_me）：
            // 候选 >1 且上一确认电台不在候选里时不任意取第一个（Candy 被
            // 错标 Flash FM），宁可暂不标台，等 DJ 串场/ident 补回。
            let chosen: String?
            if candidates.count == 1 {
                chosen = candidates.first
            } else if let last = lastRadioStationEN, candidates.contains(last) {
                chosen = last
            } else {
                chosen = nil
            }
            if let chosen {
                let split = StationNames.splitName(english: chosen, chinese: nil)
                displayEN = split.en
                displayZH = split.zh
                provisionalStationUntil = nil
            } else if isTrackChange {
                // 未映射歌曲（0.1.16 防闪烁）：不再一换歌就清空电台——
                // 真机日志 Radio On-U ident(5053) 与 Skylarking(519) 亚秒级
                // 交替，清台会让台名在「皆您电台↔尚未识别」间狂跳。
                // 改为沿用上一确认电台并起 6s 宽限：期间任何 ident/DJ/映射
                // 命中即转正；到期仍无确认由定时器清空（宁短暂沿用不闪屏）。
                // 若此前无任何确认电台（刚启动/切台后首曲未映射），保持 nil。
                displayEN = lastRadioStationEN ?? radioSnapshot.stationNameEN ?? stationNameEN
                displayZH = lastRadioStationZH ?? radioSnapshot.stationNameZH ?? stationNameZH
                if displayEN != nil {
                    provisionalStationUntil =
                        Date().addingTimeInterval(Self.unmappedSongStationGrace)
                } else {
                    provisionalStationUntil = nil
                }
            } else if let until = provisionalStationUntil, Date() >= until {
                displayEN = nil
                displayZH = nil
            } else {
                displayEN = stationNameEN
                displayZH = stationNameZH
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
        lastAcceptedMatchAt = Date()
        lastDisplayedTrackKey = infoKey ?? lastDisplayedTrackKey
        // 广告弱提示（0.1.13）：只在值变化时写，避免每 step 触发多余刷新。
        let priorAdBreak = match.library == .police ? policeSnapshot.isAdBreak : radioSnapshot.isAdBreak
        if priorAdBreak != isAdvert { isAdBreak = isAdvert }
        // 离开警用（电台/歌曲/NPC 任一确认）就清掉警用历史与机构粘性，
        // 避免下次进警用时把上次会话的旧播报/旧机构带进来。
        if match.library != .police {
            if !policeLineHistory.isEmpty { policeLineHistory.removeAll() }
            if !policeHistory.isEmpty { policeHistory = [] }
            if !policeMatchCache.isEmpty { policeMatchCache.removeAll() }
            lastPoliceMatchAt = nil
            if policeSnapshot.policeAgency != .viceCity { policeSnapshot.policeAgency = .viceCity }
            if policeAgency != .viceCity { policeAgency = .viceCity }
        }
        if match.library == .music, displayEN == nil, isTrackChange {
            // 未映射切歌且无上一电台可暂挂：清旧台，后续广告/新闻也不得复活旧台名。
            lastRadioStationEN = nil
            lastRadioStationZH = nil
        } else if match.library == .radio || match.library == .music,
                  let displayEN {
            // 电台库真实命中（ident/DJ/广告沿用）即转正：取消暂挂宽限。
            if match.library == .radio { provisionalStationUntil = nil }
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

        // 当前字幕行 + 前后行：优先真实字幕库，无库时用内置演示字幕。
        let lines: [SubtitleLine]
        if let store, let trackN = match.trackN {
            lines = store.lines(trackN: trackN, around: match.offsetSeconds)
        } else {
            lines = SampleSubtitles.lines(for: match.contentID)
        }
        // 活跃行：最后一个 a <= offset 且 offset < b（SubtitleStore.line）；
        // 落在行间空隙时保留最近上一行，避免 UI 闪空。
        // 歌词防跳（0.1.21）：同轨位置大幅回退视为误锁投影，钳制不回退。
        var effectiveOffset = match.offsetSeconds
        if !isTrackChange, infoKey != nil, infoKey == lastOffsetKey,
           effectiveOffset < lastOffsetSeconds - 2.0 {
            effectiveOffset = lastOffsetSeconds
        }
        if infoKey != nil {
            lastOffsetKey = infoKey
            lastOffsetSeconds = max(isTrackChange ? 0 : lastOffsetSeconds, effectiveOffset)
        }
        var current = match.trackN.flatMap { store?.line(trackN: $0, at: effectiveOffset) }
            ?? lines.last { $0.startSeconds <= effectiveOffset }
            ?? SampleSubtitles.line(contentID: match.contentID, at: effectiveOffset)

        lastMatchAt = Date()
        if let current {
            currentLine = current
            // 兜底上一行已结束 >1s（尾奏/行间长空隙）同样算间歇弱化，
            // 避免最后一句以正常亮度挂满整个空档。
            isSubtitleGap = effectiveOffset > current.endSeconds + 1.0
        } else if isTrackChange {
            // 前奏残留修复（0.1.21）：已切新轨但首句未到，立即清旧歌词。
            currentLine = nil; previousLine = nil; nextLine = nil
            isSubtitleGap = true
        } else if (match.library == .police ? policeSnapshot.currentLine : radioSnapshot.currentLine) != nil {
            isSubtitleGap = true
        }

        // 0.1.25 聆听态标记（Silly Games / CLOWN 类）：已锁定歌曲但首句未到（前奏）
        // 或整轨无歌词（纯音乐/无词人声）时给出明确文案，不再无限「正在聆听」。
        if match.library == .music, let store, let trackN = match.trackN {
            let all = store.cues(trackN: trackN)
            let hasLyric = all.contains { SubtitleStore.isLyricCue($0) }
            currentTrackInstrumental = !hasLyric
            // 0.2.0(8)：整轨无歌词（纯音乐/交响乐）时，占位 cue「纯音乐，请欣赏」不再
            // 当作字幕行显示：清空当前行交给等待页显示「电台 + 曲名 + 纯音乐」。
            if !hasLyric {
                current = nil
                currentLine = nil
                previousLine = nil
                nextLine = nil
                isSubtitleGap = false
            }
            if current == nil, hasLyric {
                let next = all.first { $0.startSeconds > effectiveOffset && SubtitleStore.isLyricCue($0) }
                secondsToNextLyric = next.map { max(0, $0.startSeconds - effectiveOffset) }
            } else {
                secondsToNextLyric = nil
            }
        } else {
            currentTrackInstrumental = false
            secondsToNextLyric = nil
        }

        // 警用轨无 title 列：trackInfo 已用首条 cue 原文作标题，
        // 这里再以当前行兜底，内容行/日志不再是空。
        if title == nil, match.library == .police {
            title = current?.textEN ?? lines.first?.textEN
        }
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

        // 警察对讲机构判定（0.1.17 词表 v3）：只看当前行，英文 src 优先、
        // 中文兜底；每 cue 结果缓存，多次 step 不重复匹配。未命中/冲突/
        // All-units 模板保持原机构粘性（90s 定时器衰减回落默认）。
        if match.library == .police {
            if let current {
                let result: PoliceCueResult
                if let cached = policeMatchCache[current.id] {
                    result = cached
                } else {
                    let hit = PoliceAgency.matchDetail(
                        textEN: current.textEN, textZH: current.textZH)
                    result = PoliceCueResult(hit: hit)
                    if policeMatchCache.count > 1024 { policeMatchCache.removeAll() }
                    policeMatchCache[current.id] = result
                }
                if let hit = result.hit {
                    lastPoliceMatchAt = Date()
                    if hit.agency != policeSnapshot.policeAgency {
                        policeAgency = hit.agency
                        diagnosticLog.log(
                            "POLICE",
                            "机构切换 \(hit.agency.nameZH)（\(hit.agency.nameEN)）命中=\(hit.term) 类型=\(hit.type) 优先级=\(hit.priority)")
                    }
                }
            }
        } else {
            lastPoliceMatchAt = nil
        }

        if current == nil, currentLine != nil {
            // 间歇保持：前后行一并保留，避免弱化句周围布局跳动。
        } else if let current {
            // 前后行（0.1.13）：按整轨 cue 索引取相邻行，不再受 ±30s 时间窗
            // 限制（长静默的轨会因窗口把相邻行截掉）；警用的同轨相邻行通常为空，
            // 由下方跨轨历史补「上一句」。
            if let store, let trackN = match.trackN {
                let all = store.cues(trackN: trackN)
                if let index = all.firstIndex(where: { $0.id == current.id }) {
                    previousLine = index > 0 ? all[index - 1] : nil
                    nextLine = index + 1 < all.count ? all[index + 1] : nil
                } else if let index = lines.firstIndex(of: current) {
                    previousLine = index > 0 ? lines[index - 1] : nil
                    nextLine = index + 1 < lines.count ? lines[index + 1] : nil
                } else {
                    previousLine = nil
                    nextLine = nil
                }
            } else if let index = lines.firstIndex(of: current) {
                // Mock / 内置演示字幕：沿用窗口切片。
                previousLine = index > 0 ? lines[index - 1] : nil
                nextLine = index + 1 < lines.count ? lines[index + 1] : nil
            } else {
                previousLine = nil
                nextLine = nil
            }
        } else {
            previousLine = nil
            nextLine = nil
        }

        // 警用对讲前后行（0.1.13 与电台统一）：警用每轨基本单句，同轨取不到
        // 「上一句」，改用跨轨历史里最近一条播报做弱化前行；「下一句」是实时
        // 广播、库里没有可预知的内容，nextLine 保持同轨结果（通常空），
        // 下一句识别到后按与电台相同的弹簧动画滚成当前行。
        // 语句遗漏修复（0.1.22）：晚锁定或位置跳跃时，同轨当前句之前的
        // cue 已播过却从未显示，全部回填进历史，不再漏句。
        var skippedLines: [SubtitleLine] = []
        if let current, let store, let trackN = match.trackN {
            let all = store.cues(trackN: trackN)
            if let idx = all.firstIndex(where: { $0.id == current.id }), idx > 0 {
                skippedLines = Array(all[..<idx])
            }
        }
        if match.library != .police, let current {
            for line in skippedLines where radioLineHistory.last?.id != line.id {
                radioLineHistory.removeAll { $0.id == line.id }
                radioLineHistory.append(line)
            }
            if radioLineHistory.last?.id != current.id {
                radioLineHistory.removeAll { $0.id == current.id }
                radioLineHistory.append(current)
                if radioLineHistory.count > 31 { radioLineHistory.removeFirst(radioLineHistory.count - 31) }
            }
            let hist = Array(radioLineHistory.dropLast())
            if radioHistory.map({ $0.id }) != hist.map({ $0.id }) { radioHistory = hist }
        }
        if match.library == .police {
            if let current, let trackN = match.trackN {
                for line in skippedLines where policeLineHistory.last?.line.id != line.id {
                    policeLineHistory.removeAll { $0.line.id == line.id }
                    policeLineHistory.append((trackN: trackN, line: line))
                }
                if policeLineHistory.last?.line.id != current.id {
                    policeLineHistory.removeAll { $0.line.id == current.id }
                    policeLineHistory.append((trackN: trackN, line: current))
                    // 0.1.17 可滚动历史：保留最近 30 条（含当前），UI 展示除当前外的历史。
                    if policeLineHistory.count > 30 {
                        policeLineHistory.removeFirst(policeLineHistory.count - 30)
                    }
                }
                if previousLine == nil {
                    previousLine = policeLineHistory.dropLast().last?.line
                }
                let hist = policeLineHistory.dropLast().map { $0.line }
                if policeHistory.map({ $0.id }) != hist.map({ $0.id }) {
                    policeHistory = Array(hist)
                }
            }
            // 警用短暂空档（current 为空）保留历史不清空，只由离开警用/停止识别清。
        } else if !policeHistory.isEmpty {
            policeHistory = []
        }

        // 歌词流上下文（0.1.23）：past = 当前句之前，upcoming = 同轨后续可预览。
        if let current, let store, let trackN = match.trackN {
            let all = store.cues(trackN: trackN)
            if let idx = all.firstIndex(where: { $0.id == current.id }) {
                switch match.library {
                case .music:
                    pastLines = Array(all[max(0, idx - 40)..<idx])
                    upcomingLines = Array(all[(idx + 1)..<min(all.count, idx + 13)])
                case .radio:
                    pastLines = Array(radioLineHistory.dropLast().suffix(30))
                    upcomingLines = Array(all[(idx + 1)..<min(all.count, idx + 6)])
                case .npc:
                    pastLines = Array(all[max(0, idx - 10)..<idx])
                    upcomingLines = Array(all[(idx + 1)..<min(all.count, idx + 6)])
                case .police:
                    pastLines = policeHistory
                    upcomingLines = []
                }
            }
        } else if current == nil, isTrackChange {
            pastLines = []
            upcomingLines = []
        }

        // 0.2.6：三路显示优先级——本路命中交给状态机，由状态机决定主画面/叠加条。
        let displayTrack: DisplayTrack = match.library == .police ? .police : .radio
        let nowTime = Date().timeIntervalSinceReferenceDate
        if let current {
            displayArbiter.ingest(DisplayTrackEvent(
                track: displayTrack, lineID: current.id,
                cueStart: current.startSeconds, cueEnd: current.endSeconds,
                offset: effectiveOffset, time: nowTime))
        } else if isTrackChange {
            // 换轨且无当前句（前奏/纯音乐）：该路旧句立即退场，避免旧轨残句继续显示。
            displayArbiter.clearTrack(displayTrack)
        }
        captureSnapshot(for: match.library)
        refreshDisplayLayout()
    }

    // MARK: - 0.2.6 显示优先级接线

    /// 把当前 @Published 属性（刚由 handleMatch 写入的本路数据）存进该路快照。
    private func captureSnapshot(for library: LibraryKind) {
        let snapshot = TrackDisplaySnapshot(
            currentLine: currentLine, previousLine: previousLine, nextLine: nextLine,
            pastLines: pastLines, upcomingLines: upcomingLines,
            stationName: stationName, stationNameZH: stationNameZH,
            stationNameEN: stationNameEN, contentTitle: contentTitle,
            libraryKind: libraryKind, isAdBreak: isAdBreak,
            policeAgency: policeAgency, isGap: isSubtitleGap,
            currentTrackInstrumental: currentTrackInstrumental,
            secondsToNextLyric: secondsToNextLyric, currentMatch: currentMatch,
            policeHistory: policeHistory)
        if library == .police { policeSnapshot = snapshot } else { radioSnapshot = snapshot }
    }

    /// 按最新排序/参数评估三路状态，并把主画面快照回放到界面属性（变化才写，避免多余刷新）。
    private func refreshDisplayLayout() {
        let defaults = UserDefaults.standard
        displayArbiter.order = DisplayPriorityOrder.load(from: defaults)
        displayArbiter.config = DisplayPrioritySettings.load(from: defaults)
        let now = Date().timeIntervalSinceReferenceDate
        let layout = displayArbiter.evaluate(now: now)
        applyDisplayLayout(layout, now: now)
    }

    private func applyDisplayLayout(_ layout: DisplayLayout, now: TimeInterval) {
        let newMain = layout.main
        if displayMainTrack != newMain { displayMainTrack = newMain }

        switch newMain {
        case .some(.radio):
            applyDisplaySnapshot(radioSnapshot)
            setNPCMain(nil, speaker: nil)
        case .some(.police):
            applyDisplaySnapshot(policeSnapshot)
            setNPCMain(nil, speaker: nil)
        case .some(.npc):
            let line = lastNpcTrackLine
            setNPCMain(line, speaker: line.map {
                OverlaySpeakerStyle.label(speaker: lastNpcSpeakerRaw ?? $0.speaker)
            })
        case .none:
            clearDisplayedLines()
            setNPCMain(nil, speaker: nil)
        }

        var items: [DisplayOverlayItem] = []
        for track in layout.overlays {
            switch track {
            case .radio:
                if let line = radioSnapshot.currentLine {
                    let label = radioSnapshot.libraryKind == .music ? "歌曲" : "电台"
                    items.append(DisplayOverlayItem(
                        id: "radio-\(line.id)", track: .radio, line: line,
                        sourceLabel: label,
                        isPending: displayArbiter.isPendingOverlay(.radio, now: now),
                        speaker: nil, speakerColorIndex: 0))
                }
            case .police:
                if let line = policeSnapshot.currentLine {
                    items.append(DisplayOverlayItem(
                        id: "police-\(line.id)", track: .police, line: line,
                        sourceLabel: "警用",
                        isPending: displayArbiter.isPendingOverlay(.police, now: now),
                        speaker: nil, speakerColorIndex: 0))
                }
            case .npc:
                if let line = lastNpcTrackLine {
                    let raw = lastNpcSpeakerRaw ?? line.speaker
                    items.append(DisplayOverlayItem(
                        id: "npc-\(line.id)", track: .npc, line: line,
                        sourceLabel: "路人",
                        isPending: displayArbiter.isPendingOverlay(.npc, now: now),
                        speaker: OverlaySpeakerStyle.label(speaker: raw),
                        speakerColorIndex: OverlaySpeakerStyle.colorIndex(
                            speaker: raw, trackN: line.trackN)))
                }
            }
        }
        if displayOverlays != items { displayOverlays = items }
        // 兼容旧属性：npcOverlayLine 仅保留给诊断/兼容读取（顶部浮层已由叠加条与全屏主画面取代）。
    }

    private func setNPCMain(_ line: SubtitleLine?, speaker: String?) {
        if npcMainLine != line { npcMainLine = line }
        if npcMainSpeaker != speaker { npcMainSpeaker = speaker }
    }

    private func applyDisplaySnapshot(_ snapshot: TrackDisplaySnapshot) {
        if currentLine != snapshot.currentLine { currentLine = snapshot.currentLine }
        if previousLine != snapshot.previousLine { previousLine = snapshot.previousLine }
        if nextLine != snapshot.nextLine { nextLine = snapshot.nextLine }
        if pastLines != snapshot.pastLines { pastLines = snapshot.pastLines }
        if upcomingLines != snapshot.upcomingLines { upcomingLines = snapshot.upcomingLines }
        if stationName != snapshot.stationName { stationName = snapshot.stationName }
        if stationNameZH != snapshot.stationNameZH { stationNameZH = snapshot.stationNameZH }
        if stationNameEN != snapshot.stationNameEN { stationNameEN = snapshot.stationNameEN }
        if contentTitle != snapshot.contentTitle { contentTitle = snapshot.contentTitle }
        if libraryKind != snapshot.libraryKind { libraryKind = snapshot.libraryKind }
        if isAdBreak != snapshot.isAdBreak { isAdBreak = snapshot.isAdBreak }
        if policeAgency != snapshot.policeAgency { policeAgency = snapshot.policeAgency }
        if isSubtitleGap != snapshot.isGap { isSubtitleGap = snapshot.isGap }
        if currentTrackInstrumental != snapshot.currentTrackInstrumental {
            currentTrackInstrumental = snapshot.currentTrackInstrumental
        }
        if secondsToNextLyric != snapshot.secondsToNextLyric {
            secondsToNextLyric = snapshot.secondsToNextLyric
        }
        if policeHistory != snapshot.policeHistory { policeHistory = snapshot.policeHistory }
        if currentMatch != snapshot.currentMatch { currentMatch = snapshot.currentMatch }
    }

    private func clearDisplayedLines() {
        if currentLine != nil { currentLine = nil }
        if previousLine != nil { previousLine = nil }
        if nextLine != nil { nextLine = nil }
        if !pastLines.isEmpty { pastLines = [] }
        if !upcomingLines.isEmpty { upcomingLines = [] }
        if isSubtitleGap { isSubtitleGap = false }
    }

    // MARK: - 0.1.25 NPC 浮层 / 候选诊断补全

    /// NPC 路人对话：只更新独立浮层行，3s 无新 NPC 命中自动收起；关闭设置时忽略但记日志。
    /// 不做 TTS，不改 currentLine / 电台 / 历史。
    /// 0.2.4：默认开关改为开启；命中/取不到行/被关闭均写 [NPC] 诊断日志，便于真机复验路人语音识别。
    private func handleNpcMatch(_ match: RecognitionMatch) {
        let enabled = OverlayDefaults.npcOverlayEnabled(
            stored: UserDefaults.standard.object(forKey: "settings.npcOverlayEnabled"))
        guard enabled else {
            if let last = lastNpcDisabledLogAt, Date().timeIntervalSince(last) < 5 { return }
            lastNpcDisabledLogAt = Date()
            diagnosticLog.log("NPC", "命中 NPC 路人对话，但设置里已关闭 NPC 字幕，未显示")
            return
        }
        guard let trackN = match.trackN,
              let store = subtitleStores[.npc],
              let line = store.line(trackN: trackN, at: match.offsetSeconds) else {
            if let last = lastNpcMissingLogAt, Date().timeIntervalSince(last) < 5 { return }
            lastNpcMissingLogAt = Date()
            diagnosticLog.log("NPC", "命中 NPC 轨=\(match.trackN ?? -1) 但未取到字幕行（npc 库=\(subtitleStores[.npc] != nil)）")
            return
        }
        if lastNpcTrackLine?.id != line.id {
            DiagnosticLog.shared.log("NPC", "显示 NPC 路人对话：轨=\(trackN) 位置=\(String(format: "%.2f", match.offsetSeconds))s")
        }
        lastNpcTrackLine = line
        lastNpcSpeakerRaw = line.speaker
        // 0.2.6：路人对话作为第三路进入显示优先级状态机（主画面或叠加条），
        // 不再固定顶部浮层；过期退场/保持时间由状态机按参数统一管理。
        displayArbiter.ingest(DisplayTrackEvent(
            track: .npc, lineID: line.id,
            cueStart: line.startSeconds, cueEnd: line.endSeconds,
            offset: match.offsetSeconds,
            time: Date().timeIntervalSinceReferenceDate))
        refreshDisplayLayout()
    }

    /// 给诊断快照补上候选轨名（仅警用候选有轨号；带缓存，主线程调用）。
    private func enrichDiagnostic(_ diagnostic: RecognitionDiagnostic) -> RecognitionDiagnostic {
        guard diagnostic.candidateCount > 0 else { return diagnostic }
        var enriched = diagnostic
        let policeStore = subtitleStores[.police]
            ?? subtitleStores.values.first { $0.library == .police }
        func label(for trackN: Int) -> String {
            if let cached = candidateTitleCache[trackN] { return cached }
            let title = policeStore?.trackInfo(trackN: trackN)?.title?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let raw = title.isEmpty ? "轨\(trackN)" : title
            let short = raw.count > 16 ? String(raw.prefix(16)) + "…" : raw
            if candidateTitleCache.count > 400 { candidateTitleCache.removeAll() }
            candidateTitleCache[trackN] = short
            return short
        }
        if let top = enriched.candidateTopTrackN {
            enriched.candidateTopName = label(for: top)
        }
        if let runner = enriched.candidateRunnerTrackN {
            enriched.candidateRunnerName = label(for: runner)
        }
        return enriched
    }

    /// 被识别源/频道筛选过滤的匹配：只记日志（去重），不更新字幕。
    private func logFiltered(_ match: RecognitionMatch, reason: String) {
        let key = "\(match.library.rawValue):\(match.trackN ?? -1):\(reason)"
        guard key != lastFilteredKey else { return }
        lastFilteredKey = key
        diagnosticLog.log("FILTER", "已过滤 \(match.contentID) \(reason)")
    }
}
