import SwiftUI
import UIKit

/// Vice City 视觉系统（iPadOS 16.6 可用 API，无 Liquid Glass）。
///
/// 设计原则：
/// - 深海军蓝黑为底，霓虹粉/海湾青只做描边、徽章、状态与按钮点缀，
///   字幕正文保持高对比白，避免整屏霓虹影响副屏阅读。
/// - 电台主题色由台名哈希稳定映射到一组克制的霓虹色板，
///   同一电台每次同色；库类型（电台/歌曲/NPC/警用）有固定语义色。
/// - 所有渐变/描边/辉光都用普通 SwiftUI Shape + shadow 实现，
///   iPad mini 6 上无性能负担。
/// 圆角三档（0.1.12 统一）：控件 / 卡片 / 图标，全 App 只用这三档，
/// 不再各写魔法数。唯一例外：28×16 的微型色板预览（SettingsView
/// 预设主题色块）保留 4pt——control 档 13pt 已接近其高度一半，
/// 会把矩形预览压成胶囊形，失去色块本意。
enum ViceRadius {
    /// 控件：按钮、胶囊、小图标底座。
    static let control: CGFloat = 13
    /// 卡片：ViceCard、预览卡、说明卡。
    static let card: CGFloat = 23
    /// 图标：台标徽章、引导页图标底座。
    static let icon: CGFloat = 27
}

/// 主题色对比度工具（20 共享）：原为 ContentView 私有函数，
/// ResourcePackView 浅色压暗也要用，抽到此处共用一份实现，
/// 避免各页复制亮度算法后阈值/公式漂移。
enum ViceColorContrast {
    private static func rgbComponents(of color: Color)
        -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }

    /// WCAG 相对亮度（sRGB 线性化）。
    private static func relativeLuminance(r: CGFloat, g: CGFloat,
                                          b: CGFloat) -> Double {
        func linearized(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.03928
                ? value / 12.92
                : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearized(r)
            + 0.7152 * linearized(g)
            + 0.0722 * linearized(b)
    }

    /// 等比压暗到目标亮度以内；已够暗则原样返回。
    static func darkened(_ color: Color,
                         maxLuminance: Double) -> Color {
        let (r, g, b) = rgbComponents(of: color)
        let luminance = relativeLuminance(r: r, g: g, b: b)
        guard luminance > maxLuminance, luminance > 0 else {
            return color
        }
        // 线性亮度约随缩放系数 2.2 次方变化，反推系数。
        let factor = CGFloat(pow(maxLuminance / luminance, 1.0 / 2.2))
        return Color(red: Double(r * factor),
                     green: Double(g * factor),
                     blue: Double(b * factor))
    }

    /// 两色按比例混合（fraction 为 other 占比）。
    static func blended(_ color: Color, with other: Color,
                        fraction: Double) -> Color {
        let a = rgbComponents(of: color)
        let b = rgbComponents(of: other)
        let f = CGFloat(fraction)
        return Color(red: Double(a.r + (b.r - a.r) * f),
                     green: Double(a.g + (b.g - a.g) * f),
                     blue: Double(a.b + (b.b - a.b) * f))
    }
}

enum VicePalette {
    static let neonPink = Color(red: 0.96, green: 0.26, blue: 0.55)
    static let bayCyan = Color(red: 0.06, green: 0.76, blue: 0.80)
    static let sunsetOrange = Color(red: 0.98, green: 0.55, blue: 0.20)
    static let nightPurple = Color(red: 0.55, green: 0.35, blue: 0.95)
    static let palmGreen = Color(red: 0.20, green: 0.85, blue: 0.55)
    static let gold = Color(red: 0.98, green: 0.80, blue: 0.25)

