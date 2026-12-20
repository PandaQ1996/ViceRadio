import SwiftUI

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

/// 全局用户设置，持久化到 UserDefaults。
final class AppSettings: ObservableObject {
    private enum Keys {
        static let fontSize = "settings.fontSize"
        static let appearance = "settings.appearance"
        static let languageMode = "settings.languageMode"
        static let accentTheme = "settings.accentTheme"
    }

    /// 字幕字号（英文行基准，中文行按比例缩放）。范围见 fontSizeRange。
    @Published var fontSize: Double {
        didSet { UserDefaults.standard.set(fontSize, forKey: Keys.fontSize) }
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

    static let fontSizeRange: ClosedRange<Double> = 18...56

    init() {
        let defaults = UserDefaults.standard
        let storedFontSize = defaults.double(forKey: Keys.fontSize)
        fontSize = storedFontSize > 0 ? storedFontSize : 34
        appearance = AppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        languageMode = SubtitleLanguageMode(rawValue: defaults.string(forKey: Keys.languageMode) ?? "") ?? .bilingual
        accentTheme = AccentTheme(rawValue: defaults.string(forKey: Keys.accentTheme) ?? "") ?? .vicePink
    }
}
