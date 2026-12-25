import Foundation

/// 0.2.5：主界面底部菜单的纯逻辑规格（布局分型 + 每行控件 + 宽度估算）。
/// ContentView 用它选择菜单分型与链接宽度；关键路径自动化测试用它保证
/// 各机型横竖屏菜单都含音源切换与 Xbox 入口，且估算宽度不超过可用宽度（不被裁切）。
struct MainMenuSpec: Equatable {
    enum Variant: String, Equatable {
        case phonePortrait
        case phoneLandscape
        case padCompact
        case padWide
    }

    enum Item: String, Equatable {
        case audioSource     // 麦克风 / Xbox 串流分段切换
        case audioHint       // 当前音源说明文字
        case start           // 开始 / 停止识别
        case links           // 资源包 / 诊断 / Xbox / 设置
        case levelMeter      // 电平
        case fontSlider      // 字号滑杆
        case appearance      // 深浅色
        case themes          // 主题色
        case matchMeta       // 暂无匹配 / 字幕库状态
    }

    let variant: Variant
    /// 每一行包含的控件（自上而下）。
    let rows: [[Item]]
    /// 设置区链接文案（iPhone 与窄窗用短标签，iPad 宽屏 Xbox 用全称）。
    let linkLabels: [String]

    static let linkItemWidth: CGFloat = 62
    static let linkHeight: CGFloat = 52
    static let linkSpacing: CGFloat = 10
    static let wideLinkSpacing: CGFloat = 18
    static let phoneLinkLabels = ["资源包", "诊断", "Xbox", "设置"]
    static let wideLinkLabels = ["资源包", "诊断", "Xbox 串流", "设置"]

    /// 与 ContentView.secondaryMenu 的分型判定保持一致（0.2.5 抽出为纯逻辑便于测试）。
    static func variant(width: CGFloat, isPhone: Bool, isLandscape: Bool) -> Variant {
        if isPhone { return isLandscape ? .phoneLandscape : .phonePortrait }
        return width < 760 ? .padCompact : .padWide
    }

    static func spec(width: CGFloat, isPhone: Bool, isLandscape: Bool) -> MainMenuSpec {
        let v = variant(width: width, isPhone: isPhone, isLandscape: isLandscape)
        switch v {
        case .phonePortrait:
            return MainMenuSpec(
                variant: v,
                rows: [[.audioSource], [.start], [.links], [.levelMeter], [.fontSlider],
                       [.appearance, .themes], [.matchMeta]],
                linkLabels: phoneLinkLabels)
        case .phoneLandscape:
            return MainMenuSpec(
                variant: v,
                rows: [[.audioSource, .start, .links],
                       [.levelMeter, .fontSlider, .appearance, .themes],
                       [.audioHint, .matchMeta]],
                linkLabels: phoneLinkLabels)
        case .padCompact:
            return MainMenuSpec(
                variant: v,
                rows: [[.audioSource], [.start, .links], [.levelMeter], [.fontSlider],
                       [.appearance, .themes], [.matchMeta]],
                linkLabels: phoneLinkLabels)
        case .padWide:
            return MainMenuSpec(
                variant: v,
                rows: [[.audioSource], [.start, .levelMeter, .links],
                       [.fontSlider, .appearance, .themes, .matchMeta]],
                linkLabels: wideLinkLabels)
        }
    }

    /// 文案行是否带「Xbox」入口（资源包 / 诊断 / Xbox / 设置 或 Xbox 串流）。
    var hasXboxLink: Bool {
        linkLabels.contains { $0.contains("Xbox") }
    }

    /// 菜单卡片自身的内边距（与 secondaryMenu 的 .padding 一致）。
    var cardPadding: CGFloat {
        switch variant {
        case .phonePortrait, .phoneLandscape: return 12
        case .padCompact: return 14
        case .padWide: return 18
        }
    }

    /// 菜单离屏幕左右边的留白（与 body 里 menuHorizontalPad 一致；手机版另加安全区）。
    static func horizontalMargin(variant: Variant) -> CGFloat {
        switch variant {
        case .phonePortrait, .phoneLandscape: return 16
        case .padCompact: return 12
        case .padWide: return 20
        }
    }

    static func rowSpacing(_ variant: Variant) -> CGFloat {
        switch variant {
        case .phonePortrait: return 10
        case .phoneLandscape: return 6
        case .padCompact: return 12
        case .padWide: return 14
        }
    }

    static func itemSpacing(_ variant: Variant, item: Item) -> CGFloat {
        if item == .links {
            return variant == .padWide ? wideLinkSpacing : linkSpacing
        }
        switch variant {
        case .phonePortrait, .phoneLandscape: return 10
        default: return 12
        }
    }

    static func minWidth(of item: Item, variant: Variant) -> CGFloat {
        switch item {
        case .audioSource: return 150      // 麦克风 / Xbox 串流 分段控件
        case .audioHint: return 90
        case .start: return 118            // 开始识别 / 连接 Xbox 并开始识别（已缩字）
        case .links:
            let spacing = variant == .padWide ? wideLinkSpacing : linkSpacing
            return CGFloat(phoneLinkLabels.count) * linkItemWidth
                + CGFloat(phoneLinkLabels.count - 1) * spacing
        case .levelMeter: return 130
        case .fontSlider: return 170       // 两侧图标 + 滑杆 + 数值
        case .appearance: return 156       // 跟随系统 / 浅色 / 深色 不截断
        case .themes: return variant == .padWide ? 142 : 110
        case .matchMeta: return 170        // 暂无匹配 + 字幕库已加载
        }
    }

    /// 每一行估算最小宽度（控件最小宽 + 行内间距）。
    var rowMinWidths: [CGFloat] {
        rows.map { row in
            var total: CGFloat = 0
            for (i, item) in row.enumerated() {
                total += Self.minWidth(of: item, variant: variant)
                if i < row.count - 1, item != .audioHint {
                    total += Self.itemSpacing(variant, item: item)
                }
            }
            return total
        }
    }

    /// 卡片必需宽度（最宽行 + 左右卡片内边距）。
    var requiredCardWidth: CGFloat {
        (rowMinWidths.max() ?? 0) + cardPadding * 2
    }

    /// 给定屏幕宽度与左右安全区，菜单是否放得下（不被裁切 / 贴边）。
    func fits(screenWidth: CGFloat, safeInsets: CGFloat = 0) -> Bool {
        // 手机与窄窗的菜单左右留白：phone 16+安全区；iPad compact 12（安全区已在窗口内）；宽屏 20。
        let margin = Self.horizontalMargin(variant: variant)
        let extraInset: CGFloat
        switch variant {
        case .phonePortrait, .phoneLandscape: extraInset = safeInsets
        default: extraInset = 0
        }
        let available = screenWidth - (margin + extraInset) * 2
        return requiredCardWidth <= available
    }
}
