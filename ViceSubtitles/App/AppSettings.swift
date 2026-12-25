import SwiftUI
import UIKit

/// 字幕语言显示模式。
enum SubtitleLanguageMode: String, CaseIterable, Identifiable {
    case bilingual
    case chineseOnly
    case englishOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bilingual: return "双语"
        case .chineseOnly: return "仅中文"
        case .englishOnly: return "仅英文"
        }
    }
}

/// 深浅色偏好。
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 主题色（Vice City 霓虹风预设）。
enum AccentTheme: String, CaseIterable, Identifiable {
    case vicePink
    case viceCyan
    case vicePurple
    case sunsetOrange

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .vicePink: return "霓虹粉"
        case .viceCyan: return "海湾青"
        case .vicePurple: return "夜幕紫"
        case .sunsetOrange: return "落日橙"
        }
    }

    var color: Color {
        switch self {
        case .vicePink: return Color(red: 0.96, green: 0.25, blue: 0.55)
        case .viceCyan: return Color(red: 0.05, green: 0.75, blue: 0.80)
        case .vicePurple: return Color(red: 0.55, green: 0.35, blue: 0.95)
        case .sunsetOrange: return Color(red: 0.98, green: 0.55, blue: 0.20)
        }
    }
}


/// 背景模式（V4）：电台主题色 / 预设主题 / 自定义颜色。
enum BackgroundMode: String, CaseIterable, Identifiable {
    case station
    case preset
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .station: return "电台主题色"
        case .preset: return "预设主题"
        case .custom: return "自定义"
        }
    }
}

/// 预设背景主题（参考 ViceFrequency 深色渐变）。
enum BackgroundPreset: String, CaseIterable, Identifiable {
    case viceNeon
    case bayCyan
    case sunset
    case deepBlue
    case pureBlack

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .viceNeon: return "罪城霓虹"
        case .bayCyan: return "海湾青"
        case .sunset: return "落日余晖"
        case .deepBlue: return "深海蓝"
        case .pureBlack: return "纯黑"
        }
    }

    var gradientColors: [Color] {
        switch self {
        case .viceNeon:
            return [Color(red: 0.16, green: 0.04, blue: 0.28),
                    Color(red: 0.38, green: 0.05, blue: 0.30)]
        case .bayCyan:
            return [Color(red: 0.02, green: 0.16, blue: 0.22),
                    Color(red: 0.03, green: 0.30, blue: 0.34)]
        case .sunset:
            return [Color(red: 0.30, green: 0.08, blue: 0.16),
                    Color(red: 0.42, green: 0.16, blue: 0.06)]
        case .deepBlue:
            return [Color(red: 0.03, green: 0.05, blue: 0.16),
                    Color(red: 0.05, green: 0.10, blue: 0.30)]
        case .pureBlack:
            return [.black, .black]
        }
    }
}

extension Color {
    /// "#RRGGBB" <-> Color（自定义背景色持久化用）。
    init?(hexString: String) {
        var hex = hexString.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }

    var hexString: String {
        let uiColor = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(
            format: "#%02X%02X%02X",
            Int((r * 255).rounded()), Int((g * 255).rounded()),
            Int((b * 255).rounded()))
    }
}

/// 识别源（借鉴 ViceFrequency 0.3.4）：全部 / 仅基础包 / 仅警用无线电。
enum RecognitionSource: String, CaseIterable, Identifiable {
    case all
    case base
    case police

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return "全部"
        case .base: return "基础资源包"
        case .police: return "警用无线电"
        }
    }

    /// 该源是否接受某库的匹配事件。
    func accepts(_ library: LibraryKind) -> Bool {
        switch self {
        case .all: return true
        case .base: return library != .police
        case .police: return library == .police
        }
    }
}

/// 识别灵敏度五档预设（0.1.25）：与「命中票数下限 / 判定余量 / 步进间隔」三滑杆联动。
/// 极限+ 为默认 8 票 / 1.45 / 350ms；其余档位逐级收紧。
/// 0.2.0(5) 音频输入源显式选择（主界面分段控件）：默认麦克风，记住上次选择。
/// 串流时所有麦克风参数不生效，引擎使用固定 profile（见 NativeRecognitionEngine.prepare）。
enum AudioInputChoice: String, CaseIterable, Identifiable {
    case microphone
    case xboxStream

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .microphone: return "麦克风"
        case .xboxStream: return "Xbox 串流"
        }
    }

    var iconName: String {
        switch self {
        case .microphone: return "mic.fill"
        case .xboxStream: return "waveform"
        }
    }
}

