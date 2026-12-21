import Foundation

/// 指纹库类型，与资源包里的库划分对应（上游 base_packs 三包 + 警用包）。
/// rawValue 即资源包目录名 / manifest id：radio、music、npc、police。
enum LibraryKind: String, CaseIterable, Codable {
    /// 电台节目（主持人串场、广告、新闻等，背景域）
    case radio
    /// 歌曲（背景域）
    case music
    /// NPC 环境对话（前景域）
    case npc
    /// 警用对讲（二期可选库，默认不下载，前景域）
    case police

    var displayName: String {
        switch self {
        case .radio: return "电台"
        case .music: return "歌曲"
        case .npc: return "NPC 对话"
        case .police: return "警用对讲"
        }
    }

    /// 引擎双域角色：radio/music 背景，npc/police 前景。
    var engineRole: VSLibraryRole {
        switch self {
        case .radio, .music: return .background
        case .npc: return VSLibraryRole(rawValue: 1) ?? .background
        case .police: return .police
        }
    }
}

/// 一次识别匹配事件：引擎锁定某库某轨的某个位置。
struct RecognitionMatch: Identifiable, Equatable {
    let id = UUID()
    /// "库:轨号"，如 "radio:1234"；Mock 演示为 "demo_radio_001" 等。
    let contentID: String
    let library: LibraryKind
    /// 1-based 轨号（tracks.n）；Mock 演示为 nil。
    let trackN: Int?
    /// 电台 id（非电台内容可为 nil；真引擎不返回，查字幕库补齐）。
    let stationID: String?
    /// 电台显示名（引擎不返回，由字幕库 tracks 表补齐，可为 nil）。
    let stationName: String?
    /// 内容标题（歌名/节目名等，可为 nil）。
    let title: String?
    /// 当前播放位置，单位秒（轨内相对时间，引擎 pos_sec）。
    let offsetSeconds: Double
    /// 置信度（引擎 confidence 原值，定义见 VSEngineBridge.h，
    /// 不保证归一化到 0...1，UI 展示前先钳制）。
    let confidence: Double
    /// 匹配票数（引擎 votes；Mock 为 nil）。诊断/调试展示用。
    let votes: Int?
    /// 事件产生时间（本机时钟）。
    let timestamp: Date

    init(
        contentID: String,
        library: LibraryKind,
        trackN: Int? = nil,
        stationID: String? = nil,
        stationName: String? = nil,
        title: String? = nil,
        offsetSeconds: Double,
        confidence: Double,
        votes: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.contentID = contentID
        self.library = library
        self.trackN = trackN
        self.stationID = stationID
        self.stationName = stationName
        self.title = title
        self.offsetSeconds = offsetSeconds
        self.confidence = confidence
        self.votes = votes
        self.timestamp = timestamp
    }
}

enum RecognitionError: LocalizedError {
    /// 引擎未就绪（如资源包缺失、索引打开失败）。
    case engineNotReady(String)
    case fingerprintDatabaseMissing(String)
    case underlying(String)

    var errorDescription: String? {
        switch self {
        case .engineNotReady(let detail):
            return "识别引擎未就绪：\(detail)"
        case .fingerprintDatabaseMissing(let path):
            return "找不到指纹库文件：\(path)，请先下载资源包。"
        case .underlying(let detail):
            return detail
        }
    }
}

/// 识别引擎抽象层。
///
/// 数据流：AudioCapture 采集麦克风 -> 按帧回调 PCM -> `feed(pcm:sampleRate:)`
/// -> 引擎内部做指纹匹配 -> 通过 `onMatch` 回调 RecognitionMatch
/// -> 上层按 library + trackN + offsetSeconds 查字幕库显示双语字幕。
///
/// 线程约定：
/// - `feed` 在音频采集队列上调用，必须非阻塞、尽快返回；真引擎内部
///   把 PCM 拷入 SPSC 环形缓冲，匹配计算在 worker 线程 step。
///   feed 是单生产者：同一时刻只能有一个采集源在喂。
/// - `onMatch` 可在任意队列回调，上层负责切回主线程更新 UI。
/// - `start/stop` 在主线程调用；`prepare` 可在后台队列调用
///   （警用库挂载耗时，勿堵主线程），完成后再回主线程 start。
protocol RecognitionEngine: AnyObject {
    /// 引擎是否已加载指纹库、可开始识别。
    var isReady: Bool { get }
    /// 匹配事件回调（任意队列）。
    var onMatch: ((RecognitionMatch) -> Void)? { get set }
    /// 诊断快照回调（任意队列）：每次 step 都发（含未锁定），
    /// 供诊断页实时分数与诊断日志调参。见 Diagnostics/DiagnosticLog.swift。
    var onDiagnostic: ((RecognitionDiagnostic) -> Void)? { get set }

    /// 加载指纹库等一次性准备。失败抛 RecognitionError
    /// （资源包不存在时明确报错提示先下载，不崩溃）。
    func prepare() throws

    /// 开始识别（此后 feed 的 PCM 会被处理）。
    func start() throws

    /// 停止识别并停 worker 线程（保留已加载的指纹库，可再次 start）。
    func stop()

    /// 喂入一帧单声道 Float32 PCM，采样率见 AudioCapture.targetSampleRate
    /// （22050 Hz；引擎内部重采样到 11025 Hz 做指纹匹配）。
    func feed(pcm: [Float], sampleRate: Double)
}
