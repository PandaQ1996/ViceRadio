import SwiftUI
import UIKit

/// 沉浸式字幕主界面（参考 ViceFrequency）：全屏电台主题色渐变，
/// 左大台标 + 电台/歌曲小字，右字幕（中文大字加粗、英文次级，前后行渐隐）。
/// 点按屏幕切换二级菜单：识别中默认隐藏，未识别时显示。
struct ContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var viewModel: SubtitleViewModel
    @EnvironmentObject private var resourcePackManager: ResourcePackManager

    @State private var menuToggled = false
    /// 0.2.6：主内容默认整屏居中（电台图标/警徽与台词整组居中）；关闭则回到旧左列布局。
    @State private var centeredLayout = true
    /// 0.2.6：右侧信息抽屉（取代常驻右浮窗；默认收起，点顶栏信息图标滑出，4s 自动收起，不参与布局）。
    @State private var infoDrawerOpen = false
    @State private var infoDrawerWorkItem: DispatchWorkItem?
    @State private var focusMode = false
    /// 专注模式 chrome 可见性（11）：进入/点屏后显示，3s 后淡出。
    @State private var focusChromeVisible = true
    @State private var focusChromeWorkItem: DispatchWorkItem?
    @State private var showOnboarding = false
    /// 0.1.24 自动沉浸：默认模式识别中约 4s 无触摸自动隐藏右上状态/按钮与底部暂停，
    /// 左上品牌保留；点屏呼回并重新计时。
    @State private var autoChromeVisible = true
    @State private var autoChromeWorkItem: DispatchWorkItem?
    /// 0.1.24 首次安装/基础包未就绪：直接进入资源包下载页。
    @State private var showFirstLaunchPack = false
    /// 0.2.0(5)：Xbox 串流状态（主界面分段控件与开始按钮），以及一键连接面板 / 首次说明。
    @ObservedObject private var xbox = XboxStreamController.shared
    @State private var showXboxQuickConnect = false
    @State private var showXboxIntro = false
    /// 0.2.4：启动检查仓库最新版（有新版弹窗提示，点按跳 Gitee 直链下载覆盖安装；不强制、不热更新）。
    @StateObject private var updateChecker = AppUpdateChecker()
    @Environment(\.openURL) private var openURL

    /// 窗口尺寸分档（分屏/侧拉/旋转自适应，借鉴 ViceFrequency 0.3.4）：
    /// compact=侧拉小窗或三分屏，medium=半屏，regular=全屏/大半屏。
    private enum WindowClass { case compact, medium, regular }

    private func windowClass(for size: CGSize) -> WindowClass {
        // 0.2.3：iPhone（各分辨率）统一按紧凑档处理字号与间距；iPad 分屏/侧拉沿用原分档。
        if isPhone { return .compact }
        if size.width < 560 { return .compact }
        if size.width < 820 { return .medium }
        return .regular
    }

    /// 0.2.3：当前窗口四边安全区（iPhone 刘海/灵动岛、横屏两侧、底部 Home 指示条）。
    /// 根视图 `.ignoresSafeArea(.all)` 后 GeometryReader 内的 safeAreaInsets 恒为 0，
    /// 统一从 key window 读取；取不到时为 .zero（iPad 全屏顶部 24pt，分屏/预览为 0）。
    private var windowInsets: UIEdgeInsets { ViceDeviceLayout.windowInsets }
    private var isPhone: Bool { ViceDeviceLayout.isPhone }
    private var systemTopInset: CGFloat { max(0, windowInsets.top) }

    private func isPhoneLandscape(_ size: CGSize) -> Bool {
        isPhone && size.width > size.height
    }

    /// iPhone 内容区顶部：顶栏（安全区 + 44pt）下方留 8pt。
    private func phoneContentTopPad(_ insets: UIEdgeInsets) -> CGFloat {
        insets.top + 56
    }

    /// iPhone 底部菜单高度（0.2.3）：竖屏纵向卡片约 368pt；
    /// 0.2.5 横屏改为三行紧凑条（音源切换/开始/入口、电平/字号/深浅/主题、音源说明/匹配状态）约 138pt。
    private func phoneMenuHeight(_ size: CGSize) -> CGFloat {
        if size.width > size.height {
            // 0.2.6：横屏三行菜单加 12pt 余量，避免圆角下沿/第三行被视口裁切。
            return min(size.height * 0.44, 150)
        }
        return min(size.height * 0.56, 368)
    }

    /// iPhone 底部菜单离屏幕底边（含 Home 指示条安全区）。
    private func phoneMenuBottomPad(_ size: CGSize, insets: UIEdgeInsets) -> CGFloat {
        // 0.2.6：横屏底部至少让开 Home 指示条 + 10pt，底栏不再贴屏幕下沿被切。
        (size.width > size.height ? 10 : 12) + max(insets.bottom, size.width > size.height ? 20 : 0)
    }

    /// iPhone 底部菜单整体占用（菜单 + 底部留白 + 10pt 呼吸），内容区底边据此让位。
    private func phoneMenuOccupied(_ size: CGSize, insets: UIEdgeInsets) -> CGFloat {
        phoneMenuHeight(size) + phoneMenuBottomPad(size, insets: insets) + 10
    }

    /// iPhone 识别中右下浮动按钮占用（按钮 + 安全区 + 呼吸），内容区底边据此让位。
    private func phoneControlOccupied(_ size: CGSize, insets: UIEdgeInsets) -> CGFloat {
        (size.width > size.height ? 56 : 64) + insets.bottom
    }

    /// 字号随窗口缩放（不改用户设置，放大后自动恢复阅读偏好）。
    private func effectiveFontSize(for size: CGSize) -> Double {
        var scale: Double
        if isPhone {
            // 0.2.3：iPhone 按宽度分两档（SE/标准 375–402 → 0.72；Plus/Max/Air 414–440 → 0.76），
            // 矮屏（SE 667 / 横屏）再收一档，保证当前句与相邻句在屏内。
            scale = size.width >= 414 ? 0.76 : 0.72
            if size.height < 700 { scale *= 0.94 }
            if size.height < 500 { scale *= 0.88 }
        } else {
            switch windowClass(for: size) {
            case .compact: scale = 0.72
            case .medium: scale = 0.86
            case .regular: scale = 1.0
            }
            if size.height < 500 { scale *= 0.9 }
        }
        // 0.2.4：字号上限提到 80 后，有效字号再按屏高封顶，
        // 保证大字号在小屏/横屏也不会把歌词视口撑出画面。
        let raw = settings.fontSize * scale
        let cap: Double
        if isPhone {
            cap = size.width > size.height ? size.height * 0.098 : size.height * 0.060
        } else {
            cap = size.width > size.height ? size.height * 0.072 : size.height * 0.050
        }
        return max(16, min(raw, max(24, cap)))
    }

    private var stationTheme: StationTheme {
        // 主题色/logo 按英文原名匹配（中文译名匹配不到 logo 关键词）。
        StationTheme.make(
            stationName: viewModel.stationNameEN ?? viewModel.stationName,
            library: viewModel.libraryKind,
            policeLogoAsset: viewModel.policeAgency.logoAsset)
    }

    /// 0.2.3（真机反馈第 3 条）：Mock 演示电台（台名带「演示」）不用 LT / VW 字母徽章，
    /// 与待机页统一改用 GTA6 官方主视觉（idle-gta6-logo）。
    private var isDemoStation: Bool {
        (viewModel.stationName ?? "").contains("演示")
            || (viewModel.stationNameZH ?? "").contains("演示")
            || (viewModel.stationNameEN ?? "").contains("演示")
    }

    private var isLocked: Bool {
        viewModel.lastDiagnostic?.isLocked ?? (viewModel.currentMatch != nil)
    }

    /// 电台/节目显示名：台内节目拼所属电台（卸妆 · 婀娜多“资”），
    /// 点播节目与普通电台原样。主题/logo 仍按节目英文名匹配父台标。
    /// 警用（0.1.14）：主副两行改显示当前警徽对应机构名（中/英），
    /// 与台标一致；「警用对讲」改由标签行 chip 标识（不再与主标题重复）。
    private var displayStationZH: String? {
        if viewModel.libraryKind == .police {
            return viewModel.policeAgency.nameZH
        }
        return StationNames.displaySplit(
            english: viewModel.stationNameEN,
            chinese: viewModel.stationNameZH).zh
    }

    private var displayStationEN: String? {
        if viewModel.libraryKind == .police {
            return viewModel.policeAgency.nameEN
        }
        return StationNames.displaySplit(
            english: viewModel.stationNameEN,
            chinese: viewModel.stationNameZH).en
    }

    /// 当前背景是否浅底（方案 2 图标底色含白/黄/橙）：决定正文深浅字。
    private var isLightBackground: Bool {
        if focusMode { return false }
        if showStandbyArtwork { return false }
        switch settings.backgroundMode {
        case .station: return stationTheme.isLightBackground
        case .preset: return false
        case .custom:
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(settings.customBackgroundColor)
                .getRed(&r, green: &g, blue: &b, alpha: &a)
            return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.55
        }
    }

    /// 主场景前景色：浅底深字、深底白字（逐台对比度见 DesignSystem）。
    private var foreground: Color {
        isLightBackground
            ? Color(red: 0.08, green: 0.08, blue: 0.10)
            : .white
    }

    private var foregroundDim: Color { foreground.opacity(0.78) }
    private var chipFill: Color { foreground.opacity(isLightBackground ? 0.10 : 0.16) }
    private var chipStroke: Color { foreground.opacity(0.24) }
    /// 主界面强调色接用户主题色（7）：深底用原色；
    /// 浅底把主题色压暗（相对亮度 ≤0.10）保对比，
    /// 青/橙原色在浅底上太淡、作图标/选中态看不清。
    private var accentOnBackground: Color {
        isLightBackground
            ? ViceColorContrast.darkened(settings.accentTheme.color,
                                       maxLuminance: 0.10)
            : settings.accentTheme.color
    }

    /// 选中态底座（7）：主题色半透明填充，浅底用压暗色。
    private var accentSelectedFill: Color {
        accentOnBackground.opacity(isLightBackground ? 0.16 : 0.24)
    }

    /// 开始按钮渐变（7）：主题色 → 主题色混夜幕紫，
    /// 两端都压暗到白字对比 ≥5.5:1（末端亮度 ≤0.14），
    /// 浅底再压深一档（≤0.09），按钮边缘与浅底拉开。
    private var startButtonGradient: LinearGradient {
        let accent = settings.accentTheme.color
        let end = ViceColorContrast.blended(
            accent, with: VicePalette.nightPurple, fraction: 0.35)
        return LinearGradient(
            colors: [
                ViceColorContrast.darkened(accent,
                                           maxLuminance: isLightBackground ? 0.055 : 0.085),
                ViceColorContrast.darkened(end,
                                           maxLuminance: isLightBackground ? 0.09 : 0.14)
            ],
            startPoint: .leading, endPoint: .trailing)
    }

    /// 异常/提示文案：正常状态（未开始/识别中/已停止）只显示右上角
    /// 小圆点 + 11pt 小字（8）；筛选/准备/权限/引擎错误才显示文字胶囊。
    private var statusNotice: String? {
        let text = viewModel.statusText
        let normal = ["未开始", "已停止", "识别中"]
        if normal.contains(text) || text.hasPrefix("演示识别中") {
            return nil
        }
        return text
    }

    /// 正在准备识别引擎（9）：ViewModel.isPreparing 为 private，
    /// 本文件按状态文案前缀推导，胶囊内显示 ProgressView。
    private var isPreparingNotice: Bool {
        viewModel.statusText.hasPrefix("正在准备")
    }

    /// 状态圆点旁 11pt 小字（8）：待机/识别中/已锁定。
    private var statusDotLabel: String {
        if !viewModel.isRecognizing { return "待机" }
        return isLocked ? "已锁定" : "识别中"
    }

    /// 顶栏/浮动按钮 chrome 是否可见（11/21）：非专注常显；
    /// 专注模式进入后显示 3s 再淡出，点屏只切换 chrome 显隐，
    /// 退出专注只走顶栏眼睛按钮。
    private var chromeVisible: Bool {
        if focusMode { return focusChromeVisible }
        // 0.1.24 自动沉浸：非专注模式识别中由自动隐藏计时控制；待机/关闭开关时常显。
        if viewModel.isRecognizing, settings.autoImmersive { return autoChromeVisible }
        return true
    }

    /// 待机（未识别）时走 0.1.25 待机页：仅电台背景模式且非专注。
    /// 左侧 R★ 霓虹标志 + 右侧 GTA6 官方标志主视觉（不再用旧同人贴纸图）。
    private var showIdleArtwork: Bool {
        !viewModel.isRecognizing && !focusMode && settings.backgroundMode == .station
            && (UIImage(named: "idle-rockstar-logo") != nil
                || UIImage(named: "idle-gta6-logo") != nil)
    }

    /// 0.2.1（0.2.0(8) 验收第 5 条）：识别中但还没认出电台 / 歌曲 / 字幕的等待态，
    /// 沿用待机页同一套 R★ + GTA6 主视觉与落日霓虹背景，麦克风等待界面不再跳回旧风格。
    private var isWaitingForFirstResult: Bool {
        guard viewModel.isRecognizing, !focusMode,
              settings.backgroundMode == .station else { return false }
        guard UIImage(named: "idle-rockstar-logo") != nil
                || UIImage(named: "idle-gta6-logo") != nil else { return false }
        return displayStationZH == nil && displayStationEN == nil
            && viewModel.currentLine == nil && preludeSongTitle == nil
            && viewModel.npcMainLine == nil
    }

    /// 待机页与识别等待态共用（决定落日背景、布局与浅底判定）。
    private var showStandbyArtwork: Bool {
        showIdleArtwork || isWaitingForFirstResult
    }

    private func scheduleAutoChromeFade() {
        autoChromeWorkItem?.cancel()
        guard !focusMode, viewModel.isRecognizing, settings.autoImmersive else { return }
        let item = DispatchWorkItem { [self] in
            guard !focusMode else { return }
            withAnimation(.easeInOut(duration: 0.5)) { autoChromeVisible = false }
        }
        autoChromeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: item)
    }

    private func scheduleFocusChromeFade() {
        focusChromeWorkItem?.cancel()
        let item = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.4)) {
                if focusMode { focusChromeVisible = false }
            }
        }
        focusChromeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    private func setFocusMode(_ enabled: Bool) {
        withAnimation(.easeInOut(duration: 0.3)) {
            focusMode = enabled
            focusChromeVisible = true
        }
        if enabled {
            autoChromeWorkItem?.cancel()
            autoChromeWorkItem = nil
            autoChromeVisible = true
            scheduleFocusChromeFade()
        } else {
            focusChromeWorkItem?.cancel()
            focusChromeWorkItem = nil
            if viewModel.isRecognizing, settings.autoImmersive {
                autoChromeVisible = true
                scheduleAutoChromeFade()
            }
        }
    }

    /// 未识别时菜单常显；识别中由点按切换。
    private var menuVisible: Bool {
        !focusMode && (!viewModel.isRecognizing || menuToggled)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let size = geometry.size
                let isLandscape = size.width > size.height
                let insets = windowInsets
                let phone = isPhone
                // 窄窗（侧拉/三分屏）即使横向也走上下堆叠，避免左右栏挤裁切；iPhone 横屏一律上下堆叠。
                let useSplitLayout = isLandscape && !phone && size.width >= 760
                let compactClass = windowClass(for: size) == .compact
                // 底部菜单（0.2.3）：iPhone 走手机专用高度/边距，iPad 保持原值。
                let menuHeight: CGFloat = phone
                    ? phoneMenuHeight(size)
                    : min(size.height * 0.58, size.width < 760 ? 424 : 262)
                let menuHorizontalPad: CGFloat = phone ? 16 : (compactClass ? 12 : 20)
                let menuBottomPad: CGFloat = phone
                    ? phoneMenuBottomPad(size, insets: insets)
                    : (compactClass ? 12 : 20)
                // 内容区四边留白：iPhone 叠加安全区并给顶栏/底部菜单/浮动按钮让位；iPad 沿用原值。
                let contentTopPad: CGFloat = phone
                    ? phoneContentTopPad(insets)
                    : (compactClass ? 64 : 72)
                // 0.2.6：底部叠加条固定预留区（按当前 0/1/2 条占位），主画面底部让位不被覆盖。
                let overlayReserved = CGFloat(OverlayBarSpec.reservedHeight(
                    count: viewModel.displayOverlays.count, isPhone: phone))
                let contentBottomPad: CGFloat = (phone
                    ? (menuVisible ? phoneMenuOccupied(size, insets: insets)
                                   : phoneControlOccupied(size, insets: insets))
                    : ((menuVisible || isWaitingForFirstResult)
                        ? (compactClass ? 24 : 36)
                        : (compactClass ? 56 : 76))) + overlayReserved
                let contentLeadingPad: CGFloat = phone ? insets.left + 16 : (compactClass ? 18 : 36)
                let contentTrailingPad: CGFloat = phone ? insets.right + 16 : (compactClass ? 18 : 36)
                ZStack {
                    immersiveBackground
                    Group {
                        if showStandbyArtwork {
                            idleStandbyLayout(size: size)
                        } else if viewModel.displayMainTrack == .npc,
                                  let npcLine = viewModel.npcMainLine {
                            // 0.2.6：路人对话作为主画面时走全屏排版（说话人标签 + 冒号 + 分色名字）。
                            npcMainLayout(line: npcLine, size: size)
                        } else if useSplitLayout {
                            landscapeLayout(size: size)
                        } else {
                            portraitLayout(size: size)
                        }
                    }
                    .animation(.easeInOut(duration: 0.45), value: showStandbyArtwork)
                    .padding(.leading, contentLeadingPad)
                    .padding(.trailing, contentTrailingPad)
                    .padding(.top, contentTopPad)
                    // 0.1.23 整体上移：底边多留 40pt，整块视觉重心上移约 20pt。
                    // 0.2.1：识别等待态沿用待机页占位，切换瞬间主视觉不跳动。
                    // 0.2.3：iPhone 底部按菜单/浮动按钮实际占用叠加安全区让位。
                    .padding(.bottom, contentBottomPad)
                    .frame(width: size.width, height: size.height)
                    .animation(.easeInOut(duration: 0.3), value: windowClass(for: size) == .compact)
                    .animation(.easeInOut(duration: 0.3), value: useSplitLayout)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if focusMode {
                            // 点屏只切换 chrome 显隐（21），不退出专注；
                            // 退出只走顶栏眼睛按钮。复显时重新计时 3s 淡出（11），
                            // 手动隐藏时取消待执行的淡出。
                            let showing = !focusChromeVisible
                            withAnimation(.easeInOut(duration: 0.25)) {
                                focusChromeVisible = showing
                            }
                            if showing {
                                scheduleFocusChromeFade()
                            } else {
                                focusChromeWorkItem?.cancel()
                                focusChromeWorkItem = nil
                            }
                        } else if viewModel.isRecognizing, settings.autoImmersive {
                            // 0.1.24 自动沉浸：chrome 隐藏时点屏先呼回并重新计时；
                            // 已显示时点屏保持原有的菜单开合。
                            if !autoChromeVisible {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    autoChromeVisible = true
                                }
                                scheduleAutoChromeFade()
                            } else {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    menuToggled.toggle()
                                }
                            }
                        } else {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                menuToggled.toggle()
                            }
                        }
                    }

                    if menuVisible {
                        VStack {
                            Spacer()
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    secondaryMenu(size: size)
                                }
                                .frame(minHeight: menuHeight, alignment: .bottom)
                            }
                            .frame(height: menuHeight)
                            // 0.2.6：裁成与卡片一致的圆角，去掉圆角后方的直角底层；
                            // 内容超出时视口自身也按圆角裁切，下沿不再出现直角框。
                            .background(Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous))
                        }
                        .padding(.leading, menuHorizontalPad + (phone ? insets.left : 0))
                        .padding(.trailing, menuHorizontalPad + (phone ? insets.right : 0))
                        .padding(.bottom, menuBottomPad)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    topChrome(size: size)
                    // 0.2.6：底部固定预留区叠加条（来源标识 + 当前句；专注模式保留，更小更透明）。
                    if !viewModel.displayOverlays.isEmpty, !showStandbyArtwork {
                        overlayBarStack(size: size)
                            .transition(.opacity)
                    }
                    // 0.2.6：右侧信息抽屉（默认收起、半透明覆盖、不参与布局、看完自动收起）。
                    if infoDrawerOpen, !focusMode, !showStandbyArtwork {
                        infoDrawer(size: size)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                            .zIndex(5)
                    }
                    // 菜单与开始胶囊互斥（1）：菜单可见时不渲染浮动按钮，
                    // 开始/停止只走菜单内按钮；菜单收起才显示右下胶囊。
                    if !menuVisible {
                        bottomRightControl(size: size)
                            .transition(.opacity)
                    }
                    // 0.2.0(5)：Xbox 串流掉线：暂停并明确给出「重连 / 切回麦克风」，不静默回退。
                    if viewModel.xboxStreamLost {
                        xboxLostBanner(size: size)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                // 0.2.6：叠加条进退场按条目变化做淡入淡出（不再固定顶部浮层）。
                .animation(.easeInOut(duration: 0.25), value: viewModel.displayOverlays)
                .frame(width: size.width, height: size.height)
            }
            .ignoresSafeArea(.all)
            .navigationBarHidden(true)
            .onChange(of: resourcePackManager.basePackState) { state in
                if state == .ready || state == .needsUpdate || state == .notDownloaded {
                    viewModel.reloadSubtitleStore()
                }
            }
            // 0.1.25 字幕增量 v1.3.0 安装完成后重开字幕库（旧 SQLite 句柄仍指旧 inode）。
            .onChange(of: resourcePackManager.subtitleRevision) { _ in
                viewModel.reloadSubtitleStore()
            }
            .onAppear {
                // 0.1.24：首次安装/基础包未就绪时直接进资源包下载页；
                // 基础包就绪后才走原有首次引导。
                let state = resourcePackManager.basePackState
                let baseReady = (state == .ready || state == .needsUpdate)
                if !baseReady, !settings.hasSeenOnboarding {
                    showFirstLaunchPack = true
                } else if !settings.hasSeenOnboarding {
                    showOnboarding = true
                }
                // 0.2.4：启动 1 秒后查仓库最新版（错开首屏引导/资源包首启弹层）。
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    updateChecker.checkIfNeeded()
                }
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView()
            }
            .sheet(isPresented: $showXboxQuickConnect) {
                XboxQuickConnectView()
                    .environmentObject(settings)
                    .environmentObject(viewModel)
            }
            .alert("Xbox 串流（实验性）", isPresented: $showXboxIntro) {
                Button("取消", role: .cancel) { }
                Button("我了解，继续") {
                    UserDefaults.standard.set(true, forKey: "settings.xboxFirstUseAcknowledged")
                    viewModel.armXboxAutoStart()
                    showXboxQuickConnect = true
                }
            } message: {
                Text("通过 xHome 局域网协议连接你的 Xbox 主机，只取游戏音频用于识别：设备不出声、不显示画面，电视照常出声（须在主机关闭「连接耳机时静音扬声器」）。\n\n该协议不是微软官方接口（与 Greenlight 同款客户端身份），存在账号被限制的理论风险；只在识别期间建连，停止即断开并删除主机会话。App 不接触微软密码。\n\n首次使用会依次引导微软设备码登录、选择主机并连接，串流就绪后自动开始识别。")
            }
            .alert(item: $updateChecker.prompt) { info in
                Alert(
                    title: Text("发现新版本 \(info.version)"),
                    message: Text("当前版本 \(AppUpdateChecker.currentVersion)，最新版 \(info.version) 已发布。\n点「前往下载」打开 Gitee 直链下载安装包（IPA），用 TrollStore 或自签工具覆盖安装即可，数据与资源包保留。\n不强制更新，也不会自动下载或热更新。"),
                    primaryButton: .default(Text("前往下载")) {
                        openURL(info.downloadURL)
                    },
                    secondaryButton: .cancel(Text("稍后")))
            }
            .onChange(of: settings.audioInputChoice) { choice in
                // 从 Xbox 串流切回麦克风且未在识别：同时释放主机会话（不待机常连）。
                if choice == .microphone, xbox.isStreaming, !viewModel.isRecognizing {
                    xbox.stopSession(reason: "切换到麦克风")
                }
            }
            .fullScreenCover(isPresented: $showFirstLaunchPack) {
                NavigationStack {
                    ResourcePackView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("跳过") {
                                    showFirstLaunchPack = false
                                    if !settings.hasSeenOnboarding {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                            showOnboarding = true
                                        }
                                    }
                                }
                            }
                        }
                }
            }
            .onChange(of: viewModel.isRecognizing) { recognizing in
                // 开始识别自动收起菜单，停止后菜单常显。
                if recognizing {
                    withAnimation(.easeInOut(duration: 0.25)) { menuToggled = false }
                    if !focusMode, settings.autoImmersive {
                        autoChromeVisible = true
                        scheduleAutoChromeFade()
                    }
                } else {
                    autoChromeWorkItem?.cancel()
                    autoChromeWorkItem = nil
                    autoChromeVisible = true
                }
            }
        }
    }

    // MARK: - 背景

    private var backgroundColors: [Color] {
        if focusMode {
            return [.black, .black]
        }
        switch settings.backgroundMode {
        case .station:
            return stationTheme.backgroundColors
        case .preset:
            return settings.backgroundPreset.gradientColors
        case .custom:
            return [settings.customBackgroundColor,
                    settings.customBackgroundColor.opacity(0.55)]
        }
    }

    /// 0.2.0(8) 待机落日霓虹压暗渐变（深紫 → 品红 → 橙），替换待机页原蓝紫背景。
    private static let idleSunsetColors: [Color] = [
        Color(red: 0.14, green: 0.05, blue: 0.26),
        Color(red: 0.34, green: 0.08, blue: 0.46),
        Color(red: 0.62, green: 0.12, blue: 0.52),
        Color(red: 0.88, green: 0.20, blue: 0.46),
        Color(red: 0.95, green: 0.34, blue: 0.24),
        Color(red: 0.99, green: 0.56, blue: 0.17)
    ]

    private var immersiveBackground: some View {
        let idleSunset = showStandbyArtwork
        return ImmersiveBackgroundView(colors: idleSunset ? Self.idleSunsetColors : backgroundColors,
                                       focusMode: focusMode,
                                       isLight: idleSunset ? false : isLightBackground)
            .equatable()
            .ignoresSafeArea(.all)
            .animation(.easeInOut(duration: 0.6), value: viewModel.stationNameEN)
            .animation(.easeInOut(duration: 0.4), value: focusMode)
            .animation(.easeInOut(duration: 0.4), value: settings.backgroundMode)
            .animation(.easeInOut(duration: 0.45), value: idleSunset)
    }

    // MARK: - 布局

    private func landscapeLayout(size: CGSize) -> some View {
        let spacing: CGFloat = size.width < 900 ? 28 : 48
        let stationWidth = min(320, max(230, size.width * 0.30))
        // 双栏整块限宽（0.1.13）：左列 + 间距 + 字幕列上限 660，整体居中。
        // 11" Pro（1194）/12.9"（1366）右侧原来固定空 130 / 302pt，字幕再长也偏左；
        // iPad mini 6（1133）可用宽 1061，余量仅 33pt，只右移 16.5pt，观感基本不变。
        let blockWidth = stationWidth + spacing + 660
        return Group {
            if centeredLayout {
                // 0.2.6：整屏居中——电台图标/警徽与台词作为一组居中，不再只居中文字、图标消失。
                HStack(alignment: .center, spacing: spacing) {
                    if !focusMode {
                        stationPanel(logoSize: min(230, size.width * 0.20), compact: false)
                            .frame(width: stationWidth)
                            .offset(y: -12)
                            .transition(.opacity)
                    }
                    subtitlePanel(alignment: .center, size: size)
                }
                .frame(maxWidth: blockWidth, alignment: .center)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                HStack(alignment: .center, spacing: spacing) {
                    if !focusMode {
                        stationPanel(logoSize: min(230, size.width * 0.20), compact: false)
                            .frame(width: stationWidth)
                            // 0.1.23 左侧图标视觉重心偏低：整列再上移 12pt。
                            .offset(y: -12)
                            .transition(.opacity)
                    }
                    // 双栏模式（0.1.13）：字幕文本在 660 列内居中，列仍贴左列起点。
                    // 实测 iPad mini 6：短句（10 字）构图重心偏移 −14.1% → −6.3%，
                    // 14 字 −7.5% → −3.0%；左缘随行长移动属居中字幕常态。
                    // 专注模式左列隐藏，整块居中。
                    subtitlePanel(alignment: .center,
                                  columnAlignment: focusMode ? .center : .leading,
                                  size: size)
                }
                .frame(maxWidth: focusMode ? .infinity : blockWidth,
                       alignment: focusMode ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 顶栏与右下控制（ViceFrequency 式半透明胶囊）

    private func topChrome(size: CGSize) -> some View {
        let compact = size.width < 560
        let insets = windowInsets
        let phone = isPhone
        // 0.2.3：iPhone 横屏虽可显示「Vice Radio」文字，但按钮仍按紧凑宽度（34pt）排布。
        let tightButtons = phone || compact
        return VStack {
            HStack(alignment: .center, spacing: compact ? 8 : 12) {
                // 0.2.0(8)：左上品牌去胶囊底，改 ViceFrequency 式声波小图标 + 白色粗体「Vice Radio」
                // （中间留空格；无胶囊底、无 FM 数字、无刻度）。小窗只留波形图标。
                HStack(spacing: 7) {
                    brandWaveformMark(compact: tightButtons)
                    // 0.1.25：居中布局且已识别电台时，改放「宽版台标 + 台名」，
                    // 省略「Vice Radio」文字（品牌由左侧声波图标保留）。
                    // 0.2.6：整屏居中时台标/警徽与台词整组居中，顶栏不再重复放台标。
                    let showsStationInCapsule = false
                    // 0.2.5：iPhone 竖屏同样显示「Vice Radio」标题（原先窄屏只剩声波图标，
                    // 与横屏待机截图不一致）；字重深浅底/专注模式统一 semibold，
                    // 不再出现专注模式里一坨粗黑体，深底只保留柔和投影。
                    if (!compact || phone), !showsStationInCapsule {
                        Text("Vice Radio")
                            .font(.system(size: phone ? 15 : 17, weight: .semibold))
                            .tracking(0.2)
                            .foregroundColor(isLightBackground
                                ? Color(red: 0.16, green: 0.16, blue: 0.20) : .white)
                            .shadow(color: .black.opacity(isLightBackground ? 0.0 : 0.45),
                                    radius: 4, y: 1)
                            .lineLimit(1)
                            .minimumScaleFactor(phone ? 0.8 : 1)
                            .fixedSize(horizontal: !phone, vertical: true)
                    }
                    if centeredLayout, !compact, showsStationInCapsule {
                        capsuleStationMark(height: 30)
                        Text(displayStationZH ?? displayStationEN ?? "")
                            .font(.caption.weight(.semibold))
                            .tracking(0.3)
                            .foregroundColor(isLightBackground
                                ? Color(red: 0.16, green: 0.16, blue: 0.20) : .white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            // 0.2.3（真机反馈第 4 条）：原 108pt 上限把「Leonida Talk (演示)」截成「…」，
                            // iPad 与 iPhone 横屏同样存在；改为按可用宽度自适应，仅超长台名才截断。
                            .frame(maxWidth: min(220, max(120, size.width * 0.42)), alignment: .leading)
                    }
                }
                .padding(.horizontal, compact ? 2 : 2)
                .frame(height: 44)
                // 0.1.24：默认模式左上品牌常显（自动沉浸只藏右上状态/按钮），
                // 专注模式仍随 chrome 一起淡出。
                .opacity(focusMode ? (chromeVisible ? 1 : 0) : 1)
                .allowsHitTesting(focusMode ? chromeVisible : true)
                Spacer(minLength: 0)
                // 异常/准备胶囊（9）：正在准备时带 ProgressView。
                if let notice = statusNotice {
                    HStack(spacing: 6) {
                        if isPreparingNotice {
                            ProgressView()
                                .controlSize(.small)
                                .tint(foreground)
                        }
                        Text(notice)
                    }
                        .font(.caption.weight(.semibold))
                        .foregroundColor(foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(
                            VicePalette.sunsetOrange.opacity(0.28)))
                        .overlay(Capsule().strokeBorder(
                            VicePalette.sunsetOrange.opacity(0.55), lineWidth: 1))
                        .opacity(chromeVisible ? 1 : 0)
                        .allowsHitTesting(chromeVisible)
                }
                // 状态圆点 + 11pt 小字（8）；异常胶囊在场时省小字防小窗溢出。
                HStack(spacing: 6) {
                    RecognitionDot(isActive: viewModel.isRecognizing,
                                   isLocked: isLocked,
                                   accessibilityText: viewModel.statusText)
                    if statusNotice == nil {
                        Text(statusDotLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(foregroundDim)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
                // 右按钮半透明胶囊（15）：高度 44，小窗按钮收窄。
                HStack(spacing: compact ? 2 : 4) {
                    // 0.2.6：信息抽屉开关（取代常驻右浮窗）。
                    chromeButton(icon: "info.circle", active: infoDrawerOpen,
                                 label: infoDrawerOpen ? "收起信息" : "信息",
                                 compact: tightButtons) {
                        toggleInfoDrawer()
                    }
                    chromeButton(icon: centeredLayout ? "rectangle.split.2x1" : "text.aligncenter",
                                 active: centeredLayout, label: "布局切换",
                                 compact: tightButtons) {
                        withAnimation(.easeInOut(duration: 0.3)) { centeredLayout.toggle() }
                    }
                    chromeButton(icon: focusMode ? "eye.slash.fill" : "eye",
                                 active: focusMode,
                                 label: focusMode ? "退出专注模式" : "专注模式",
                                 compact: tightButtons) {
                        setFocusMode(!focusMode)
                    }
                    chromeButton(icon: "globe", active: false,
                                 label: "语言模式 \(settings.languageMode.displayName)",
                                 compact: tightButtons) {
                        let modes = SubtitleLanguageMode.allCases
                        if let i = modes.firstIndex(of: settings.languageMode) {
                            settings.languageMode = modes[(i + 1) % modes.count]
                        }
                    }
                    NavigationLink { SettingsView() } label: {
                        Image(systemName: "gearshape")
                            .font(.body.weight(.semibold))
                            .foregroundColor(foreground)
                            .frame(width: tightButtons ? 34 : 40, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")
                }
                .padding(.horizontal, compact ? 6 : 8)
                .frame(height: 44)
                .background(chromeCapsule())
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
            }
            Spacer()
        }
        // 与主内容参考线对齐（0.1.13，原 28px 左缘比内容差 8pt）；0.2.3 iPhone 加横屏两侧安全区。
        .padding(.leading, (phone ? 16 : (compact ? 14 : 36)) + (phone ? insets.left : 0))
        .padding(.trailing, (phone ? 16 : (compact ? 14 : 36)) + (phone ? insets.right : 0))
        // 让开系统状态栏（0.1.14）：iPad 状态栏安全区 + 12pt（24+12=36，胶囊 36…80）；
        // 0.2.3 iPhone 竖屏安全区（刘海/灵动岛）+ 4pt，横屏无状态栏留 8pt。
        .padding(.top, phone
                 ? (insets.top > 0 ? insets.top + 4 : 8)
                 : systemTopInset + 12)
        // 0.1.24：chrome 显隐下放到各分组（左上品牌默认模式常显），外层不再整体隐藏。
        .animation(.easeInOut(duration: 0.4), value: chromeVisible)
    }

    /// 0.2.1（0.2.0(8) 验收第 4 条）：顶栏品牌均衡器小图标——5 条底部平齐、顶部跳动的
    /// 白色柱子，与 ViceFrequency 细线频谱区分；紧跟白色粗体「Vice Radio」。
    private func brandWaveformMark(compact: Bool) -> some View {
        let barWidth: CGFloat = compact ? 2.4 : 2.8
        let spacing: CGFloat = compact ? 2.0 : 2.4
        let maxHeight: CGFloat = compact ? 17 : 19
        let phases: [Double] = [0.0, 1.3, 2.1, 0.7, 1.8]
        let speeds: [Double] = [5.2, 4.4, 6.0, 4.8, 5.6]
        // 0.2.2（pan 反馈 2）：韵律线只在收音/识别进行时跳动；未收音时停住并收成
        // 等高短柱，不再空跳。浅底不加深色投影（避免与深色字糊成一团）。
        let recognizing = viewModel.isRecognizing
        let markColor: Color = isLightBackground
            ? Color(red: 0.16, green: 0.16, blue: 0.20) : Color.white
        return TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: !recognizing)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(0..<5, id: \.self) { index in
                    let wave = recognizing
                        ? 0.5 + 0.5 * sin(t * speeds[index] + phases[index]) : 0.0
                    let height = maxHeight * (0.30 + 0.70 * CGFloat(wave))
                    RoundedRectangle(cornerRadius: barWidth / 2, style: .continuous)
                        .fill(markColor)
                        .frame(width: barWidth, height: height)
                }
            }
            .frame(height: maxHeight, alignment: .bottom)
        }
        .frame(height: maxHeight, alignment: .bottom)
        .shadow(color: .black.opacity(isLightBackground ? 0.0 : 0.40), radius: 3, y: 1)
        .accessibilityHidden(true)
    }

    /// 0.1.25 顶栏胶囊台标：宽字标（如 SYMPHONY FM 3.2:1）按宽度展开到 30pt 高，
    /// 不再被方形 34pt 框压成一条细线；方形/整幅台标仍走原 StationBadge 样式。
    @ViewBuilder
    private func capsuleStationMark(height: CGFloat) -> some View {
        if isDemoStation, let art = UIImage(named: "idle-gta6-logo") {
            Image(uiImage: art)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: 96, maxHeight: height)
        } else if let logo = stationTheme.logoAsset,
           !stationTheme.isShowArtwork,
           let path = Bundle.main.path(forResource: logo, ofType: "png"),
           let logoImage = UIImage(contentsOfFile: path) {
            Image(uiImage: logoImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: 96, maxHeight: height)
                .frame(minWidth: height, minHeight: height)
        } else {
            StationBadge(theme: stationTheme,
                         isActive: viewModel.isRecognizing,
                         size: height)
        }
    }

    // MARK: - 0.1.25 待机页（左侧 R★ 标志 / 右侧 GTA6 官方主视觉）

    /// 待机页：全部是展示层（allowsHitTesting(false)），不设假卡片/死点击区；
    /// 点屏仍走原菜单开合，底部「开始识别」入口不变。
    private func idleStandbyLayout(size: CGSize) -> some View {
        let landscape = size.width >= 760 && size.width > size.height
        return Group {
            if isPhone {
                phoneStandbyLayout(size: size, landscape: size.width > size.height)
            } else if landscape {
                HStack(alignment: .center, spacing: size.width < 900 ? 20 : 40) {
                    idleBrandColumn(size: size, landscape: true)
                    idleCallToAction(size: size, landscape: true)
                }
            } else {
                VStack(spacing: size.height < 560 ? 10 : 24) {
                    idleBrandColumn(size: size, landscape: false)
                    idleCallToAction(size: size, landscape: false)
                }
            }
        }
        // 0.2.0(7)：底部菜单常显（宽窗 262pt / 窄窗 424pt），整块按菜单实际高度上提，说明小字不再被面板压住。
        // 0.2.3：iPhone 由外层内容区统一按菜单/浮动按钮占用让位，这里不再重复叠加。
        .padding(.bottom, isPhone ? 0 : menuReservedHeight(size))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 0.2.3 iPhone 待机页：按可用高度分三档（紧凑/中/大），竖屏纵向叠放、横屏左右并排；
    /// 顶部让开顶栏，底部让开菜单或右下开始按钮；全部为展示层，不拦截点屏手势。
    private func phoneStandbyLayout(size: CGSize, landscape: Bool) -> some View {
        let insets = windowInsets
        let occupied = menuVisible
            ? phoneMenuOccupied(size, insets: insets)
            : phoneControlOccupied(size, insets: insets)
        let avail = size.height - phoneContentTopPad(insets) - occupied
        let tight = !landscape && avail < 270
        let medium = !landscape && avail >= 270 && avail < 340
        let rLogo: CGFloat = landscape ? 92 : (tight ? 52 : (medium ? 76 : 96))
        let artHeight: CGFloat = landscape ? 88 : (tight ? 68 : (medium ? 96 : 120))
        let brandFont: Font = landscape
            ? Font.subheadline.bold()
            : (tight ? Font.footnote.bold()
                     : (medium ? Font.headline.bold() : Font.title3.bold()))
        let ctaSize: CGFloat = landscape ? 16 : (tight ? 15 : (medium ? 18 : 20))
        let showBrandSub = !landscape && avail >= 330
        let showDesc = !landscape && avail >= 360

        let brand = VStack(spacing: landscape ? 8 : (tight ? 4 : 8)) {
            if let rLogoImage = UIImage(named: "idle-rockstar-logo") {
                Image(uiImage: rLogoImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: rLogo, height: rLogo)
                    .shadow(color: Color(red: 1.0, green: 0.36, blue: 0.72).opacity(0.42),
                            radius: tight ? 14 : 20, y: 4)
                    .accessibilityLabel("Rockstar Games")
            } else {
                StationBadge(theme: stationTheme, isActive: false, size: rLogo)
            }
            VStack(spacing: 3) {
                Text("Vice Radio")
                    .font(brandFont)
                    .foregroundColor(.white)
                if showBrandSub {
                    Text("GTA VI 电台 · 歌词 · 对讲字幕")
                        .font(.footnote.weight(.medium))
                        .foregroundColor(.white.opacity(0.66))
                        .multilineTextAlignment(.center)
                }
            }
        }
        .allowsHitTesting(false)

        let cta = VStack(spacing: landscape ? 8 : (tight ? 4 : 8)) {
            if let art = UIImage(named: "idle-gta6-logo") {
                Image(uiImage: art)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: landscape ? 220 : (tight ? 190 : 270), maxHeight: artHeight)
                    .shadow(color: Color(red: 0.86, green: 0.30, blue: 0.72).opacity(0.35),
                            radius: tight ? 14 : 22)
                    .accessibilityLabel("Grand Theft Auto VI")
            }
            VStack(spacing: 4) {
                Text(viewModel.isRecognizing ? "正在聆听外放声音…" : "点按下方按钮开始识别")
                    .font(.system(size: ctaSize, weight: .bold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if showDesc {
                    Text("把设备放在电视/音箱旁，电台、歌词与对讲字幕将在这里双语显示")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .allowsHitTesting(false)

        return Group {
            if landscape {
                HStack(alignment: .center, spacing: 20) {
                    brand
                    cta
                }
            } else {
                VStack(spacing: tight ? 10 : (medium ? 14 : 18)) {
                    brand
                    cta
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 底部菜单占位高度（0.2.0(8)）：横屏只按菜单卡片实际高度（约 207pt）占位，
    /// 让 R★ / CTA 视觉上落在顶栏与菜单卡片之间的正中；0.2.0(7) 按 262pt 整框占位，
    /// 整块内容比可见区域中心高约 80pt（验收：待机页 R★ 与 CTA 偏高）。窄窗保持原占位。
    private func menuReservedHeight(_ size: CGSize) -> CGFloat {
        let bottomInset: CGFloat = windowClass(for: size) == .compact ? 12 : 20
        if size.width < 760 {
            let menuHeight = min(size.height * 0.58, 424)
            return min(menuHeight + bottomInset + 12, size.height * 0.52)
        }
        return min(188, size.height * 0.34)
    }

    /// 左列：R★ 霓虹黑卡标志（idle-rockstar-logo）+ 品牌副标。
    private func idleBrandColumn(size: CGSize, landscape: Bool) -> some View {
        let tight = !landscape && size.height < 560
        let logoSize: CGFloat = landscape
            ? min(226, max(150, size.height * 0.30))
            : (tight ? min(84, max(56, size.height * 0.16))
                     : min(132, max(96, size.height * 0.20)))
        return VStack(spacing: landscape ? 18 : (tight ? 4 : 10)) {
            if let rLogo = UIImage(named: "idle-rockstar-logo") {
                Image(uiImage: rLogo)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: logoSize, height: logoSize)
                    .shadow(color: Color(red: 1.0, green: 0.36, blue: 0.72).opacity(0.42),
                            radius: 26, y: 6)
                    .accessibilityLabel("Rockstar Games")
            } else {
                StationBadge(theme: stationTheme, isActive: false, size: logoSize)
            }
            if !tight {
                VStack(spacing: 5) {
                    Text("Vice Radio")
                        .font(landscape ? .title2.bold() : .headline.bold())
                        .foregroundColor(.white)
                    if landscape || size.height >= 600 {
                        Text("GTA VI 电台 · 歌词 · 对讲字幕")
                            .font(.footnote.weight(.medium))
                            .foregroundColor(.white.opacity(0.66))
                            .multilineTextAlignment(.center)
                    }
                }
            }
        }
        .frame(width: landscape ? min(292, size.width * 0.29) : nil)
        .allowsHitTesting(false)
    }

    /// 右区：GTA6 官方霓虹标志主视觉作背景（已抠黑底透明 PNG），
    /// 下方叠「点按下方按钮开始识别」引导文案。
    private func idleCallToAction(size: CGSize, landscape: Bool) -> some View {
        let tight = !landscape && size.height < 560
        let artMaxWidth: CGFloat = landscape
            ? min(470, size.width * 0.40)
            : (tight ? min(190, size.width * 0.46) : min(280, size.width * 0.62))
        let artMaxHeight: CGFloat = landscape
            ? min(310, size.height * 0.40)
            : (tight ? min(104, size.height * 0.22) : min(180, size.height * 0.24))
        return VStack(spacing: landscape ? 14 : (tight ? 4 : 10)) {
            if let art = UIImage(named: "idle-gta6-logo") {
                Image(uiImage: art)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: artMaxWidth, maxHeight: artMaxHeight)
                    .shadow(color: Color(red: 0.86, green: 0.30, blue: 0.72).opacity(0.35),
                            radius: 28)
                    .accessibilityLabel("Grand Theft Auto VI")
            }
            VStack(spacing: landscape ? 9 : 5) {
                Text(viewModel.isRecognizing ? "正在聆听外放声音…" : "点按下方按钮开始识别")
                    .font(.system(size: landscape ? 30 : (tight ? 16 : 22), weight: .bold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
                    .multilineTextAlignment(.center)
                if landscape || size.height >= 600 {
                    Text("把设备放在电视/音箱旁，电台、歌词与对讲字幕将在这里双语显示")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    // MARK: - 0.2.6 路人对话主画面 / 底部叠加条 / 说话人配色

    /// 说话人分色板（避开粉橙/紫渐变近似色；与暖色反馈底区分）：玉青、海湾青、金、天蓝、薄荷、暖沙。
    private static let speakerPalette: [Color] = [
        VicePalette.palmGreen,
        VicePalette.bayCyan,
        VicePalette.gold,
        Color(red: 0.56, green: 0.72, blue: 1.0),
        Color(red: 0.45, green: 0.88, blue: 0.78),
        Color(red: 0.95, green: 0.78, blue: 0.55)
    ]

    private func speakerPaletteColor(_ index: Int) -> Color {
        let count = Self.speakerPalette.count
        let safe = ((index % count) + count) % count
        let color = Self.speakerPalette[safe]
        // 浅底上原色对比不足，压暗一档保持可读。
        return isLightBackground
            ? ViceColorContrast.darkened(color, maxLuminance: 0.22)
            : color
    }

    /// 0.2.6：路人对话作为主画面时的全屏排版——说话人标签 + 冒号 + 按说话人分色的名字，正文白/亮色。
    private func npcMainLayout(line: SubtitleLine, size: CGSize) -> some View {
        let zh = line.textZH.trimmingCharacters(in: .whitespacesAndNewlines)
        let en = line.textEN.trimmingCharacters(in: .whitespacesAndNewlines)
        let showZH = settings.languageMode != .englishOnly && !zh.isEmpty
        let showEN = settings.languageMode != .chineseOnly && !en.isEmpty && !(showZH && en == zh)
        let base = effectiveFontSize(for: size)
        let speaker = viewModel.npcMainSpeaker
            ?? OverlaySpeakerStyle.label(speaker: line.speaker)
        let speakerColor = speakerPaletteColor(
            OverlaySpeakerStyle.colorIndex(speaker: line.speaker, trackN: line.trackN))
        let compact = windowClass(for: size) == .compact || size.height < 560
        return VStack(spacing: compact ? 12 : 18) {
            HStack(spacing: 8) {
                Image(systemName: "person.wave.2.fill")
                    .font(.system(size: compact ? 13 : 15, weight: .bold))
                Text("路人对话")
                    .font(.system(size: compact ? 12 : 13, weight: .heavy))
                    .tracking(1.4)
            }
            .foregroundColor(speakerColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(speakerColor.opacity(isLightBackground ? 0.16 : 0.20)))
            .overlay(Capsule().strokeBorder(speakerColor.opacity(0.55), lineWidth: 1))

            VStack(spacing: 10) {
                if showZH {
                    (Text("\(speaker)：")
                        .foregroundColor(speakerColor)
                        .fontWeight(.heavy)
                        + Text(zh).foregroundColor(foreground))
                        .font(.system(size: base * 1.04, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineSpacing(base * 0.18)
                        .lineLimit(4)
                        .minimumScaleFactor(0.72)
                }
                if showEN {
                    Text(showZH ? en : "\(speaker)：\(en)")
                        .font(.system(size: base * 0.80, weight: .semibold, design: .rounded))
                        .foregroundColor(foreground.opacity(focusMode ? 0.96 : 0.88))
                        .multilineTextAlignment(.center)
                        .lineSpacing(base * 0.14)
                        .lineLimit(3)
                        .minimumScaleFactor(0.72)
                }
            }
            .id(line.id)
            .transition(.opacity)
        }
        .frame(maxWidth: 660)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .animation(.easeInOut(duration: 0.3), value: line.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("路人对话：\(showZH ? zh : en)")
    }

    /// 0.2.6：底部固定预留区叠加条（来源标识 + 当前句；字号小一档、最多两行、超长缩字不截断）。
    /// 沉浸（专注）模式保留，尺寸更小、更透明；不覆盖主画面（主内容底部已按预留高度让位）。
    private func overlayBarStack(size: CGSize) -> some View {
        let insets = windowInsets
        let phone = isPhone
        let landscapePhone = phone && size.width > size.height
        let compact = landscapePhone || windowClass(for: size) == .compact
        let bottomOccupied: CGFloat = focusMode
            ? insets.bottom + 18
            : (menuVisible
               ? (phone ? phoneMenuOccupied(size, insets: insets)
                        : min(size.height * 0.42, 262) + 16)
               : (phone ? phoneControlOccupied(size, insets: insets) : 76))
        let baseFont = effectiveFontSize(for: size)
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: CGFloat(OverlayBarSpec.spacing)) {
                ForEach(viewModel.displayOverlays) { item in
                    overlayBarRow(item: item, baseFont: baseFont, compact: compact)
                }
            }
            .padding(.leading, (phone ? insets.left + 16 : 24))
            .padding(.trailing, (phone ? insets.right + 16 : 24))
            .frame(maxWidth: 660)
            .frame(maxWidth: .infinity)
            .padding(.bottom, bottomOccupied + 4)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
    }

    private func overlayBarRow(item: DisplayOverlayItem, baseFont: Double,
                              compact: Bool) -> some View {
        let immersiveScale = focusMode ? OverlayBarSpec.immersiveScale : 1.0
        let font = max(14, baseFont * OverlayBarSpec.fontScale * immersiveScale)
        let zh = item.line.textZH.trimmingCharacters(in: .whitespacesAndNewlines)
        let en = item.line.textEN.trimmingCharacters(in: .whitespacesAndNewlines)
        let showZH = settings.languageMode != .englishOnly && !zh.isEmpty
        let primary: String
        if showZH {
            primary = zh
        } else {
            primary = en
        }
        let barText = isLightBackground
            ? Color(red: 0.10, green: 0.10, blue: 0.14)
            : Color.white
        let barFill = isLightBackground
            ? Color.white.opacity(0.72)
            : Color(red: 0.045, green: 0.065, blue: 0.10).opacity(0.62)
        let badgeColor: Color = {
            switch item.track {
            case .radio: return accentOnBackground
            case .police: return isLightBackground
                ? ViceColorContrast.darkened(VicePalette.gold, maxLuminance: 0.22)
                : VicePalette.gold
            case .npc: return speakerPaletteColor(item.speakerColorIndex)
            }
        }()
        let speakerColor = speakerPaletteColor(item.speakerColorIndex)
        var composed = Text("")
        if item.track == .npc, let speaker = item.speaker, !speaker.isEmpty, showZH {
            composed = composed
                + Text("\(speaker)：").foregroundColor(speakerColor).fontWeight(.heavy)
        }
        composed = composed + Text(primary).foregroundColor(barText)
        let pending = item.isPending
        return HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: item.track.iconName)
                    .font(.system(size: 9.5, weight: .bold))
                Text(item.sourceLabel)
                    .font(.system(size: 10.5, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundColor(badgeColor)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(badgeColor.opacity(0.16)))
            .overlay(Capsule().strokeBorder(badgeColor.opacity(0.5), lineWidth: 1))
            composed
                .font(.system(size: CGFloat(font), weight: .semibold))
                .lineSpacing(CGFloat(font) * 0.14)
                .lineLimit(OverlayBarSpec.maxTextLines)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minHeight: CGFloat(isPhone ? OverlayBarSpec.rowHeightPhone
                                          : OverlayBarSpec.rowHeightPad) - 6,
               alignment: .center)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(barFill)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(foreground.opacity(0.16), lineWidth: 1))
        .opacity((focusMode ? OverlayBarSpec.immersiveOpacity : 1.0) * (pending ? 0.66 : 1.0))
        .animation(.easeInOut(duration: 0.25), value: pending)
    }

    /// 顶栏毛玻璃胶囊（0.1.16 美化）：ultraThinMaterial 打底 + 主题色斜向
    /// 薄渐变 + 主题色→前景渐变描边 + 主题色柔光，浅底用压暗主题色保对比。
    private func chromeCapsule() -> some View {
        let accent = accentOnBackground
        return Capsule()
            .fill(.ultraThinMaterial)
            .overlay(
                Capsule().fill(LinearGradient(
                    colors: [accent.opacity(isLightBackground ? 0.14 : 0.20),
                             accent.opacity(0.02)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(
                Capsule().strokeBorder(LinearGradient(
                    colors: [accent.opacity(0.85),
                             accent.opacity(0.30),
                             foreground.opacity(0.22)],
                    startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1.2))
            .shadow(color: accent.opacity(isLightBackground ? 0.16 : 0.28),
                    radius: 12, y: 3)
    }

    private func chromeButton(icon: String, active: Bool, label: String,
                              compact: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundColor(active ? accentOnBackground : foreground)
                .frame(width: compact ? 34 : 40, height: 36)
                // 选中态（7）：主题色图标 + 主题色半透明底座。
                .background(Circle().fill(active ? accentSelectedFill : .clear))
                // 命中区扩到 44×44（23）：视觉尺寸不变，整块可点。
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 0.2.6 信息抽屉（取代常驻右浮窗）

    private func toggleInfoDrawer() {
        infoDrawerWorkItem?.cancel()
        infoDrawerWorkItem = nil
        withAnimation(.easeInOut(duration: 0.25)) {
            infoDrawerOpen.toggle()
        }
        if infoDrawerOpen { scheduleInfoDrawerAutoCollapse() }
    }

    /// 抽屉打开后 4s 自动收起（看完即走，不长期占画面）。
    private func scheduleInfoDrawerAutoCollapse() {
        infoDrawerWorkItem?.cancel()
        let item = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.25)) { infoDrawerOpen = false }
        }
        infoDrawerWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: item)
    }

    /// 信息抽屉：默认收起、点顶栏信息图标从右侧滑出、半透明覆盖、不参与布局、4s 自动收起。
    /// 底色跟随主题取色（深底冷调深色玻璃 / 亮底浅色玻璃），不再固定深色发灰。
    private func infoDrawer(size: CGSize) -> some View {
        let items: [(String, String, String)] = [
            ("音源", viewModel.isUsingXboxAudio ? "Xbox 串流" : "麦克风",
             viewModel.isUsingXboxAudio ? "waveform" : "mic.fill"),
            ("状态", statusDotLabel, "radiowaves.left.and.right"),
            ("电台", displayStationZH ?? displayStationEN ?? "尚未识别", "radio")
        ]
        let drawerFill = isLightBackground
            ? Color.white.opacity(0.66)
            : Color(red: 0.045, green: 0.065, blue: 0.10).opacity(0.56)
        return HStack {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: item.2).font(.caption2.weight(.bold))
                            Text(item.0).font(.caption2.weight(.bold))
                        }
                        .foregroundColor(foreground.opacity(0.62))
                        Text(item.1)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(foreground)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                }
                if let title = viewModel.contentTitle, !title.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: "music.note").font(.caption2.weight(.bold))
                            Text("当前").font(.caption2.weight(.bold))
                        }
                        .foregroundColor(foreground.opacity(0.62))
                        Text(title)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(foreground)
                            .lineLimit(3)
                            .minimumScaleFactor(0.8)
                    }
                }
                if viewModel.displayMainTrack != nil || !viewModel.displayOverlays.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: "square.stack.3d.up.fill")
                                .font(.caption2.weight(.bold))
                            Text("显示优先级").font(.caption2.weight(.bold))
                        }
                        .foregroundColor(foreground.opacity(0.62))
                        Text(prioritySummaryText)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(foreground)
                            .lineLimit(3)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
            .padding(14)
            .frame(width: 184, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                        .fill(drawerFill))
                    .overlay(RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                        .strokeBorder(chipStroke, lineWidth: 1)))
            .shadow(color: .black.opacity(isLightBackground ? 0.16 : 0.34), radius: 18, y: 6)
        }
        .padding(.trailing, (isPhone ? windowInsets.right : 0) + 16)
        .padding(.top, (isPhone ? windowInsets.top : systemTopInset) + 64)
        .padding(.bottom, (isPhone ? windowInsets.bottom : 0) + 96)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .allowsHitTesting(false)
    }

    /// 抽屉里的显示优先级摘要（主画面 / 叠加条，供验收一眼确认三路状态）。
    private var prioritySummaryText: String {
        let mainText = viewModel.displayMainTrack?.displayName ?? "无"
        let overlayText = viewModel.displayOverlays.isEmpty
            ? "无"
            : viewModel.displayOverlays
                .map { $0.track == .npc ? "\($0.sourceLabel)" : $0.sourceLabel }
                .joined(separator: "、")
        return "主画面：\(mainText)\n叠加条：\(overlayText)"
    }

    private func bottomRightControl(size: CGSize) -> some View {
        let insets = windowInsets
        return VStack {
            Spacer()
            HStack {
                Spacer()
                Button {
                    handleStartAction()
                } label: {
                    Label(bottomStartTitle,
                          systemImage: bottomStartIcon)
                        .font(.subheadline.weight(.bold))
                        // 开始态（7）：主题色渐变 + 白字，与菜单内开始按钮一致；
                        // 暂停态保留半透明胶囊，不抢字幕。
                        .foregroundColor(viewModel.isRecognizing
                                         ? foreground : .white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background {
                            if viewModel.isRecognizing {
                                Capsule().fill(.ultraThinMaterial)
                                    .overlay(Capsule().strokeBorder(
                                        chipStroke, lineWidth: 1))
                            } else {
                                Capsule().fill(startButtonGradient)
                                    .overlay(Capsule().strokeBorder(
                                        foreground.opacity(0.28),
                                        lineWidth: 1))
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(viewModel.isRecognizing ? "停止识别" : "开始识别")
                // 与顶栏 chrome 同步淡出/复显（11）。
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
                .animation(.easeInOut(duration: 0.4), value: chromeVisible)
            }
        }
        .padding(.leading, isPhone ? insets.left + 16 : (size.width < 560 ? 14 : 36))
        .padding(.trailing, isPhone ? insets.right + 16 : (size.width < 560 ? 14 : 36))
        // 菜单可见时本按钮不渲染（1），底部间距固定即可；0.2.3 iPhone 叠加 Home 指示条安全区。
        .padding(.bottom, isPhone ? (isPhoneLandscape(size) ? 8 : 12) + insets.bottom : 26)
    }

    /// 0.2.3（真机反馈第 5 条）：iPhone 统一「垂直居中台标块（台标 / 台名 / 标签）+ 歌词流」；
    /// 竖屏上下叠放，横屏左右并排（台标列限宽，长标签在列内截断，不再侵入歌词区）。
    @ViewBuilder
    private func portraitLayout(size: CGSize) -> some View {
        let phone = isPhone
        let phoneLandscape = phone && size.width > size.height
        let compact = windowClass(for: size) == .compact || size.height < 560
        let insets = windowInsets
        // 居中布局且台名已移入顶栏胶囊时，主体不再重复显示台标列（与 iPad 横屏居中一致）。
        let compactChrome = size.width < 560
        let showsStationInCapsule = false
        // iPhone 底部菜单展开时隐藏主体台标块，把高度留给菜单与当前句。
        let showStation = !focusMode && !(phone && menuVisible) && !showsStationInCapsule
        let phoneStationWidth: CGFloat = phoneLandscape
            ? min(230, max(170, size.width * 0.28))
            : max(160, size.width - insets.left - insets.right - 32)
        if phoneLandscape {
            HStack(alignment: .center, spacing: 18) {
                if showStation {
                    phoneStationHeader(size: size, landscape: true, width: phoneStationWidth)
                        .frame(width: phoneStationWidth)
                }
                subtitlePanel(alignment: .center,
                              columnAlignment: showStation ? .leading : .center,
                              size: size)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if phone {
            VStack(spacing: 12) {
                if showStation {
                    phoneStationHeader(size: size, landscape: false, width: phoneStationWidth)
                }
                subtitlePanel(alignment: .center, size: size)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: compact ? 18 : 32) {
                if showStation {
                    if compact {
                        stationPanel(logoSize: 84, compact: true)
                    } else {
                        stationPanel(logoSize: min(180, size.width * 0.30), compact: false)
                    }
                }
                subtitlePanel(alignment: .center, size: size)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 0.2.3：iPhone 台标块（台标 / 台名 / 标签垂直居中），横屏放左侧限宽列、竖屏通栏。
    private func phoneStationHeader(size: CGSize, landscape: Bool, width: CGFloat) -> some View {
        let logoSize: CGFloat = landscape ? 76 : min(150, size.width * 0.34)
        let contentMaxWidth = min(280, max(96, width - 112))
        return VStack(spacing: landscape ? 6 : 10) {
            stationMark(size: logoSize)
                .id(viewModel.stationName ?? "none")
                .transition(.scale(scale: 0.88).combined(with: .opacity))
            VStack(spacing: landscape ? 2 : 4) {
                Text(displayStationZH ?? displayStationEN ?? "尚未识别到电台")
                    .font(landscape ? .subheadline.bold() : .title3.bold())
                    .foregroundColor(foreground)
                    .lineLimit(landscape ? 2 : 1)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
                if let en = displayStationEN, displayStationZH != nil {
                    Text(en)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(foregroundDim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.center)
                }
            }
            .opacity(viewModel.isAdBreak ? 0.6 : 1)
            .animation(.easeInOut(duration: 0.25), value: viewModel.isAdBreak)
            tagRow(centered: true, contentMaxWidth: contentMaxWidth)
        }
        .frame(maxWidth: width, alignment: .center)
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: viewModel.stationName)
    }

    // MARK: - 左侧台标面板

    @ViewBuilder
    private func stationPanel(logoSize: CGFloat, compact: Bool) -> some View {
        if compact {
            // 小窗横排台标：logo 左、台名/标签右，不占字幕高度。
            HStack(alignment: .center, spacing: 14) {
                stationMark(size: logoSize)
                    .id(viewModel.stationName ?? "none")
                VStack(alignment: .leading, spacing: 5) {
                    Text(displayStationZH
                         ?? displayStationEN ?? "尚未识别到电台")
                        .font(.headline.bold())
                        .foregroundColor(foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let en = displayStationEN, displayStationZH != nil {
                        Text(en)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(foregroundDim)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    tagRow(centered: false)
                }
                .opacity(viewModel.isAdBreak ? 0.6 : 1)
                .animation(.easeInOut(duration: 0.25), value: viewModel.isAdBreak)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.spring(response: 0.45, dampingFraction: 0.82),
                       value: viewModel.stationName)
        } else {
            stationPanelVertical(logoSize: logoSize)
        }
    }

    /// 0.2.0(7) 统一空态视觉：尚未识别到电台时用与待机页同一枚 R★ 霓虹标志代替「FM」占位图，
    /// 待机与识别中两套图统一（识别中只多下方电平波形）。
    @ViewBuilder
    private func stationMark(size: CGFloat) -> some View {
        let noStation = displayStationZH == nil && displayStationEN == nil
        if isDemoStation, let art = UIImage(named: "idle-gta6-logo") {
            // 0.2.3（真机反馈第 3 条）：Mock 演示界面改用 GTA6 官方主视觉（大台标），不再用 LT / VW 字母徽章。
            Image(uiImage: art)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size * 1.9, height: size)
                .shadow(color: Color(red: 0.86, green: 0.30, blue: 0.72).opacity(0.35), radius: 18)
                .accessibilityLabel("Grand Theft Auto VI")
        } else if noStation, let rLogo = UIImage(named: "idle-rockstar-logo") {
            Image(uiImage: rLogo)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .shadow(color: Color(red: 1.0, green: 0.36, blue: 0.72).opacity(0.42),
                        radius: 22, y: 5)
                .accessibilityLabel("Rockstar Games")
        } else {
            StationBadge(theme: stationTheme, isActive: viewModel.isRecognizing, size: size)
        }
    }

    /// 主布局：图标居中，电台名在图标正下方居中（中文一行、英文一行），
    /// 标签行同轴居中（0.1.11）。
    private func stationPanelVertical(logoSize: CGFloat) -> some View {
        VStack(alignment: .center, spacing: 18) {
            stationMark(size: logoSize)
                .id(viewModel.stationName ?? "none")
                .transition(.scale(scale: 0.85).combined(with: .opacity))

            VStack(alignment: .center, spacing: 8) {
                VStack(spacing: 2) {
                    Text(displayStationZH
                         ?? displayStationEN ?? "尚未识别到电台")
                        .font(.title2.bold())
                        .foregroundColor(foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let en = displayStationEN,
                       displayStationZH != nil {
                        Text(en)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(foregroundDim)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .multilineTextAlignment(.center)
                .id(viewModel.stationNameEN ?? viewModel.stationName ?? "none")
                .transition(.move(edge: .bottom).combined(with: .opacity))
                // 广告弱提示（0.1.13，方案 A）：广告期间台名半透明，DJ/歌曲回来恢复。
                .opacity(viewModel.isAdBreak ? 0.6 : 1)
                .animation(.easeInOut(duration: 0.25), value: viewModel.isAdBreak)

                tagRow(centered: true)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .animation(.spring(response: 0.45, dampingFraction: 0.82),
                   value: viewModel.stationName)
    }

    /// 标签行：库类型标签（电台/歌曲/NPC/警用，点播节目标「节目」）
    /// 与内容标签（曲名/节目名）同高、同字号、同基线对齐（0.1.11）。
    /// 无内容标题时只显示类型标签，不弹「正在聆听」类检测字样。
    @ViewBuilder
    private func tagRow(centered: Bool, contentMaxWidth: CGFloat? = nil) -> some View {
        if viewModel.libraryKind != nil || viewModel.contentTitle != nil {
            HStack(spacing: 8) {
                if let libraryKind = viewModel.libraryKind {
                    // 类型 chip 用库语义色（14）。
                    tagChip(icon: libraryTagIcon,
                            text: libraryTagText(libraryKind),
                            tint: VicePalette.libraryColor(libraryKind))
                }
                // 警用（0.1.23）：调度员标签并到「警用对讲」右侧成组，
                // 与民用「歌曲」+「歌曲名」两个标签并排的排版保持一致。
                if viewModel.libraryKind == .police,
                   let speaker = displaySpeaker, !speaker.isEmpty {
                    speakerTagChip(speaker)
                }
                // 广告弱提示（0.1.13，方案 A）：广告轨期间明示「广告」，台名同步半透明；
                // 台内广告与新闻共用轨道，电台名沿用上一确认电台（见 SubtitleViewModel）。
                if viewModel.isAdBreak {
                    tagChip(icon: "megaphone.fill", text: "广告",
                            tint: VicePalette.sunsetOrange)
                }
                // 警用（0.1.14）：主副标题已显示机构名，contentTitle 只是当前
                // 播报原文，与右侧大字幕重复且被截断，不再放进标签行。
                if let title = viewModel.contentTitle, !title.isEmpty,
                   viewModel.libraryKind != .police {
                    tagChip(icon: contentTagIcon, text: title)
                        .frame(maxWidth: contentMaxWidth ?? 280)
                        .layoutPriority(-1)
                }
            }
            // 0.1.16 居中对齐修复：上面标题 chip 带 maxWidth 弹性框 + 负优先级，
            // HStack 会把剩余宽度都塞给它，可见内容整体偏左（真机「电台/曲名」
            // 两个 chip 的中线比台名偏左约 20pt）。fixedSize 让 HStack 按内容
            // 固有宽度收紧（超长标题仍在 280 上限内截断），外层再居中才对齐。
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity,
                   alignment: centered ? .center : .leading)
        }
    }

    /// 标签 chip；tint 非空（类型 chip，14）时底/描边用库语义色，
    /// 深底文字同色、浅底文字保持深字保对比度（金/绿/青在浅底太淡）。
    private func tagChip(icon: String, text: String,
                         tint: Color? = nil) -> some View {
        let textColor: Color = (tint != nil && !isLightBackground)
            ? tint! : foreground
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
            Text(text)
                .font(.caption.weight(.bold))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundColor(textColor)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(
            tint?.opacity(isLightBackground ? 0.22 : 0.18) ?? chipFill))
        .overlay(Capsule().strokeBorder(
            tint?.opacity(0.60) ?? chipStroke, lineWidth: 1))
    }

    /// 调度员 chip（0.1.23）：与「警用对讲」同高、同样式并排成一组，
    /// 中文在前、英文原名小一号弱化，超长截断到 280pt。
    private func speakerTagChip(_ speaker: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "person.wave.2.fill")
                .font(.caption2.weight(.bold))
            if let zh = SpeakerNames.chineseName(for: speaker) {
                Text(zh)
                    .font(.caption.weight(.bold))
                Text(speaker)
                    .font(.caption2.weight(.medium))
                    .opacity(0.78)
            } else {
                Text(speaker)
                    .font(.caption.weight(.bold))
            }
        }
        .foregroundColor(foreground)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(chipFill))
        .overlay(Capsule().strokeBorder(chipStroke, lineWidth: 1))
        .frame(maxWidth: 280)
        .layoutPriority(-1)
    }

    private func libraryTagText(_ kind: LibraryKind) -> String {
        // 点播节目（独立节目）不标「电台」，与台内节目区分。
        if kind == .radio,
           let en = viewModel.stationNameEN,
           StationNames.isStandaloneShow(en) {
            return "节目"
        }
        return kind.displayName
    }

    private var libraryTagIcon: String {
        switch viewModel.libraryKind {
        case .radio: return "antenna.radiowaves.left.and.right"
        case .music: return "music.note"
        case .npc: return "person.wave.2.fill"
        case .police: return "shield.fill"
        case nil: return "radio"
        }
    }

    private var contentTagIcon: String {
        switch viewModel.libraryKind {
        case .music: return "music.quarternote.3"
        case .police: return "antenna.radiowaves.left.and.right"
        case .npc: return "text.bubble.fill"
        default: return "mic.fill"
        }
    }

    /// 当前行说话人：有值用原值；警察对讲且为空时兜底调度员。
    private var displaySpeaker: String? {
        if let speaker = viewModel.currentLine?.speaker, !speaker.isEmpty {
            return speaker
        }
        if viewModel.libraryKind == .police, viewModel.currentLine != nil {
            return "Central/heli dispatch"
        }
        return nil
    }

    // MARK: - 右侧字幕

    /// - Parameters:
    ///   - alignment: 面板内文字的行对齐（.center 时前后行/当前行/说话人都居中）。
    ///   - columnAlignment: 660 字幕列在可用区里的摆放；nil 时跟随 alignment
    ///     （居中布局/竖屏居中；两栏横屏传 .leading，让列贴左列起点、文本列内居中）。
    /// 前奏/等待首句时展示的当前歌曲信息（0.1.23）：从曲名「歌名 — 艺人」拆分；
    /// 词曲作者库里没有，先展示艺人/演出者。
    private var preludeSong: (title: String, artist: String?)? {
        guard viewModel.libraryKind == .music || viewModel.libraryKind == .radio,
              let raw = viewModel.contentTitle,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let parts = raw.components(separatedBy: " — ")
        if parts.count >= 2 {
            let title = parts[0].trimmingCharacters(in: .whitespaces)
            let artist = parts.dropFirst().joined(separator: " — ")
                .trimmingCharacters(in: .whitespaces)
            return (title, artist.isEmpty ? nil : artist)
        }
        return (raw, nil)
    }

    private var preludeSongTitle: String? { preludeSong?.title }

    private var preludeSongArtist: String? {
        guard let song = preludeSong else { return nil }
        return song.artist
    }

    private func subtitlePanel(alignment: HorizontalAlignment,
                               columnAlignment: Alignment? = nil,
                               size: CGSize) -> some View {
        // Equatable 子视图：麦克风电平每 0.15s 刷新时，
        // 字幕内容没变就不重绘，滚动动画不被打断（流畅度优化）。
        SubtitlePanelView(
            currentLine: viewModel.currentLine,
            pastLines: viewModel.libraryKind == .police
                ? viewModel.policeHistory : viewModel.pastLines,
            upcomingLines: viewModel.upcomingLines,
            policeMode: viewModel.libraryKind == .police,
            fontSize: effectiveFontSize(for: size),
            languageMode: settings.languageMode,
            focusMode: focusMode,
            centered: alignment == .center,
            isRecognizing: viewModel.isRecognizing,
            // 电平只喂空态波形（10）：有当前行时恒 0，
            // Equatable 面板不被 0.15s 电平刷新打断滚动动画。
            inputLevel: viewModel.currentLine == nil
                ? viewModel.inputLevel : 0,
            // 0.2.3：iPhone 仅在菜单展开时收成单句；横屏识别中（菜单收起）保留歌词流（3 槽）。
            compactHeight: isPhone
                ? (menuVisible || (size.width > size.height ? size.height < 330 : size.height < 560))
                : size.height < 560,
            // 0.2.4：手机大字号（有效字号 ≥46）竖屏也用 3 槽视口，避免 5 槽总高顶出屏幕。
            narrowLyric: isPhone && ((size.width > size.height && !menuVisible)
                || effectiveFontSize(for: size) >= 46),
            foreground: foreground,
            isLightBackground: isLightBackground,
            isGap: viewModel.isSubtitleGap,
            preludeTitle: preludeSongTitle,
            preludeArtist: preludeSongArtist,
            preludeStation: viewModel.stationName,
            instrumentalTrack: viewModel.currentTrackInstrumental,
            preludeCountdown: viewModel.secondsToNextLyric.map { Int($0.rounded(.up)) })
        .equatable()
        // 字幕列限宽 660（3，面板内），列在可用区内按 columnAlignment 摆放。
        .frame(maxWidth: .infinity,
               alignment: columnAlignment ?? (alignment == .center ? .center : .leading))
    }

    // MARK: - 二级菜单

    private func secondaryMenu(size: CGSize) -> some View {
        let phone = isPhone
        let compact = size.width < 760
        let landscapePhone = phone && size.width > size.height
        // 0.2.5：分型与入口文案收口到 MainMenuSpec（纯逻辑，自动化测试保证各分型都含音源切换与 Xbox 入口且不裁切）。
        let spec = MainMenuSpec.spec(width: size.width, isPhone: phone,
                                     isLandscape: size.width > size.height)
        return Group {
            if spec.variant == .phoneLandscape {
                phoneLandscapeMenu
            } else if spec.variant == .phonePortrait {
                phonePortraitMenu
            } else if spec.variant == .padCompact {
                // 小窗堆叠：每行只放得下的内容，按钮不挤出屏幕。
                VStack(spacing: 12) {
                    audioSourceControl(compact: true)
                    HStack(spacing: 10) {
                        startButton(compact: true)
                        Spacer(minLength: 0)
                        menuLink(icon: "shippingbox", label: spec.linkLabels[0]) { ResourcePackView() }
                        menuLink(icon: "waveform.path.ecg", label: spec.linkLabels[1]) {
                            DiagnosticsView(log: viewModel.diagnosticLog)
                        }
                        menuLink(icon: "gamecontroller", label: spec.linkLabels[2]) { XboxP0View() }
                        menuLink(icon: "gearshape", label: spec.linkLabels[3]) { SettingsView() }
                    }
                    levelMeterRow
                    fontSliderRow(compact: true)
                    HStack(spacing: 12) {
                        appearancePicker(width: 200)
                        Spacer(minLength: 0)
                        themeCircles(diameter: 24)
                    }
                    matchMetaRow
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                // 0.2.5（真机反馈 1）：iPad 宽屏（横屏）原先缺「麦克风 / Xbox 串流」切换，
                // 只能点「开始识别」走默认麦克风；补回与竖屏（窄窗）一致的音源分段控件与说明。
                VStack(spacing: 14) {
                    audioSourceControl(compact: false)
                    HStack(spacing: 18) {
                        startButton(compact: false)
                        levelMeterRow
                        Spacer(minLength: 8)
                        menuLink(icon: "shippingbox", label: spec.linkLabels[0]) { ResourcePackView() }
                        menuLink(icon: "waveform.path.ecg", label: spec.linkLabels[1]) {
                            DiagnosticsView(log: viewModel.diagnosticLog)
                        }
                        menuLink(icon: "gamecontroller", label: spec.linkLabels[2]) { XboxP0View() }
                        menuLink(icon: "gearshape", label: spec.linkLabels[3]) { SettingsView() }
                    }
                    HStack(spacing: 18) {
                        fontSliderRow(compact: false)
                        appearancePicker(width: 210)
                        themeCircles(diameter: 28)
                        Spacer()
                        matchMetaRow
                    }
                }
            }
        }
        .padding(phone ? (landscapePhone ? 10 : 12) : (compact ? 14 : 18))
        .background(
            RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                        .strokeBorder(chipStroke, lineWidth: 1)))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
    }

    /// 0.2.3 iPhone 竖屏菜单：单列排布，主按钮通栏、资源包/诊断/设置一行，控件互不挤压。
    private var phonePortraitMenu: some View {
        VStack(spacing: 10) {
            audioSourceControl(compact: true)
            startButton(compact: true, expanded: true)
            HStack(spacing: 10) {
                menuLink(icon: "shippingbox", label: "资源包") { ResourcePackView() }
                menuLink(icon: "waveform.path.ecg", label: "诊断") {
                    DiagnosticsView(log: viewModel.diagnosticLog)
                }
                menuLink(icon: "gamecontroller", label: "Xbox") { XboxP0View() }
                menuLink(icon: "gearshape", label: "设置") { SettingsView() }
                Spacer(minLength: 0)
            }
            levelMeterRow
                .frame(maxWidth: .infinity, alignment: .leading)
            fontSliderRow(compact: true)
            HStack(spacing: 10) {
                // 0.2.5：宽度 150→180，避免「跟随系统」被截成「跟随…」。
                appearancePicker(width: 180)
                Spacer(minLength: 0)
                themeCircles(diameter: 22)
            }
            matchMetaRow
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 0.2.5 iPhone 横屏菜单：三行紧凑条（约 138pt），与竖屏信息对齐——
    /// 含音源切换、音源说明、暂未匹配行；各控件给定宽度，不再挤出右边缘。
    private var phoneLandscapeMenu: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Picker("音频源", selection: $settings.audioInputChoice) {
                    ForEach(AudioInputChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .disabled(viewModel.isRecognizing || viewModel.isPreparing)
                startButton(compact: true)
                Spacer(minLength: 0)
                menuLink(icon: "shippingbox", label: "资源包") { ResourcePackView() }
                menuLink(icon: "waveform.path.ecg", label: "诊断") {
                    DiagnosticsView(log: viewModel.diagnosticLog)
                }
                menuLink(icon: "gamecontroller", label: "Xbox") { XboxP0View() }
                menuLink(icon: "gearshape", label: "设置") { SettingsView() }
            }
            HStack(spacing: 8) {
                levelMeterRow
                fontSliderRow(compact: true, width: 160)
                appearancePicker(width: 156)
                themeCircles(diameter: 20)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Text(audioSourceHint)
                    .font(.caption2)
                    .foregroundColor(foreground.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                matchMetaRow
                    .layoutPriority(1)
            }
        }
    }

    // MARK: - 0.2.0(5) 显式音源选择 / 一键连接 / 掉线恢复

    private var isXboxStartMode: Bool { settings.audioInputChoice == .xboxStream }

    private var startButtonTitle: String {
        if viewModel.isRecognizing { return "停止识别" }
        if isXboxStartMode && !xbox.isStreaming { return "连接 Xbox 并开始识别" }
        return "开始识别"
    }

    private var startButtonIcon: String {
        if viewModel.isRecognizing { return "stop.fill" }
        if isXboxStartMode { return xbox.isStreaming ? "waveform" : "antenna.radiowaves.left.and.right" }
        return "mic.fill"
    }

    private var bottomStartTitle: String {
        if viewModel.isRecognizing { return "停止识别" }
        if isXboxStartMode && !xbox.isStreaming { return "连接 Xbox" }
        return "开始"
    }

    private var bottomStartIcon: String {
        if viewModel.isRecognizing { return "stop.fill" }
        if isXboxStartMode { return xbox.isStreaming ? "waveform" : "antenna.radiowaves.left.and.right" }
        return "play.fill"
    }

    /// 开始 / 停止按钮统一入口：麦克风直接开始；Xbox 串流未连接先走一键连接面板（首次弹实验性说明）。
    private func handleStartAction() {
        if viewModel.isRecognizing {
            viewModel.stopRecognition()
            return
        }
        switch settings.audioInputChoice {
        case .microphone:
            viewModel.startRecognition(source: .microphone)
        case .xboxStream:
            if xbox.isStreaming {
                viewModel.startRecognition(source: .xboxStream)
            } else if !UserDefaults.standard.bool(forKey: "settings.xboxFirstUseAcknowledged") {
                showXboxIntro = true
            } else {
                viewModel.armXboxAutoStart()
                showXboxQuickConnect = true
            }
        }
    }

    /// 当前音源说明（竖屏菜单、iPad 宽屏菜单与 iPhone 横屏底部第三行共用同一文案）。
    private var audioSourceHint: String {
        isXboxStartMode
            ? (isPhone
               ? "Xbox 串流：只取主机音频（设备不出声、不显示画面）；使用固定识别参数。未连接时点下方「连接 Xbox 并开始识别」。"
               : "Xbox 串流：只取主机音频（设备不出声、不显示画面）；使用固定识别参数，麦克风参数不生效。未连接时点下方「连接 Xbox 并开始识别」。")
            : "麦克风：用设备聆听电视/音箱外放；灵敏度与麦克风参数生效。"
    }

    /// 待机页开始按钮上方分段控件：麦克风 / Xbox 串流（默认麦克风，记住上次选择）。
    private func audioSourceControl(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("音频源", selection: $settings.audioInputChoice) {
                    ForEach(AudioInputChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: compact ? .infinity : 300)
                if isXboxStartMode {
                    Text("实验性")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(VicePalette.sunsetOrange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(VicePalette.sunsetOrange.opacity(0.18)))
                        .overlay(Capsule().strokeBorder(
                            VicePalette.sunsetOrange.opacity(0.45), lineWidth: 1))
                }
                Spacer(minLength: 0)
            }
            Text(audioSourceHint)
                .font(.caption)
                .foregroundColor(foreground.opacity(0.68))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(viewModel.isRecognizing || viewModel.isPreparing)
    }

    /// Xbox 串流掉线提示卡：不静默回退，给重连 / 切回麦克风两个明确按钮。
    private func xboxLostBanner(size: CGSize) -> some View {
        VStack {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundColor(VicePalette.sunsetOrange)
                    Text("Xbox 串流已断开")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(foreground)
                    Spacer(minLength: 0)
                }
                if !viewModel.xboxStreamLostDetail.isEmpty {
                    Text(viewModel.xboxStreamLostDetail)
                        .font(.caption)
                        .foregroundColor(foreground.opacity(0.72))
                        .lineLimit(2)
                }
                Text("识别已暂停，不会自动切回麦克风。请选择：")
                    .font(.caption)
                    .foregroundColor(foreground.opacity(0.72))
                HStack(spacing: 10) {
                    Button {
                        viewModel.reconnectXboxAfterLoss()
                    } label: {
                        Label("重连 Xbox", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(startButtonGradient))
                    }
                    .buttonStyle(.plain)
                    Button {
                        settings.audioInputChoice = .microphone
                        viewModel.switchToMicrophoneAfterLoss()
                    } label: {
                        Label("切回麦克风", systemImage: "mic.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(foreground)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(chipFill)
                                .overlay(Capsule().strokeBorder(chipStroke, lineWidth: 1)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .frame(maxWidth: min(420, max(260, size.width - (isPhone ? windowInsets.left + windowInsets.right + 32 : 48))), alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                        .fill(Color.black.opacity(0.28)))
                    .overlay(RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                        .strokeBorder(VicePalette.sunsetOrange.opacity(0.55), lineWidth: 1)))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
            Spacer()
        }
        .padding(.top, systemTopInset + (isPhone ? 58 : 70))
        .padding(.leading, (isPhone ? 16 : 24) + (isPhone ? windowInsets.left : 0))
        .padding(.trailing, (isPhone ? 16 : 24) + (isPhone ? windowInsets.right : 0))
    }

    private func startButton(compact: Bool, expanded: Bool = false) -> some View {
        Button {
            handleStartAction()
        } label: {
            Label(startButtonTitle,
                  systemImage: startButtonIcon)
                .font(compact ? .subheadline.bold() : .headline.bold())
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, compact ? 16 : 26)
                .padding(.vertical, compact ? 11 : 13)
                .frame(maxWidth: expanded ? .infinity : nil)
                .background(
                    RoundedRectangle(cornerRadius: ViceRadius.control, style: .continuous)
                        // 开始态渐变接主题色（7，浅底加深保对比）；
                        // 停止态保留红→橙警示渐变。
                        .fill(viewModel.isRecognizing
                              ? AnyShapeStyle(LinearGradient(
                                    colors: [Color.red, VicePalette.sunsetOrange],
                                    startPoint: .leading, endPoint: .trailing))
                              : AnyShapeStyle(startButtonGradient))
                        .overlay(
                            RoundedRectangle(cornerRadius: ViceRadius.control,
                                             style: .continuous)
                                .strokeBorder(foreground.opacity(0.28),
                                              lineWidth: 1)))
        }
        .buttonStyle(.plain)
    }

    private var levelMeterRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: viewModel.isUsingXboxAudio ? "waveform" : "mic.fill")
                    .foregroundColor(viewModel.isRecognizing ? accentOnBackground : .secondary)
                Text(viewModel.isUsingXboxAudio ? "Xbox 串流电平"
                     : (viewModel.isRecognizing ? "麦克风电平" : "未采集"))
                    .font(.footnote.weight(.medium))
                Text("\(Int(viewModel.inputLevel * 100))%")
                    .font(.footnote.monospacedDigit())
            }
            .foregroundColor(foreground.opacity(0.9))
            SegmentedLevelMeter(level: Double(viewModel.inputLevel), height: 10)
                .frame(maxWidth: 180)
        }
    }

    private func fontSliderRow(compact: Bool, width: CGFloat? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "textformat.size.smaller")
                .foregroundColor(foregroundDim)
            Slider(value: $settings.fontSize, in: AppSettings.fontSizeRange, step: 1)
                // 滑杆接主题色（7），浅底用压暗色保轨道对比。
                .tint(accentOnBackground)
                // 0.2.5：横屏菜单给固定宽度（width），不再无限拉伸挤出面板右边缘。
                .frame(width: width ?? (compact ? nil : 220))
                .frame(maxWidth: width == nil && compact ? .infinity : nil)
            Image(systemName: "textformat.size.larger")
                .foregroundColor(foregroundDim)
            Text("\(Int(settings.fontSize))")
                .font(.subheadline.monospacedDigit())
                .foregroundColor(foreground)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private func appearancePicker(width: CGFloat) -> some View {
        Picker("深浅色", selection: $settings.appearance) {
            ForEach(AppearanceMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        // 分段选中态接主题色（7），浅底用压暗色。
        .tint(accentOnBackground)
        .frame(width: width)
    }

    /// 色板勾色按色板亮度深浅选（13）：亮色板（青/橙）深勾、
    /// 深色板（粉/紫）白勾，避免白勾在亮色上看不清。
    private func swatchCheckmarkColor(for theme: AccentTheme) -> Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(theme.color).getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance > 0.55
            ? Color(red: 0.08, green: 0.08, blue: 0.10) : .white
    }

    private func themeCircles(diameter: CGFloat) -> some View {
        HStack(spacing: 10) {
            ForEach(AccentTheme.allCases) { theme in
                Button {
                    settings.accentTheme = theme
                } label: {
                    Circle()
                        .fill(theme.color)
                        .frame(width: diameter, height: diameter)
                        // 选中态（7）：前景色粗描边（与色板本身拉开，
                        // 浅/深底都可见）+ 微放大 + 压暗主题色投影。
                        .overlay(
                            Circle().strokeBorder(
                                foreground.opacity(
                                    settings.accentTheme == theme ? 0.95 : 0.3),
                                lineWidth: settings.accentTheme == theme
                                    ? 2.5 : 1))
                        .overlay {
                            if settings.accentTheme == theme {
                                Image(systemName: "checkmark")
                                    .font(.caption.bold())
                                    .foregroundColor(
                                        swatchCheckmarkColor(for: theme))
                            }
                        }
                        .scaleEffect(settings.accentTheme == theme
                                     ? 1.08 : 1)
                        .shadow(
                            color: settings.accentTheme == theme
                                ? ViceColorContrast.darkened(theme.color,
                                           maxLuminance: 0.14)
                                    .opacity(0.45)
                                : .clear,
                            radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("主题色 \(theme.displayName)")
            }
        }
    }

    private func menuLink<Destination: View>(
        icon: String, label: String, @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(label).font(.caption.weight(.semibold))
            }
            .foregroundColor(foreground)
            .frame(width: MainMenuSpec.linkItemWidth, height: MainMenuSpec.linkHeight)
            .background(
                RoundedRectangle(cornerRadius: ViceRadius.control, style: .continuous)
                    .fill(chipFill)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var matchMetaRow: some View {
        HStack(spacing: 16) {
            if let match = viewModel.currentMatch {
                Label("位置 \(Self.formatTime(match.offsetSeconds))", systemImage: "timer")
                if let votes = match.votes {
                    Label("票数 \(votes)", systemImage: "hand.thumbsup")
                }
                Label(
                    "置信度 \(Int(min(max(match.confidence, 0), 1) * 100))%",
                    systemImage: "waveform"
                )
            } else {
                Label("暂无匹配", systemImage: "waveform.slash")
            }
            Label(
                viewModel.subtitleDatabaseReady ? "字幕库已加载" : "演示字幕（资源包未下载）",
                systemImage: viewModel.subtitleDatabaseReady ? "books.vertical.fill" : "book"
            )
            .foregroundColor(viewModel.subtitleDatabaseReady
                             ? (isLightBackground
                                ? Color(red: 0.05, green: 0.45, blue: 0.25)
                                : VicePalette.palmGreen)
                             : foregroundDim)
        }
        .font(.footnote.weight(.medium).monospacedDigit())
        .foregroundColor(foreground.opacity(0.85))
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 背景（Equatable：电平刷新不重绘渐变）

private struct ImmersiveBackgroundView: View, Equatable {
    let colors: [Color]
    let focusMode: Bool
    /// 浅底轻压黑 0.08（6）收一点刺眼、保深字对比度；
    /// 深底压黑 0.16 加深，白字更稳。
    let isLight: Bool

    /// 0.1.25 抖动颗粒贴图（160×160 平铺）：打散深色大渐变的 8-bit 量化台阶。
    private static let ditherImage: UIImage? = {
        guard let path = Bundle.main.path(forResource: "bg-dither", ofType: "png") else {
            return nil
        }
        return UIImage(contentsOfFile: path)
    }()

    var body: some View {
        ZStack {
            LinearGradient(colors: colors,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if !focusMode {
                Color.black.opacity(isLight ? 0.08 : 0.16)
                // 左上高光（0.1.13）：原来锚在 .topLeading，实测截图左上格比右上亮
                // 约 56%，第一眼被拉向左上；改为屏幕居中，左右亮度对称。
                // 0.1.25：深底警用页出现椭圆「色块分隔」＝径向高光在 8bit 屏上的
                // 等亮度环带；降一点高光强度并放缓半径，削弱台阶。
                RadialGradient(
                    colors: [Color.white.opacity(isLight ? 0.18 : 0.10), .clear],
                    center: .center, startRadius: 0, endRadius: 720)
                // 0.1.25：叠一层细颗粒 overlay 抖动（中灰噪声），把台阶边缘打散成
                // 不可见颗粒，不改变整体明暗（浅底减半）。
                if let dither = Self.ditherImage {
                    Image(uiImage: dither)
                        .resizable(resizingMode: .tile)
                        .opacity(isLight ? 0.22 : 0.42)
                        .blendMode(.overlay)
                        .allowsHitTesting(false)
                }
            }
        }
        .compositingGroup()
    }
}

// MARK: - 字幕面板（Equatable + 平滑滚动）

/// 前/当前/后三行字幕。行切换用弹簧上移+渐隐，
/// 前后行预留最小高度避免布局跳动；内容不变时父视图刷新不重绘本面板。
/// 当前句在滚动视口里的中轴位置（0.1.24 手动滑回当前句时自动恢复跟随用）。
private struct CurrentRowMidYKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next != .greatestFiniteMagnitude { value = next }
    }
}

private struct SubtitlePanelView: View, Equatable {
    let currentLine: SubtitleLine?
    /// 当前句之前的歌词（0.1.23 歌词流）：音乐取同轨前句、电台取跨轨历史、警用取历史。
    let pastLines: [SubtitleLine]
    /// 同轨后续可预览的歌词（警用为空）。
    let upcomingLines: [SubtitleLine]
    /// 警用模式（0.1.17）：下一句不可预知，只展示历史；滚动区样式与民用一致。
    let policeMode: Bool
    let fontSize: Double
    let languageMode: SubtitleLanguageMode
    let focusMode: Bool
    let centered: Bool
    let isRecognizing: Bool
    /// 空态波形电平（10）；有当前行时父视图恒传 0 保 Equatable。
    let inputLevel: Float
    let compactHeight: Bool
    /// 0.2.3（真机反馈第 5 条 b）：iPhone 横屏歌词流用 3 槽视口，保留上一句 / 当前句 / 下一句上下文与淡入淡出。
    let narrowLyric: Bool
    /// 正文色（浅底深字/深底白字，由父视图按背景底色算好）。
    let foreground: Color
    let isLightBackground: Bool
    /// 语音间歇：当前句保持显示但弱化，不弹检测字样。
    let isGap: Bool
    /// 前奏等待页歌曲信息（0.1.23）：歌名 + 艺人（曲名「歌名 — 艺人」拆分）。
    let preludeTitle: String?
    let preludeArtist: String?
    /// 0.2.0(8) 无歌词器乐：同时显示电台名（「电台 + 曲名」）。
    let preludeStation: String?
    /// 0.1.25 聆听态标记：当前歌曲整轨无歌词（纯音乐/无词人声）。
    let instrumentalTrack: Bool
    /// 0.1.25 前奏倒计时：距首句歌词开始剩余秒数（向上取整；无则 nil）。
    let preludeCountdown: Int?

    /// 歌词流是否跟随当前句（用户上滑翻看后置 false，新句到达不强拉）。
    @State private var historyPinned = true
    /// 非跟随期间有新的当前句到达（右下角按钮改文案提示）。
    @State private var historyHasUnread = false
    /// 0.1.24 浏览历史 8s 无操作自动平滑回当前句。
    @State private var autoReturnWorkItem: DispatchWorkItem?

    /// 显式 Equatable：含 @State，合成不再可用；@State 两项不参与比较。
    static func == (lhs: SubtitlePanelView, rhs: SubtitlePanelView) -> Bool {
        lhs.currentLine == rhs.currentLine
            && lhs.pastLines == rhs.pastLines
            && lhs.upcomingLines == rhs.upcomingLines
            && lhs.policeMode == rhs.policeMode
            && lhs.fontSize == rhs.fontSize
            && lhs.languageMode == rhs.languageMode
            && lhs.focusMode == rhs.focusMode
            && lhs.centered == rhs.centered
            && lhs.isRecognizing == rhs.isRecognizing
            && lhs.inputLevel == rhs.inputLevel
            && lhs.compactHeight == rhs.compactHeight
            && lhs.narrowLyric == rhs.narrowLyric
            && lhs.foreground == rhs.foreground
            && lhs.isLightBackground == rhs.isLightBackground
            && lhs.isGap == rhs.isGap
            && lhs.preludeTitle == rhs.preludeTitle
            && lhs.preludeArtist == rhs.preludeArtist
            && lhs.preludeStation == rhs.preludeStation
            && lhs.instrumentalTrack == rhs.instrumentalTrack
            && lhs.preludeCountdown == rhs.preludeCountdown
    }

    private var alignment: HorizontalAlignment { centered ? .center : .leading }

    /// 0.2.4 大字号自适应：当前句最多行数与缩放下限随字号收紧，
    /// 避免 44+ 号时整句占满视口、相邻句被挤出画面。
    private var zhCurrentLineLimit: Int {
        fontSize >= 54 ? 2 : (fontSize >= 44 ? 3 : 4)
    }

    private var enCurrentLineLimit: Int {
        languageMode == .bilingual ? (fontSize >= 54 ? 1 : 2) : 4
    }

    private var currentLineScaleFloor: CGFloat {
        fontSize >= 54 ? 0.60 : (fontSize >= 44 ? 0.70 : 0.8)
    }

    /// 前后槽固定高度防跳、防裁切（4/18）：双语=中文一行+英文一行，
    /// 单语=该语言一行；槽高按此留足。
    private var sideSlotHeight: CGFloat {
        switch languageMode {
        case .bilingual: return CGFloat(fontSize * 2.05 + 8)
        case .chineseOnly: return CGFloat(fontSize * 1.20 + 4)
        case .englishOnly: return CGFloat(fontSize * 0.90 + 4)
        }
    }

    /// 歌词视口高度（0.1.24 加高）：上下各能露出约两句相邻歌词，
    /// 切换时上滑距离与淡入淡出层次更清楚。
    private var lyricHeight: CGFloat {
        narrowLyric ? sideSlotHeight * 3 + 16 : sideSlotHeight * 5 + 24
    }

    /// 当前句锚点（0.1.24）：整块中心略高于视口中线（42%），
    /// 给中文 2 行 + 英文 2 行的当前句留足下方空间，英文行不进底部淡出带。
    private let lyricAnchor = UnitPoint(x: 0.5, y: 0.42)

    /// 歌词流行模型：带当前态与距当前句的距离（决定缩放/透明度/模糊梯度）。
    private struct LyricRow: Identifiable {
        let id: Int64
        let line: SubtitleLine
        let isCurrent: Bool
        let distance: Int
    }

    /// 纯音乐占位文本（0.1.24）：上游整轨把「纯音乐，请欣赏」铺成多条 cue，
    /// 渲染层把非当前句的占位行合并掉，只留一条；其余歌词不受影响。
    private static let placeholderText = "纯音乐，请欣赏"

    private var lyricRows: [LyricRow] {
        var items = pastLines
        if let currentLine { items.append(currentLine) }
        if !policeMode { items.append(contentsOf: upcomingLines) }
        items = items.filter {
            $0.id == currentLine?.id || $0.textZH != Self.placeholderText
        }
        let curIdx = items.firstIndex(where: { $0.id == currentLine?.id }) ?? 0
        return items.enumerated().map { idx, line in
            LyricRow(id: line.id, line: line,
                     isCurrent: idx == curIdx, distance: abs(idx - curIdx))
        }
    }

    var body: some View {
        VStack(alignment: alignment, spacing: compactHeight ? 14 : 20) {
            if let currentLine, !focusMode, !compactHeight {
                // 0.1.23 音乐播放器式歌词流；0.1.24 加高视口、锚点上移、行高解耦。
                lyricScrollView
                    .frame(height: lyricHeight)
            } else if let currentLine {
                // 专注模式/小高度窗口：只显示当前句，保完整不裁切。
                // 0.2.5（真机反馈 2）：专注模式间奏时原先整句压到 0.5，灰得比左上角白字暗；
                // 提亮到 0.86（普通模式保持 0.5 的弱化层次）。
                subtitleText(for: currentLine, isCurrent: true)
                    .opacity(isGap ? (focusMode ? 0.86 : 0.5) : 1)
                    .animation(.easeInOut(duration: 0.35), value: isGap)
                    .id(currentLine.id)
                    .transition(.opacity)
            } else {
                waitingView
            }
            // 0.1.25 间奏标记：当前句保留但弱化时说明「歌词暂歇」，不再像卡住。
            if isRecognizing, currentLine != nil, isGap {
                HStack(spacing: 5) {
                    Image(systemName: "waveform")
                    Text("间奏中 · 歌词暂歇")
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(foreground.opacity(0.62))
                .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                .transition(.opacity)
            }
        }
        // 字幕列限宽 660（3）：大屏行长不拉满，阅读视线不横扫。
        .frame(maxWidth: 660,
               alignment: centered ? .center : .leading)
        .animation(.easeInOut(duration: 0.3), value: fontSize)
        .onChange(of: currentLine?.id) { newID in
            // 切新轨/前奏清空当前句时复位跟随态。
            if newID == nil {
                historyPinned = true
                historyHasUnread = false
            }
        }
    }

    /// 统一歌词滚动区（0.1.23 重做，0.1.24 调整视口/锚点/跟随回弹）。
    /// 默认跟随当前句；用户拖动即暂停，右下角给「回到当前」按钮；
    /// 松手 8s 无操作自动平滑滚回；手动滑回当前句附近也恢复跟随。
    private var lyricScrollView: some View {
        let rows = lyricRows
        let currentID = currentLine?.id
        return ZStack(alignment: .topTrailing) {
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: alignment, spacing: 16) {
                            ForEach(rows) { row in
                                subtitleText(for: row.line,
                                             isCurrent: row.isCurrent,
                                             distance: row.distance)
                                    .background(
                                        GeometryReader { g in
                                            Color.clear.preference(
                                                key: CurrentRowMidYKey.self,
                                                value: row.isCurrent
                                                    ? g.frame(in: .named("lyricScroll")).midY
                                                    : .greatestFiniteMagnitude)
                                        }
                                    )
                                    .id(row.id)
                                    // 仅对非布局属性（缩放/透明/模糊）做插值，
                                    // 行高即时落定，scrollTo 目标不再漂移。
                                    .animation(.easeInOut(duration: 0.42),
                                               value: currentID)
                            }
                        }
                        .frame(maxWidth: .infinity,
                               alignment: centered ? .center : .leading)
                        // 首尾各留半屏，首句/末句也能滚到视口中心区。
                        .padding(.vertical, lyricHeight * 0.5)
                        .padding(.trailing, 6)
                    }
                    .coordinateSpace(name: "lyricScroll")
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { _ in
                                autoReturnWorkItem?.cancel()
                                autoReturnWorkItem = nil
                                if historyPinned { historyPinned = false }
                            }
                            .onEnded { _ in
                                scheduleAutoReturn(proxy: proxy)
                            }
                    )
                    .onPreferenceChange(CurrentRowMidYKey.self) { midY in
                        // 0.1.24：手动滑到当前句附近（视口锚点 ±26pt）恢复跟随。
                        guard !historyPinned, midY != .greatestFiniteMagnitude else { return }
                        if abs(midY - lyricHeight * lyricAnchor.y) < 26 {
                            autoReturnWorkItem?.cancel()
                            autoReturnWorkItem = nil
                            historyPinned = true
                            historyHasUnread = false
                        }
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.10),
                                .init(color: .black, location: 0.90),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top, endPoint: .bottom))
                    .onAppear {
                        // 等一帧布局完成再定位，避免首次进入贴错位置。
                        DispatchQueue.main.async {
                            if let currentID {
                                proxy.scrollTo(currentID, anchor: lyricAnchor)
                            }
                        }
                    }
                    .onChange(of: currentID) { newID in
                        if historyPinned {
                            guard let newID else { return }
                            // 延后到下一次布局后再滚，目标行高已落定，停位准确。
                            DispatchQueue.main.async {
                                withAnimation(.spring(response: 0.60,
                                                      dampingFraction: 0.86)) {
                                    proxy.scrollTo(newID, anchor: lyricAnchor)
                                }
                            }
                        } else if !historyHasUnread {
                            historyHasUnread = true
                        }
                    }
                    .onChange(of: currentLine?.contentID) { _ in
                        // 0.1.24：换轨只在跟随状态下立即定位；浏览历史中换轨
                        // 不强拉，只把右下按钮改为「有新播报 · 回到当前」。
                        if historyPinned {
                            historyHasUnread = false
                            DispatchQueue.main.async {
                                if let currentID {
                                    proxy.scrollTo(currentID, anchor: lyricAnchor)
                                }
                            }
                        } else if !historyHasUnread {
                            historyHasUnread = true
                        }
                    }
                    if !historyPinned {
                        Button {
                            autoReturnWorkItem?.cancel()
                            autoReturnWorkItem = nil
                            historyPinned = true
                            historyHasUnread = false
                            if let currentID {
                                withAnimation(.spring(response: 0.55,
                                                      dampingFraction: 0.88)) {
                                    proxy.scrollTo(currentID, anchor: lyricAnchor)
                                }
                            }
                        } label: {
                            Text(historyHasUnread ? "有新播报 · 回到当前" : "回到当前")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(foreground.opacity(0.9))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(
                                    (isLightBackground ? Color.white : Color.black)
                                        .opacity(0.42)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        // 离开警用 / 列表清空时复位跟随态。
        .onChange(of: policeMode) { mode in
            if !mode {
                historyPinned = true
                historyHasUnread = false
            }
        }
        .onChange(of: pastLines.isEmpty) { empty in
            if empty {
                historyPinned = true
                historyHasUnread = false
            }
        }
        .onDisappear {
            autoReturnWorkItem?.cancel()
            autoReturnWorkItem = nil
        }
    }

    /// 0.1.24：浏览历史松手后 8s 无操作，自动平滑滚回当前句并恢复跟随。
    private func scheduleAutoReturn(proxy: ScrollViewProxy) {
        autoReturnWorkItem?.cancel()
        let anchor = lyricAnchor
        // 0.2.2（P3）：8 秒后滚动时取「当时」当前句，不再滚回松手那一刻的旧句。
        let item = DispatchWorkItem { [self] in
            guard !historyPinned else { return }
            withAnimation(.spring(response: 0.60, dampingFraction: 0.88)) {
                if let id = currentLine?.id { proxy.scrollTo(id, anchor: anchor) }
            }
            historyPinned = true
            historyHasUnread = false
        }
        autoReturnWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: item)
    }

    /// 前奏/等待首句视图（0.1.23）：识别到歌曲但首句未到时，像音乐播放器那样
    /// 显示歌名与艺人（词曲作者库里无数据），下方保留弱化的聆听提示。
    @ViewBuilder
    private var waitingView: some View {
        let showTitle = isRecognizing && (preludeTitle?.isEmpty == false)
        // 0.1.25 聆听态：纯音乐/无词人声 → 明确标记暂无歌词；前奏 → 显示距首句倒计时。
        let showCountdown = isRecognizing && !instrumentalTrack
            && (preludeCountdown ?? 0) > 0
        VStack(alignment: alignment, spacing: 12) {
            if let art = UIImage(named: "idle-gta6-logo") {
                // 0.2.0(7)：空态与待机页共用 GTA VI 官方主视觉，不再用耳朵/radio 图标。
                Image(uiImage: art)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: compactHeight ? 140 : 210,
                           maxHeight: compactHeight ? 78 : 120)
                    .shadow(color: Color(red: 0.86, green: 0.30, blue: 0.72).opacity(0.35),
                            radius: 20)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: isRecognizing
                      ? (instrumentalTrack ? "music.note" : (showCountdown ? "hourglass" : "ear"))
                      : "radio")
                    .font(.system(size: compactHeight ? 32 : 44, weight: .light))
                    .foregroundColor(foreground.opacity(0.9))
            }
            if isRecognizing {
                inputWaveform
            }
            if showTitle, let title = preludeTitle {
                VStack(alignment: alignment, spacing: 8) {
                    if instrumentalTrack, let station = preludeStation, !station.isEmpty {
                        Text(station)
                            .font(.system(size: fontSize * 0.50, weight: .bold))
                            .tracking(0.6)
                            .foregroundColor(foreground.opacity(0.86))
                            .multilineTextAlignment(centered ? .center : .leading)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Text(title)
                        .font(.system(size: fontSize * 0.95, weight: .bold))
                        .foregroundColor(foreground)
                        .multilineTextAlignment(centered ? .center : .leading)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    if let artist = preludeArtist, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: fontSize * 0.52, weight: .medium))
                            .foregroundColor(foreground.opacity(0.78))
                            .multilineTextAlignment(centered ? .center : .leading)
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            if isRecognizing, instrumentalTrack {
                Text("纯音乐 / 无词人声 · 暂无歌词")
                    .font(.system(size: fontSize * (showTitle ? 0.66 : 0.82), weight: .bold))
                    .foregroundColor(foreground)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                Text(showTitle ? "本曲无歌词，正在播放纯音乐" : "已识别到歌曲，本曲没有可显示的歌词，请欣赏")
                    .font(.subheadline)
                    .foregroundColor(foreground.opacity(0.70))
                    .multilineTextAlignment(centered ? .center : .leading)
            } else if isRecognizing, showCountdown, let seconds = preludeCountdown {
                Text("前奏中 · 约 \(seconds) 秒后开始歌词")
                    .font(.system(size: fontSize * (showTitle ? 0.52 : 0.72), weight: .semibold))
                    .foregroundColor(foreground.opacity(0.82))
                    .monospacedDigit()
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            } else if isRecognizing {
                Text("正在聆听外放声音…")
                    .font(showTitle ? .subheadline.weight(.medium)
                          : .system(size: fontSize * 0.9, weight: .bold))
                    .foregroundColor(showTitle ? foreground.opacity(0.68) : foreground)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                if !showTitle {
                    Text("把设备放在电视/音箱旁，电台、歌词与对讲字幕将在这里双语显示")
                        .font(.subheadline)
                        .foregroundColor(foreground.opacity(0.78))
                        .multilineTextAlignment(centered ? .center : .leading)
                }
            } else {
                Text("点按下方按钮开始识别")
                    .font(.system(size: fontSize * 0.9, weight: .bold))
                    .foregroundColor(foreground)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                Text("把设备放在电视/音箱旁，电台、歌词与对讲字幕将在这里双语显示")
                    .font(.subheadline)
                    .foregroundColor(foreground.opacity(0.78))
                    .multilineTextAlignment(centered ? .center : .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        .transition(.opacity)
    }

    /// 空态耳朵下 5 根电平波形（10）：高度随 inputLevel，
    /// 中间最高向两侧递减；容器定高，电平变化不推挤下方文字。
    private var inputWaveform: some View {
        let level = min(max(Double(inputLevel), 0), 1)
        let multipliers: [Double] = [0.45, 0.75, 1.0, 0.75, 0.45]
        return HStack(alignment: .center, spacing: 6) {
            ForEach(0..<5, id: \.self) { index in
                Capsule()
                    .fill(foreground.opacity(0.45 + 0.45 * level))
                    .frame(width: 5,
                           height: CGFloat(4 + 24 * level * multipliers[index]))
            }
        }
        .frame(height: 32)
        .animation(.easeOut(duration: 0.15), value: inputLevel)
        .accessibilityHidden(true)
    }

    /// 单行歌词（0.1.24 调整）：字号固定为基准，上下句改用 scaleEffect
    /// 做视觉缩放（不改变布局高度，滚动停位稳定）；透明度/轻微模糊梯度保留；
    /// 上滑时整行随弹簧滚上去，不再“原地突然变小变淡”。
    @ViewBuilder
    private func subtitleText(for line: SubtitleLine, isCurrent: Bool,
                              distance: Int = 0) -> some View {
        let d = isCurrent ? 0 : max(1, distance)
        // 相邻句 0.86 倍，越远越小，最小 0.76（只缩放视觉，不改字号/行高）。
        let scale: Double = isCurrent ? 1.0 : max(0.76, 0.86 - Double(d - 1) * 0.025)
        // 相邻句 0.62 透明，越远越淡，最小 0.26；当前句满亮。
        let rowOpacity: Double = isCurrent ? 1.0 : max(0.26, 0.62 - Double(d - 1) * 0.10)
        let blurRadius: CGFloat = d <= 1 ? 0 : min(1.6, CGFloat(d - 1) * 0.55)
        // 上下句配合固定槽高：各语言模式统一限 1 行。
        let sideLineLimit = 1
        let textAlignment: TextAlignment = centered ? .center : .leading
        VStack(alignment: alignment, spacing: isCurrent ? 8 : 4) {
            if languageMode != .englishOnly, !line.textZH.isEmpty {
                Text(line.textZH)
                    .font(.system(size: fontSize * 1.10,
                                  weight: isCurrent ? .bold : .regular))
                    // 当前行最多 4 行、放不下缩到 0.8（5）；0.2.4 大字号收紧行数与下限。
                    .lineLimit(isCurrent ? zhCurrentLineLimit : sideLineLimit)
                    .minimumScaleFactor(isCurrent ? currentLineScaleFloor : 1)
                    .lineSpacing(fontSize * 0.20)
                    .multilineTextAlignment(textAlignment)
                    .foregroundColor(foreground)
                    .shadow(color: (isLightBackground ? Color.white : Color.black)
                        .opacity(isCurrent ? 0.25 : 0), radius: 3, y: 1)
            }
            if languageMode != .chineseOnly, !line.textEN.isEmpty {
                Text(line.textEN)
                    .font(.system(size: fontSize * 0.82,
                                  weight: isCurrent ? .semibold : .regular,
                                  design: .rounded))
                    // 双语当前行英文限 2 行（22），纯英文仍 4 行；
                    // 0.2.4 大字号收紧行数/缩放下限；上下句统一 1 行（18）。
                    .lineLimit(isCurrent ? enCurrentLineLimit : sideLineLimit)
                    .minimumScaleFactor(isCurrent ? currentLineScaleFloor : 1)
                    .lineSpacing(fontSize * 0.16)
                    .multilineTextAlignment(textAlignment)
                    // 0.2.5：专注模式中英文歌词一起提亮（英文行 0.88 → 0.96），与左上角白字同亮度级别。
                    .foregroundColor(foreground.opacity(
                        isCurrent ? (focusMode ? 0.96 : 0.88) : 0.8))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        .scaleEffect(scale, anchor: centered ? .center : .leading)
        .opacity(rowOpacity)
        .blur(radius: blurRadius)
    }
}


struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environmentObject(AppSettings())
            .environmentObject(SubtitleViewModel())
            .environmentObject(ResourcePackManager())
            .preferredColorScheme(.dark)
            .previewInterfaceOrientation(.landscapeLeft)
    }
}