enum RecognitionSensitivityPreset: String, CaseIterable, Identifiable {
    case extremePlus
    case high
    case balanced
    case powerSaving
    case ultraPowerSaving

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .extremePlus: return "极限+"
        case .high: return "高敏"
        case .balanced: return "均衡"
        case .powerSaving: return "省电"
        case .ultraPowerSaving: return "极省电"
        }
    }

    /// 对应引擎 configureAdvanced 的 sensitivityMode。
    var sensitivityMode: VSSensitivityMode {
        switch self {
        case .extremePlus, .high: return .extreme
        case .balanced: return .balanced
        case .powerSaving, .ultraPowerSaving: return .standard
        }
    }

    var minVotes: Int {
        switch self {
        case .extremePlus: return 8
        case .high: return 9
        case .balanced: return 10
        case .powerSaving: return 11
        case .ultraPowerSaving: return 12
        }
    }

    var margin: Double {
        switch self {
        case .extremePlus: return 1.45
        case .high: return 1.50
        case .balanced: return 1.55
        case .powerSaving: return 1.65
        case .ultraPowerSaving: return 1.75
        }
    }

    /// 步进间隔（毫秒）。
    var stepIntervalMs: Int {
        switch self {
        case .extremePlus: return 350
        case .high: return 380
        case .balanced: return 450
        case .powerSaving: return 500
        case .ultraPowerSaving: return 600
        }
    }
}

/// 全局用户设置，持久化到 UserDefaults。
final class AppSettings: ObservableObject {
    private enum Keys {
        static let fontSize = "settings.fontSize"
        static let appearance = "settings.appearance"
        static let languageMode = "settings.languageMode"
        static let accentTheme = "settings.accentTheme"
        static let backgroundMode = "settings.backgroundMode"
        static let backgroundPreset = "settings.backgroundPreset"
        static let customBackgroundHex = "settings.customBackgroundHex"
        static let hasSeenOnboarding = "settings.hasSeenOnboarding"
        static let recognitionSource = "settings.recognitionSource"
        static let stationFilterEN = "settings.stationFilterEN"
        // 0.1.24 自动沉浸：识别中约 4s 无触摸自动隐藏右上状态/按钮与底部暂停。
        static let autoImmersive = "settings.autoImmersive"
        // 0.1.25 识别与麦克风可调参数（可选：引擎读取 UserDefaults 同键）。
        static let minVotes = "settings.minVotes"
        static let margin = "settings.margin"
        static let stepIntervalMs = "settings.stepIntervalMs"
        static let sensitivityPreset = "settings.sensitivityPreset"
        static let micGain = "settings.micGain"
        static let silenceDb = "settings.silenceDb"
        static let syncOffsetMs = "settings.syncOffsetMs"
        static let micMeasurementMode = "settings.micMeasurementMode"
        static let micSafeMono = "settings.micSafeMono"
        static let npcOverlayEnabled = "settings.npcOverlayEnabled"
        // 0.2.0(5) 音频输入源显式选择：麦克风（默认）/ Xbox 串流（实验性），记住上次选择。
        static let audioInputChoice = "settings.audioInputChoice"
        // 0.2.0(7) NPC 路人浮层可调：字体大小倍率与方块（气泡）大小倍率。
        static let npcOverlayFontScale = "settings.npcOverlayFontScale"
        static let npcOverlayBoxScale = "settings.npcOverlayBoxScale"
    }

    /// 字幕字号（英文行基准，中文行按比例缩放）。范围见 fontSizeRange。
    @Published var fontSize: Double {
        didSet { UserDefaults.standard.set(fontSize, forKey: Keys.fontSize) }
    }

    /// 自动沉浸（0.1.24，默认开）：识别中 4s 无触摸自动隐藏右上状态/按钮与底部暂停。
    @Published var autoImmersive: Bool {
        didSet { UserDefaults.standard.set(autoImmersive, forKey: Keys.autoImmersive) }
    }

