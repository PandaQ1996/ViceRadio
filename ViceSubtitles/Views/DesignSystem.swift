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
    let primary: Color
    let secondary: Color
    let monogram: String
    /// 游戏内真实台标 asset 名（Assets.xcassets station-*），无匹配为 nil 走字母徽章。
    var logoAsset: String? = nil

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
        ("worldwide", "worldwide-fm"),
    ]


    /// 每电台专属主题色（V4）：取 logo 主色做深色渐变，
    /// 参考 ViceFrequency（Vice City FM 深蓝、La Ola 酒红、
    /// On-U 红黄绿、Back Country 深紫、Stockyard 深青、LJR 金棕）。
    private static let stationPalettes: [String: (Color, Color)] = [
        "afrobank-fm": (Color(red: 0.20, green: 0.10, blue: 0.04), Color(red: 0.36, green: 0.22, blue: 0.05)),
        "back-country-radio": (Color(red: 0.10, green: 0.07, blue: 0.24), Color(red: 0.20, green: 0.12, blue: 0.36)),
        "circoloco-records-radio": (Color(red: 0.28, green: 0.03, blue: 0.05), Color(red: 0.45, green: 0.06, blue: 0.08)),
        "cocoteo-fm": (Color(red: 0.24, green: 0.10, blue: 0.03), Color(red: 0.40, green: 0.18, blue: 0.06)),
        "dirty-south-classics": (Color(red: 0.16, green: 0.14, blue: 0.08), Color(red: 0.30, green: 0.24, blue: 0.12)),
        "emotion-98-3": (Color(red: 0.30, green: 0.04, blue: 0.12), Color(red: 0.48, green: 0.08, blue: 0.20)),
        "flash-fm": (Color(red: 0.34, green: 0.08, blue: 0.24), Color(red: 0.52, green: 0.14, blue: 0.36)),
        "gloriana-blues-radio": (Color(red: 0.04, green: 0.16, blue: 0.28), Color(red: 0.08, green: 0.28, blue: 0.42)),
        "honey-fm": (Color(red: 0.30, green: 0.16, blue: 0.03), Color(red: 0.48, green: 0.28, blue: 0.06)),
        "kaleidoscope-fm": (Color(red: 0.18, green: 0.14, blue: 0.04), Color(red: 0.34, green: 0.26, blue: 0.08)),
        "leonida-jazz-radio": (Color(red: 0.16, green: 0.10, blue: 0.04), Color(red: 0.34, green: 0.22, blue: 0.07)),
        "liquid-city": (Color(red: 0.30, green: 0.16, blue: 0.03), Color(red: 0.48, green: 0.28, blue: 0.06)),
        "radio-la-ola": (Color(red: 0.32, green: 0.05, blue: 0.16), Color(red: 0.50, green: 0.10, blue: 0.26)),
        "radio-on-u": (Color(red: 0.30, green: 0.12, blue: 0.03), Color(red: 0.10, green: 0.30, blue: 0.14)),
        "stockyard-fm": (Color(red: 0.04, green: 0.18, blue: 0.24), Color(red: 0.07, green: 0.30, blue: 0.38)),
        "symphony-fm": (Color(red: 0.24, green: 0.04, blue: 0.10), Color(red: 0.40, green: 0.08, blue: 0.16)),
        "the-chamber-106-6": (Color(red: 0.26, green: 0.03, blue: 0.06), Color(red: 0.44, green: 0.06, blue: 0.10)),
        "the-vault-radio": (Color(red: 0.30, green: 0.04, blue: 0.26), Color(red: 0.48, green: 0.08, blue: 0.42)),
        "the-wipe": (Color(red: 0.03, green: 0.18, blue: 0.26), Color(red: 0.06, green: 0.30, blue: 0.40)),
        "v-rock": (Color(red: 0.28, green: 0.06, blue: 0.05), Color(red: 0.46, green: 0.12, blue: 0.08)),
        "vcrr": (Color(red: 0.28, green: 0.20, blue: 0.03), Color(red: 0.46, green: 0.34, blue: 0.06)),
        "vice-city-fm": (Color(red: 0.06, green: 0.10, blue: 0.34), Color(red: 0.30, green: 0.08, blue: 0.36)),
        // 警察对讲：VCPD 警徽蓝（白/蓝涂装），深蓝渐变衬透明警徽，
        // 与电台图标同为透明底 + 主题色辉光呈现。
        "vice-city-police": (Color(red: 0.03, green: 0.10, blue: 0.28), Color(red: 0.08, green: 0.22, blue: 0.45)),
        "wktt": (Color(red: 0.32, green: 0.10, blue: 0.03), Color(red: 0.50, green: 0.18, blue: 0.06)),
        "worldwide-fm": (Color(red: 0.16, green: 0.05, blue: 0.30), Color(red: 0.28, green: 0.10, blue: 0.46)),
    ]

    private static let palettes: [(Color, Color)] = [
        (VicePalette.neonPink, VicePalette.sunsetOrange),
        (VicePalette.bayCyan, VicePalette.nightPurple),
        (VicePalette.nightPurple, VicePalette.neonPink),
        (VicePalette.sunsetOrange, VicePalette.gold),
        (VicePalette.palmGreen, VicePalette.bayCyan),
        (VicePalette.gold, VicePalette.neonPink)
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
            ?? (name.isEmpty
                ? (VicePalette.nightPurple, VicePalette.neonPink)
                : palettes[Int(hash % UInt64(palettes.count))])
        return StationTheme(
            primary: palette.0,
            secondary: palette.1,
            monogram: monogram(for: name, library: library),
            logoAsset: logoAsset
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
    var cornerRadius: CGFloat = 24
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
    func viceCard(cornerRadius: CGFloat = 24, highlighted: Bool = false,
                  highlightColors: [Color] = [VicePalette.neonPink, VicePalette.bayCyan]) -> some View {
        modifier(ViceCard(cornerRadius: cornerRadius, highlighted: highlighted,
                          highlightColors: highlightColors))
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
                   let path = Bundle.main.path(forResource: logo, ofType: "png"),
                   let uiImage = UIImage(contentsOfFile: path) {
                    // 真实台标透明底直接贴背景（V4 去白框，照 ViceFrequency）；
                    // 背后一团主题色辉光衬托深色 logo。
                    Circle()
                        .fill(RadialGradient(
                            colors: [theme.secondary.opacity(0.55), .clear],
                            center: .center, startRadius: 0,
                            endRadius: size * 0.55))
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.04)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                } else {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(theme.gradient)
                // 斜向高光，模拟霓虹招牌的玻璃感。
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color.white.opacity(0.28), .clear],
                        startPoint: .topLeading, endPoint: .center))
                VStack(spacing: size * 0.06) {
                    Text(theme.monogram)
                        .font(.system(size: size * 0.34, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    HStack(alignment: .bottom, spacing: size * 0.045) {
                        ForEach(0..<5, id: \.self) { index in
                            Capsule()
                                .fill(Color.white.opacity(0.9))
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
                    .lineLimit(2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(dotColor.opacity(0.14)))
            .overlay(Capsule().strokeBorder(dotColor.opacity(0.35), lineWidth: 1))
        }
    }
}