    /// 深色底渐变（主场景）。
    static let nightBackground = LinearGradient(
        colors: [
            Color(red: 0.027, green: 0.031, blue: 0.070),
            Color(red: 0.063, green: 0.063, blue: 0.165),
            Color(red: 0.043, green: 0.024, blue: 0.086)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// 浅色底渐变（跟随系统浅色时，仍保留粉青氛围但保证可读）。
    static let dayBackground = LinearGradient(
        colors: [
            Color(red: 0.965, green: 0.945, blue: 0.985),
            Color(red: 0.925, green: 0.965, blue: 0.985),
            Color(red: 0.985, green: 0.935, blue: 0.955)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func background(for scheme: ColorScheme) -> LinearGradient {
        scheme == .dark ? nightBackground : dayBackground
    }

    /// 卡片底色（半透明，随深浅色调整）。
    static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.72)
    }

    static func cardStroke(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }

    /// 粉→青品牌渐变（描边、按钮、徽章）。
    static let brandGradient = LinearGradient(
        colors: [neonPink, nightPurple, bayCyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func libraryColor(_ kind: LibraryKind?) -> Color {
        switch kind {
        case .radio: return neonPink
        case .music: return gold
        case .npc: return palmGreen
        case .police: return bayCyan
        case nil: return .secondary
        }
    }
}

/// 电台主题：由台名稳定哈希选色板 + 生成台标缩写。
struct StationTheme {
    /// 背景渐变两端（方案 2：取游戏图标底色，见 stationPalettes 审计表）。
    let primary: Color
    let secondary: Color
    let monogram: String
    /// 游戏内真实台标 asset 名（Assets.xcassets station-*），无匹配为 nil 走字母徽章。
    var logoAsset: String? = nil
    /// 背景为浅底（白/黄/橙等图标底色）时为 true，正文改深字保证对比度。
    var isLightBackground: Bool = false
    /// 点播节目整幅方形图（非透明台标）：按与徽章一致的圆角方形裁切，
    /// 与电台透明台标统一为方形主体，不再做径向渐隐。
    var isShowArtwork: Bool = false

    /// 主场景正文色：浅底深字、深底白字（逐台对比度审计见 stationPalettes）。
    var foreground: Color {
        isLightBackground
            ? Color(red: 0.08, green: 0.08, blue: 0.10)
            : .white
    }

    private static let logoKeywords: [(String, String)] = [
        ("afrobank", "afrobank-fm"), ("back country", "back-country-radio"),
        ("chamber", "the-chamber-106-6"), ("circoloco", "circoloco-records-radio"),
        ("cocoteo", "cocoteo-fm"), ("dirty south", "dirty-south-classics"),
        ("emotion", "emotion-98-3"), ("flash fm", "flash-fm"),
        ("gloriana", "gloriana-blues-radio"), ("honey fm", "honey-fm"),
        ("kaleidoscope", "kaleidoscope-fm"), ("leonida jazz", "leonida-jazz-radio"),
        ("la ola", "radio-la-ola"), ("on-u", "radio-on-u"),
        ("stockyard", "stockyard-fm"), ("symphony", "symphony-fm"),
        ("the wipe", "the-wipe"), ("v-rock", "v-rock"),
        ("vcrr", "vcrr"), ("vice city rap", "vcrr"),
        ("vice city police", "vice-city-police"), ("police", "vice-city-police"),
        ("vice city fm", "vice-city-fm"), ("wktt", "wktt"),
        ("hit the bricks", "wktt"), ("richard bastion", "wktt"),
        ("dr. nita", "the-wipe"), ("el otro lado", "the-wipe"), ("she got assets", "the-wipe"),
        ("drunk kings", "drunk-kings"), ("final act", "final-act"),
        ("fuck, marry, murder", "fuck-marry-murder"), ("liquid city", "liquid-city"),
        ("safe trap", "the-safe-trap"), ("sniper of la perle", "the-sniper-of-la-perle"),
        ("vault radio", "the-vault-radio"), ("vice city true stories", "vice-city-true-stories"),
        // 官方轮盘有 Thrillbilly Mud Club Radio（0.1.14 补映射，
        // 0.1.15 补 512 透明台标 PNG：GTA Wiki Thrillbilly-GTAVI-Logo 抠底缩制）。
        ("thrillbilly", "thrillbilly-mud-club-radio"),
        ("mud club", "thrillbilly-mud-club-radio"),
        ("worldwide", "worldwide-fm"),
    ]


    /// 每电台/节目背景（0.1.14 修订：官方电台轮盘图标实测底色）。
    ///
    /// 审计方法：从 GTA Wiki 抓取 30 张 `GTAVI-Icon-RadioWheel.png`
    /// （23 个电台 + 7 个点播节目），图标本体是带底色的整幅方图，
    /// 直接采样上下主色作为渐变两端（数据见 radio-audit/official.json）；
    /// 保留现有 512px 透明台标，只替换背景底色，不拿 217px 轮盘图当台标。
    /// 官方底色里 8 个台白字/黑字对比不足 4.5:1（Circoloco、Cocoteo、
    /// Emotion 98.3、La Ola、The Vault、Thrillbilly、Vice City FM、
    /// Vice City True Stories），按最小修改量把亮端/暗端微调，目标主色
    /// 对比 ≥5.2:1（正文大字 + 0.25 阴影）；其余原样用官方色。
    /// 元组第三项 = 是否浅底（true 时正文用深字，见 foreground）。
    private static let stationPalettes: [String: (Color, Color, Bool)] = [
        // 官方 #E7E3D7/#E7E3D7 米白（台标棕字）→ 深字 14.3:1
        "afrobank-fm": (Color(red: 0.906, green: 0.890, blue: 0.843), Color(red: 0.906, green: 0.890, blue: 0.843), true),
        // 官方 #CABCA5 牛皮纸米色（旧版误用深海军蓝）→ 深字 9.8:1
        "back-country-radio": (Color(red: 0.792, green: 0.737, blue: 0.647), Color(red: 0.792, green: 0.737, blue: 0.647), true),
        // 官方 #FF1819 正红；微提亮到 #FF3D3E 保证深字 5.2:1（台标黑字红底）
        "circoloco-records-radio": (Color(red: 1.000, green: 0.239, blue: 0.243), Color(red: 1.000, green: 0.239, blue: 0.243), true),
        // 官方 #DA349E→#A3A1F3 粉紫渐变；亮端微提到 #E052AD 深字 5.2:1
        "cocoteo-fm": (Color(red: 0.877, green: 0.323, blue: 0.677), Color(red: 0.639, green: 0.631, blue: 0.953), true),
        // 官方 #3F3D3F 炭灰 → 白字 10.8:1
        "dirty-south-classics": (Color(red: 0.247, green: 0.239, blue: 0.247), Color(red: 0.247, green: 0.239, blue: 0.247), false),
        // 官方 #000000 纯黑（节目封面）→ 白字 21:1
        "drunk-kings": (Color(red: 0.000, green: 0.000, blue: 0.000), Color(red: 0.000, green: 0.000, blue: 0.000), false),
        // 官方 #FC7B50→#E3252F 珊瑚橙红（旧版误用近白粉）；暗端微提到 #E9575F 深字 5.2:1
        "emotion-98-3": (Color(red: 0.988, green: 0.482, blue: 0.314), Color(red: 0.914, green: 0.341, blue: 0.373), true),
        // 官方 #0D131B→#243C55 深蓝黑 → 白字 11.3:1
        "final-act": (Color(red: 0.051, green: 0.075, blue: 0.106), Color(red: 0.141, green: 0.235, blue: 0.333), false),
        // 官方 #FF5B99→#FCA650 粉橙（旧版误用淡紫白）→ 深字 6.3:1
        "flash-fm": (Color(red: 1.000, green: 0.357, blue: 0.600), Color(red: 0.988, green: 0.651, blue: 0.314), true),
        // 官方 #CCCBCB→#B8A0A0 灰粉 → 深字 7.5:1
        "fuck-marry-murder": (Color(red: 0.800, green: 0.796, blue: 0.796), Color(red: 0.722, green: 0.627, blue: 0.627), true),
        // 官方 #F2C761 金黄 → 深字 11.4:1
        "gloriana-blues-radio": (Color(red: 0.949, green: 0.780, blue: 0.380), Color(red: 0.949, green: 0.780, blue: 0.380), true),
        // 官方 #2D2720 暖深棕（蜜蜂橙字）→ 白字 14.8:1
        "honey-fm": (Color(red: 0.176, green: 0.153, blue: 0.125), Color(red: 0.176, green: 0.153, blue: 0.125), false),
        // 官方 #930AFF 亮紫（旧版误用近黑暖底）→ 白字 5.6:1
        "kaleidoscope-fm": (Color(red: 0.576, green: 0.039, blue: 1.000), Color(red: 0.576, green: 0.039, blue: 1.000), false),
        // 官方 #A852D7→#482C75 紫（白字手写标）；亮端压暗到 #9649C0 白字 5.2:1
        "radio-la-ola": (Color(red: 0.590, green: 0.288, blue: 0.755), Color(red: 0.282, green: 0.173, blue: 0.459), false),
        // 官方 #E4E4E4 浅灰白（蓝色 LJ 标，旧版误用深蓝底）→ 深字 14.4:1
        "leonida-jazz-radio": (Color(red: 0.894, green: 0.894, blue: 0.894), Color(red: 0.894, green: 0.894, blue: 0.894), true),
        // 0.1.24 皆您电台（Radio On-U）：红黄绿三色圆徽，背景改三段渐变（白字，见 backgroundColors）。
        "radio-on-u": (Color(red: 0.72, green: 0.55, blue: 0.16), Color(red: 0.14, green: 0.42, blue: 0.22), false),
        // 官方 #D0E0E4→#2CC9FD 浅蓝网格（白字 SFM，旧版误用纯白）→ 深字 9.5:1
        "stockyard-fm": (Color(red: 0.816, green: 0.878, blue: 0.894), Color(red: 0.173, green: 0.788, blue: 0.992), true),
        // 官方 #E1E2E2 浅灰 → 深字 14.1:1
        "symphony-fm": (Color(red: 0.882, green: 0.886, blue: 0.886), Color(red: 0.882, green: 0.886, blue: 0.886), true),
        // 官方 #262223 近黑暖灰（红哥特字）→ 白字 15.7:1
        "the-chamber-106-6": (Color(red: 0.149, green: 0.133, blue: 0.137), Color(red: 0.149, green: 0.133, blue: 0.137), false),
        // 官方 #EF7A4A→#B2D489 橙绿插画 → 深字 6.6:1
        "the-safe-trap": (Color(red: 0.937, green: 0.478, blue: 0.290), Color(red: 0.698, green: 0.831, blue: 0.537), true),
        // 官方 #060303 近黑（暗红封面）→ 白字 20.6:1
        "the-sniper-of-la-perle": (Color(red: 0.024, green: 0.012, blue: 0.012), Color(red: 0.016, green: 0.012, blue: 0.012), false),
        // 官方 #E73449→#D01D70 红品（整幅封面）；暗端微压到 #CB2E40/#CE1D6F 白字 5.2:1
        "the-vault-radio": (Color(red: 0.797, green: 0.179, blue: 0.252), Color(red: 0.808, green: 0.113, blue: 0.435), false),
        // 官方 #D8D8D8 浅灰（蓝字，旧版误用浅天蓝白）→ 深字 12.8:1
        "the-wipe": (Color(red: 0.847, green: 0.847, blue: 0.847), Color(red: 0.847, green: 0.847, blue: 0.847), true),
        // 官方 #EA5A22→#A03A0D 橙（旧版缺此台）；亮端压暗到 #BA481B 白字 5.2:1
        "thrillbilly-mud-club-radio": (Color(red: 0.730, green: 0.281, blue: 0.106), Color(red: 0.627, green: 0.227, blue: 0.051), false),
        // 官方 #9F222C 暗红（白 ROCK）→ 白字 7.7:1
        "v-rock": (Color(red: 0.624, green: 0.133, blue: 0.173), Color(red: 0.624, green: 0.133, blue: 0.173), false),
        // 官方 #AF68BA→#FD51A5 紫粉（旧版误用深海军紫）→ 深字 5.2:1
        "vice-city-fm": (Color(red: 0.704, green: 0.440, blue: 0.744), Color(red: 0.992, green: 0.318, blue: 0.647), true),
        // 官方 #12262D 深青黑（黄字）→ 白字 15.7:1
        "vcrr": (Color(red: 0.071, green: 0.149, blue: 0.176), Color(red: 0.071, green: 0.149, blue: 0.176), false),
        // 官方 #2A3030→#E2E0DC 黑白封面上暗下亮；暗端提亮到 #878A8A 深字 5.2:1
        "vice-city-true-stories": (Color(red: 0.528, green: 0.541, blue: 0.541), Color(red: 0.886, green: 0.878, blue: 0.863), true),
        // 官方 #223F96 宝蓝（白鹰红字）→ 白字 9.5:1
        "wktt": (Color(red: 0.133, green: 0.247, blue: 0.588), Color(red: 0.133, green: 0.247, blue: 0.588), false),
        // 官方 #FE5808 橙（紫标）→ 深字 5.8:1
        "worldwide-fm": (Color(red: 0.996, green: 0.345, blue: 0.031), Color(red: 0.996, green: 0.345, blue: 0.031), true),
        // 警察对讲：VCPD 警徽蓝深底衬银色警徽（各机构共用）。
        "vice-city-police": (Color(red: 0.03, green: 0.10, blue: 0.28), Color(red: 0.06, green: 0.18, blue: 0.42), false),
        // liquid-city 图与 honey-fm 为同一张透明图（疑似错图，待核资源），
        // 暂按蜂蜜字处理：深棕底、透明主体，与电台同呈现。
        "liquid-city": (Color(red: 0.14, green: 0.07, blue: 0.02), Color(red: 0.24, green: 0.12, blue: 0.03), false),
    ]

    /// 整幅方形图（不透明、无透明主体）的节目/电台图：按与徽章相同的
    /// 圆角方形裁切呈现（0.1.14，去掉原来显成圆形模糊的径向渐隐）。
    /// 其余台标均为透明底抠图，直接浮在背景上（已逐张核对 alpha）。
    private static let showArtworkAssets: Set<String> = [
        "the-vault-radio", "drunk-kings", "final-act",
        "fuck-marry-murder", "the-safe-trap",
        "the-sniper-of-la-perle", "vice-city-true-stories",
    ]

    /// 未知电台兜底色板：霓虹色相压暗到白字可读（原亮色板白字对比不足）。
    private static let palettes: [(Color, Color, Bool)] = [
        (Color(red: 0.30, green: 0.04, blue: 0.16), Color(red: 0.38, green: 0.14, blue: 0.04), false),
        (Color(red: 0.02, green: 0.20, blue: 0.24), Color(red: 0.16, green: 0.10, blue: 0.34), false),
        (Color(red: 0.18, green: 0.10, blue: 0.34), Color(red: 0.34, green: 0.06, blue: 0.20), false),
        (Color(red: 0.34, green: 0.16, blue: 0.03), Color(red: 0.36, green: 0.24, blue: 0.04), false),
        (Color(red: 0.04, green: 0.24, blue: 0.14), Color(red: 0.02, green: 0.22, blue: 0.26), false),
        (Color(red: 0.32, green: 0.22, blue: 0.03), Color(red: 0.36, green: 0.06, blue: 0.18), false)
    ]

    static func make(stationName: String?, library: LibraryKind?,
                     policeLogoAsset: String = "vice-city-police") -> StationTheme {
        let name = stationName?.trimmingCharacters(in: .whitespaces) ?? ""
        // FNV-1a 稳定哈希（不用 Swift Hasher，它每次启动种子不同）。
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let lower = name.lowercased()
        // 警察对讲无电台名，按地点映射的机构警徽图标（默认 VCPD）。
        let logoAsset = library == .police
            ? policeLogoAsset
            : logoKeywords.first { lower.contains($0.0) }?.1
        // 专属主题色优先（logo 主色深色渐变），无匹配走哈希色板。
        // 各机构警徽共用警徽蓝主题（与电台图标同呈现：透明底+辉光）。
        let palette = (library == .police
            ? stationPalettes["vice-city-police"]
            : logoAsset.flatMap { stationPalettes[$0] })
            // 未识别电台兜底（0.1.16）：原紫调 (0.10,0.07,0.26)/(0.22,0.05,0.22)
            // 在「尚未识别到电台」时像某台主题色残留（真机万花筒 FM 未映射时
            // 被误读成「背景紫残留」）；改中性深海军蓝，与未识别状态一致。
            ?? (name.isEmpty
                ? (Color(red: 0.055, green: 0.065, blue: 0.14),
                   Color(red: 0.085, green: 0.055, blue: 0.17), false)
                : palettes[Int(hash % UInt64(palettes.count))])
        return StationTheme(
            primary: palette.0,
            secondary: palette.1,
            monogram: monogram(for: name, library: library),
            logoAsset: logoAsset,
            isLightBackground: palette.2,
            isShowArtwork: logoAsset.map { showArtworkAssets.contains($0) } ?? false
        )
    }

    private static func monogram(for name: String, library: LibraryKind?) -> String {
        let words = name
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if words.count >= 2 {
            return words.prefix(2).compactMap { $0.first }.map(String.init).joined().uppercased()
        }
        if let word = words.first {
            return String(word.prefix(2)).uppercased()
        }
        switch library {
        case .music: return "♪"
        case .npc: return "NPC"
        case .police: return "PD"
        default: return "FM"
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: [primary, secondary], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 页面背景色段（0.1.24）：皆您电台 Radio On-U 的台标是红黄绿圆徽，
    /// 单色采样会把背景压成一片金黄，这里改回红→黄→绿三段渐变；
    /// 其余电台仍为主/辅两色。
    var backgroundColors: [Color] {
        if logoAsset == "radio-on-u" {
            return [Color(red: 0.60, green: 0.12, blue: 0.12),
                    Color(red: 0.72, green: 0.55, blue: 0.16),
                    Color(red: 0.14, green: 0.42, blue: 0.22)]
        }
        return [primary, secondary]
    }
}

/// 主场景背景：深底渐变 + 两团克制的霓虹辉光 + 底部落日细线。
struct ViceBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            VicePalette.background(for: colorScheme)
            // 左上粉、右下青的低透明辉光，模拟霓虹灯晕染。
            RadialGradient(
                colors: [VicePalette.neonPink.opacity(colorScheme == .dark ? 0.20 : 0.12), .clear],
                center: .topLeading, startRadius: 0, endRadius: 520
            )
            RadialGradient(
                colors: [VicePalette.bayCyan.opacity(colorScheme == .dark ? 0.16 : 0.10), .clear],
                center: .bottomTrailing, startRadius: 0, endRadius: 560
            )
            VStack {
                Spacer()
                LinearGradient(
                    colors: [.clear, VicePalette.neonPink.opacity(0.55),
                             VicePalette.sunsetOrange.opacity(0.55), .clear],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(height: 2)
                .opacity(0.7)
            }
        }
        .ignoresSafeArea()
    }
}

/// 统一卡片外观：半透明底 + 细描边 + 大圆角。
struct ViceCard: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = ViceRadius.card
    var highlighted: Bool = false
    var highlightColors: [Color] = [VicePalette.neonPink, VicePalette.bayCyan]

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(VicePalette.cardFill(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        highlighted
                            ? AnyShapeStyle(LinearGradient(
                                colors: highlightColors,
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                            : AnyShapeStyle(VicePalette.cardStroke(for: colorScheme)),
                        lineWidth: highlighted ? 1.6 : 1
                    )
            )
            .shadow(
                color: highlighted ? VicePalette.neonPink.opacity(0.18) : Color.black.opacity(0.10),
                radius: highlighted ? 18 : 10, x: 0, y: 6
            )
    }
}

extension View {
    func viceCard(cornerRadius: CGFloat = ViceRadius.card, highlighted: Bool = false,
                  highlightColors: [Color] = [VicePalette.neonPink, VicePalette.bayCyan]) -> some View {
        modifier(ViceCard(cornerRadius: cornerRadius, highlighted: highlighted,
                          highlightColors: highlightColors))
    }
}

/// 0.2.2（P2）：台标 PNG 解码缓存，避免 StationBadge 30fps 刷新时反复读盘解码。
enum StationLogoCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(named name: String) -> UIImage? {
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let path = Bundle.main.path(forResource: name, ofType: "png"),
              let image = UIImage(contentsOfFile: path) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }
}

/// 电台台标徽章：主题渐变圆角方块 + 缩写 + 底部声波条。
/// 识别/锁定状态下外圈呼吸辉光（TimelineView，iPadOS 16 可用）。
struct StationBadge: View {
    let theme: StationTheme
    let isActive: Bool
    var size: CGFloat = 84

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { context in
            let phase = isActive
                ? 0.5 + 0.5 * sin(context.date.timeIntervalSinceReferenceDate * 2.2)
                : 0.0
            ZStack {
                if let logo = theme.logoAsset,
                   let uiImage = StationLogoCache.image(named: logo) {
                    if theme.isShowArtwork {
                        // 点播节目整幅方形图（0.1.14）：原径向渐隐遮罩在真机上
                        // 呈「圆形模糊」，现改为与字母徽章一致的圆角方形
                        // （圆角 = size * 0.26，连续曲率），整幅图铺满、裁切，
                        // 只加一圈薄高光描边，与其余台标保持同一卡片感。
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: size, height: size)
                            .clipShape(RoundedRectangle(
                                cornerRadius: size * 0.26, style: .continuous))
                            .overlay(
                                RoundedRectangle(
                                    cornerRadius: size * 0.26, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.18),
                                                  lineWidth: 1))
                    } else {
                        // 真实台标透明底直接贴背景（去白框，照 ViceFrequency）；
                        // 深底时背后一团辉光衬托深色墨，浅底不加辉光免发灰。
                        if !theme.isLightBackground {
                            Circle()
                                .fill(RadialGradient(
                                    colors: [theme.secondary.opacity(0.55), .clear],
                                    center: .center, startRadius: 0,
                                    endRadius: size * 0.55))
                        }
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .padding(size * 0.04)
                            .shadow(color: .black.opacity(
                                        theme.isLightBackground ? 0.18 : 0.35),
                                    radius: 6, y: 2)
                    }
                } else {
                // 徽章圆角按 size 比例（19）：34pt→8.8、84pt→21.8、
                // 180/230pt→46.8/59.8，与 0.1.11 一致（不封顶，大徽章保持
                // App 图标般的圆润比例；三档 ViceRadius 管固定尺寸控件/卡片）。
                RoundedRectangle(cornerRadius: size * 0.26,
                                 style: .continuous)
                    .fill(theme.gradient)
                // 斜向高光，模拟霓虹招牌的玻璃感。
                RoundedRectangle(cornerRadius: size * 0.26,
                                 style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color.white.opacity(0.28), .clear],
                        startPoint: .topLeading, endPoint: .center))
                VStack(spacing: size * 0.06) {
                    Text(theme.monogram)
                        .font(.system(size: size * 0.34, weight: .heavy, design: .rounded))
                        .foregroundColor(theme.foreground)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    HStack(alignment: .bottom, spacing: size * 0.045) {
                        ForEach(0..<5, id: \.self) { index in
                            Capsule()
                                .fill(theme.foreground.opacity(0.9))
                                .frame(
                                    width: size * 0.055,
                                    height: size * (0.10 + 0.05 * barLevel(index: index, phase: phase))
                                )
                        }
                    }
                    .frame(height: size * 0.20, alignment: .bottom)
                }
                .padding(size * 0.10)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: theme.primary.opacity(isActive ? 0.35 + 0.30 * phase : 0.22),
                    radius: isActive ? 14 + 8 * phase : 10, y: 4)
        }
        .accessibilityHidden(true)
    }

    private func barLevel(index: Int, phase: Double) -> Double {
        // 静态错落高度 + 呼吸相位微调，避免夸张跳动。
        let base = [0.4, 0.9, 0.6, 1.0, 0.5][index]
        return base * (0.75 + 0.25 * phase)
    }
}