    @Published var appearance: AppearanceMode {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    @Published var languageMode: SubtitleLanguageMode {
        didSet { UserDefaults.standard.set(languageMode.rawValue, forKey: Keys.languageMode) }
    }

    @Published var accentTheme: AccentTheme {
        didSet { UserDefaults.standard.set(accentTheme.rawValue, forKey: Keys.accentTheme) }
    }

    @Published var backgroundMode: BackgroundMode {
        didSet { UserDefaults.standard.set(backgroundMode.rawValue, forKey: Keys.backgroundMode) }
    }

    @Published var backgroundPreset: BackgroundPreset {
        didSet { UserDefaults.standard.set(backgroundPreset.rawValue, forKey: Keys.backgroundPreset) }
    }

    /// 自定义背景色（hex 持久化）。
    @Published var customBackgroundColor: Color {
        didSet {
            UserDefaults.standard.set(
                customBackgroundColor.hexString, forKey: Keys.customBackgroundHex)
        }
    }

    /// 首次使用引导是否已看过（首次启动弹一次，设置里可重看）。
    @Published var hasSeenOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasSeenOnboarding, forKey: Keys.hasSeenOnboarding) }
    }

    /// 识别源：全部（默认）/ 仅基础包 / 仅警用无线电。
    /// ViewModel 与 Native 引擎经 UserDefaults 同键读取，识别中切换即时过滤，
    /// 警用库挂载与否在下次开始识别时生效。
    @Published var recognitionSource: RecognitionSource {
        didSet { UserDefaults.standard.set(recognitionSource.rawValue, forKey: Keys.recognitionSource) }
    }

    /// 电台/频道筛选（英文原名，nil=全部频道，默认）。
    @Published var stationFilterEN: String? {
        didSet {
            if let stationFilterEN {
                UserDefaults.standard.set(stationFilterEN, forKey: Keys.stationFilterEN)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.stationFilterEN)
            }
        }
    }

    /// 0.2.4：字号上限 56 → 80（用户反馈希望更大）；实际渲染字号还会按屏高收口
    /// （见 ContentView.effectiveFontSize），保证大字不超出屏幕、不破坏整体排布。
    static let fontSizeRange: ClosedRange<Double> = 18...80

    // MARK: - 0.1.25 识别与麦克风参数（可调，默认按参考预设：极限+ 8/1.45/350ms）

    @Published var minVotes: Double {
        didSet { UserDefaults.standard.set(minVotes, forKey: Keys.minVotes) }
    }

    @Published var margin: Double {
        didSet { UserDefaults.standard.set(margin, forKey: Keys.margin) }
    }

    /// 步进间隔（毫秒），引擎 worker 定时器实际节拍。
    @Published var stepIntervalMs: Double {
        didSet { UserDefaults.standard.set(stepIntervalMs, forKey: Keys.stepIntervalMs) }
    }

    @Published var sensitivityPreset: RecognitionSensitivityPreset {
        didSet { UserDefaults.standard.set(sensitivityPreset.rawValue, forKey: Keys.sensitivityPreset) }
    }

    /// 麦克风增益倍率（1.0...8.0，默认 3.5×）。
    @Published var micGain: Double {
        didSet { UserDefaults.standard.set(micGain, forKey: Keys.micGain) }
    }

    /// 静音阈值 dB（-90...-40，默认 -78 dB）。
    @Published var silenceDb: Double {
        didSet { UserDefaults.standard.set(silenceDb, forKey: Keys.silenceDb) }
    }

    /// 字幕同步偏移 ms（-1000...1000，默认 0；正数让字幕提前）。
    @Published var syncOffsetMs: Double {
        didSet { UserDefaults.standard.set(syncOffsetMs, forKey: Keys.syncOffsetMs) }
    }

    /// 测量模式（.measurement 平坦频响，默认开；关则 .default）。
    @Published var micMeasurementMode: Bool {
        didSet { UserDefaults.standard.set(micMeasurementMode, forKey: Keys.micMeasurementMode) }
    }

    /// 安全单麦档（micPolicy .safeMono；默认关=自动多麦）。
    @Published var micSafeMono: Bool {
        didSet { UserDefaults.standard.set(micSafeMono, forKey: Keys.micSafeMono) }
    }

    /// NPC 路人对话浮层：0.2.4 起默认开启（pan 反馈：路人语音不识别实为浮层默认关闭）；
    /// 仅在 npc 库带 conversations.bin 上下文时命中显示，可按需关闭。
    @Published var npcOverlayEnabled: Bool {
        didSet { UserDefaults.standard.set(npcOverlayEnabled, forKey: Keys.npcOverlayEnabled) }
    }

    /// 0.2.0(5) 音频输入源：麦克风（默认）或 Xbox 串流（实验性）；记住上次选择。
    @Published var audioInputChoice: AudioInputChoice {
        didSet { UserDefaults.standard.set(audioInputChoice.rawValue, forKey: Keys.audioInputChoice) }
    }

    /// 0.2.0(7) NPC 路人对话浮层字体倍率（默认 1.0，0.8–1.8）；只影响 NPC 浮层。
    @Published var npcOverlayFontScale: Double {
        didSet { UserDefaults.standard.set(npcOverlayFontScale, forKey: Keys.npcOverlayFontScale) }
    }

    /// 0.2.0(7) NPC 路人对话浮层方块（气泡）倍率（默认 1.0，0.8–1.5）；只影响 NPC 浮层。
    @Published var npcOverlayBoxScale: Double {
        didSet { UserDefaults.standard.set(npcOverlayBoxScale, forKey: Keys.npcOverlayBoxScale) }
    }

    /// 0.2.6 显示优先级排序（默认 / 警察优先 / 路人优先 三预设 + 拖拽自定义）；
    /// ViewModel 每个评估 tick 从 UserDefaults 同键读取，改完即时生效。
    @Published var displayPriorityOrder: [DisplayTrack] {
        didSet {
            let normalized = DisplayPriorityOrder.normalized(displayPriorityOrder)
            if normalized != displayPriorityOrder {
                displayPriorityOrder = normalized
                return
            }
            DisplayPriorityOrder.save(displayPriorityOrder)
        }
    }

    /// 当前排序对应的预设（自定义排序时为 nil）。
    var displayPriorityPreset: DisplayPriorityPreset? {
        DisplayPriorityOrder.preset(for: displayPriorityOrder)
    }

    /// 当前参数是否与某一档预设完全一致；否则为手动微调。
    var matchingPreset: RecognitionSensitivityPreset? {
        RecognitionSensitivityPreset.allCases.first {
            $0.minVotes == Int(minVotes.rounded())
                && abs($0.margin - margin) < 0.001
                && $0.stepIntervalMs == Int(stepIntervalMs.rounded())
        }
    }

    /// 应用五档预设：同时更新三滑杆与引擎灵敏度档。
    func applyPreset(_ preset: RecognitionSensitivityPreset) {
        sensitivityPreset = preset
        minVotes = Double(preset.minVotes)
        margin = preset.margin
        stepIntervalMs = Double(preset.stepIntervalMs)
    }

    init() {
        let defaults = UserDefaults.standard
        let storedFontSize = defaults.double(forKey: Keys.fontSize)
        fontSize = storedFontSize > 0 ? storedFontSize : 34
        appearance = AppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        languageMode = SubtitleLanguageMode(rawValue: defaults.string(forKey: Keys.languageMode) ?? "") ?? .bilingual
        accentTheme = AccentTheme(rawValue: defaults.string(forKey: Keys.accentTheme) ?? "") ?? .vicePink
        backgroundMode = BackgroundMode(
            rawValue: defaults.string(forKey: Keys.backgroundMode) ?? "") ?? .station
        backgroundPreset = BackgroundPreset(
            rawValue: defaults.string(forKey: Keys.backgroundPreset) ?? "") ?? .viceNeon
        customBackgroundColor = Color(
            hexString: defaults.string(forKey: Keys.customBackgroundHex) ?? "")
            ?? Color(red: 0.16, green: 0.04, blue: 0.28)
        hasSeenOnboarding = defaults.bool(forKey: Keys.hasSeenOnboarding)
        autoImmersive = defaults.object(forKey: Keys.autoImmersive) as? Bool ?? true
        // 0.2.5：设置页删除「识别源与频道筛选」——被动识别是游戏播什么就认什么，筛选只会漏。
        // 字段保留供既有调用读取，但强制回到「全部 / 不筛选」，并清掉旧版本可能保存过的筛选值，
        // 避免旧数据继续把电台/频道滤掉。
        defaults.removeObject(forKey: Keys.recognitionSource)
        defaults.removeObject(forKey: Keys.stationFilterEN)
        recognitionSource = .all
        stationFilterEN = nil

        // 0.1.25：默认按「极限+」8 / 1.45 / 350ms 与参考麦克风默认 3.5× / -78dB / 0ms。
        let baselinePreset = RecognitionSensitivityPreset.extremePlus
        minVotes = (defaults.object(forKey: Keys.minVotes) as? Double) ?? Double(baselinePreset.minVotes)
        margin = (defaults.object(forKey: Keys.margin) as? Double) ?? baselinePreset.margin
        stepIntervalMs = (defaults.object(forKey: Keys.stepIntervalMs) as? Double)
            ?? Double(baselinePreset.stepIntervalMs)
        sensitivityPreset = RecognitionSensitivityPreset(
            rawValue: defaults.string(forKey: Keys.sensitivityPreset) ?? "") ?? baselinePreset
        micGain = (defaults.object(forKey: Keys.micGain) as? Double) ?? 3.5
        silenceDb = (defaults.object(forKey: Keys.silenceDb) as? Double) ?? -78
        syncOffsetMs = (defaults.object(forKey: Keys.syncOffsetMs) as? Double) ?? 0
        micMeasurementMode = defaults.object(forKey: Keys.micMeasurementMode) as? Bool ?? true
        micSafeMono = defaults.object(forKey: Keys.micSafeMono) as? Bool ?? false
        npcOverlayEnabled = OverlayDefaults.npcOverlayEnabled(
            stored: defaults.object(forKey: Keys.npcOverlayEnabled))
        audioInputChoice = AudioInputChoice(
            rawValue: defaults.string(forKey: Keys.audioInputChoice) ?? "") ?? .microphone
        npcOverlayFontScale = defaults.object(forKey: Keys.npcOverlayFontScale) as? Double ?? 1.0
        npcOverlayBoxScale = defaults.object(forKey: Keys.npcOverlayBoxScale) as? Double ?? 1.0
        displayPriorityOrder = DisplayPriorityOrder.load(from: defaults)
    }
}
