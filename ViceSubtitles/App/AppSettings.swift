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

    static let fontSizeRange: ClosedRange<Double> = 18...56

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
        recognitionSource = RecognitionSource(
            rawValue: defaults.string(forKey: Keys.recognitionSource) ?? "") ?? .all
        let storedFilter = defaults.string(forKey: Keys.stationFilterEN)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        stationFilterEN = (storedFilter?.isEmpty == false) ? storedFilter : nil
    }
}