/// 分段电平表：麦克风音量/匹配分数共用，颜色随电平由青转粉。
struct SegmentedLevelMeter: View {
    /// 0...1
    let level: Double
    var segments: Int = 24
    var height: CGFloat = 10

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<segments, id: \.self) { index in
                let threshold = Double(index + 1) / Double(segments)
                Capsule()
                    .fill(level >= threshold ? color(for: threshold) : Color.secondary.opacity(0.22))
                    .frame(height: height)
            }
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(Int(min(max(level, 0), 1) * 100))%")
    }

    private func color(for threshold: Double) -> Color {
        switch threshold {
        case ..<0.55: return VicePalette.bayCyan
        case ..<0.82: return VicePalette.gold
        default: return VicePalette.neonPink
        }
    }
}

/// 状态胶囊：圆点（识别中呼吸）+ 文案，颜色随状态语义变化。
struct StatusPill: View {
    let text: String
    let isActive: Bool
    let isLocked: Bool
    /// 文案色：主场景传主题前景色（浅底深字），诊断页默认系统主色。
    var foreground: Color = .primary

    private var dotColor: Color {
        if isLocked { return VicePalette.palmGreen }
        if isActive { return VicePalette.gold }
        return .secondary
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !isActive)) { context in
            let pulse = isActive
                ? 0.55 + 0.45 * sin(context.date.timeIntervalSinceReferenceDate * 3.0)
                : 1.0
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 10, height: 10)
                    .opacity(pulse)
                    .shadow(color: dotColor.opacity(0.8), radius: isActive ? 5 : 0)
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(foreground)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(dotColor.opacity(0.14)))
            .overlay(Capsule().strokeBorder(dotColor.opacity(0.35), lineWidth: 1))
        }
    }
}


/// 识别状态小圆点（0.1.11：右上角弱化显示，正常不带文字）。
/// 锁定=绿、识别中=金（呼吸）、未识别=灰；异常文案由调用方另行显示。
struct RecognitionDot: View {
    let isActive: Bool
    let isLocked: Bool
    /// 无障碍文案（完整状态文字，视觉上不显示）。
    var accessibilityText: String = ""

    private var dotColor: Color {
        if isLocked { return VicePalette.palmGreen }
        if isActive { return VicePalette.gold }
        return .secondary
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !isActive)) { context in
            let pulse = isActive
                ? 0.55 + 0.45 * sin(context.date.timeIntervalSinceReferenceDate * 3.0)
                : 1.0
            Circle()
                .fill(dotColor)
                .frame(width: 9, height: 9)
                .opacity(pulse)
                .shadow(color: dotColor.opacity(0.8), radius: isActive ? 4 : 0)
        }
        .accessibilityLabel(accessibilityText)
    }
}
