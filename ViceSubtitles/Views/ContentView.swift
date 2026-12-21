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
    @State private var centeredLayout = false
    @State private var focusMode = false
    @State private var showOnboarding = false

    /// 窗口尺寸分档（分屏/侧拉/旋转自适应，借鉴 ViceFrequency 0.3.4）：
    /// compact=侧拉小窗或三分屏，medium=半屏，regular=全屏/大半屏。
    private enum WindowClass { case compact, medium, regular }

    private func windowClass(for size: CGSize) -> WindowClass {
        if size.width < 560 { return .compact }
        if size.width < 820 { return .medium }
        return .regular
    }

    /// 字号随窗口缩放（不改用户设置，放大后自动恢复阅读偏好）。
    private func effectiveFontSize(for size: CGSize) -> Double {
        var scale: Double
        switch windowClass(for: size) {
        case .compact: scale = 0.72
        case .medium: scale = 0.86
        case .regular: scale = 1.0
        }
        if size.height < 500 { scale *= 0.9 }
        return max(16, settings.fontSize * scale)
    }

    private var stationTheme: StationTheme {
        // 主题色/logo 按英文原名匹配（中文译名匹配不到 logo 关键词）。
        StationTheme.make(
            stationName: viewModel.stationNameEN ?? viewModel.stationName,
            library: viewModel.libraryKind,
            policeLogoAsset: viewModel.policeAgency.logoAsset)
    }

    private var isLocked: Bool {
        viewModel.lastDiagnostic?.isLocked ?? (viewModel.currentMatch != nil)
    }

    /// 电台/节目显示名：台内节目拼所属电台（卸妆 · 婀娜多“资”），
    /// 点播节目与普通电台原样。主题/logo 仍按节目英文名匹配父台标。
    private var displayStationZH: String? {
        StationNames.displaySplit(
            english: viewModel.stationNameEN,
            chinese: viewModel.stationNameZH).zh
    }

    private var displayStationEN: String? {
        StationNames.displaySplit(
            english: viewModel.stationNameEN,
            chinese: viewModel.stationNameZH).en
    }

    /// 当前背景是否浅底（方案 2 图标底色含白/黄/橙）：决定正文深浅字。
    private var isLightBackground: Bool {
        if focusMode { return false }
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
    /// 浅底上青色太淡，强调色改深青保证可读。
    private var accentOnBackground: Color {
        isLightBackground
            ? Color(red: 0.0, green: 0.42, blue: 0.52)
            : VicePalette.bayCyan
    }

    /// 异常/提示文案：正常状态（未开始/识别中/已停止）只显示右上角
    /// 小圆点不带文字；筛选提示、权限/引擎错误才显示文字胶囊。
    private var statusNotice: String? {
        let text = viewModel.statusText
        let normal = ["未开始", "已停止", "识别中"]
        if normal.contains(text) || text.hasPrefix("演示识别中") {
            return nil
        }
        return text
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
                // 窄窗（侧拉/三分屏）即使横向也走上下堆叠，避免左右栏挤裁切。
                let useSplitLayout = isLandscape && size.width >= 760
                ZStack {
                    immersiveBackground
                    Group {
                        if useSplitLayout {
                            landscapeLayout(size: size)
                        } else {
                            portraitLayout(size: size)
                        }
                    }
                    .padding(.horizontal, windowClass(for: size) == .compact ? 18 : 36)
                    .padding(.top, windowClass(for: size) == .compact ? 64 : 72)
                    .padding(.bottom, menuVisible ? (windowClass(for: size) == .compact ? 24 : 36) : 36)
                    .frame(width: size.width, height: size.height)
                    .animation(.easeInOut(duration: 0.3), value: windowClass(for: size) == .compact)
                    .animation(.easeInOut(duration: 0.3), value: useSplitLayout)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            // 专注模式点按任意处退出复原（V4 修退不出）。
                            if focusMode {
                                focusMode = false
                            } else {
                                menuToggled.toggle()
                            }
                        }
                    }

                    if menuVisible {
                        VStack {
                            Spacer()
                            let menuHeight = min(size.height * 0.58,
                                                 size.width < 760 ? 424 : 262)
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    secondaryMenu(size: size)
                                }
                                .frame(minHeight: menuHeight, alignment: .bottom)
                            }
                            .frame(height: menuHeight)
                        }
                        .padding(.horizontal, windowClass(for: size) == .compact ? 12 : 20)
                        .padding(.bottom, windowClass(for: size) == .compact ? 12 : 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    topChrome(size: size)
                    // 小窗菜单已含开始按钮，右下胶囊让位避免重叠裁切。
                    if !(menuVisible && windowClass(for: size) == .compact) {
                        bottomRightControl(size: size)
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .ignoresSafeArea(.all)
            .navigationBarHidden(true)
            .onChange(of: resourcePackManager.basePackState) { state in
                if state == .ready || state == .notDownloaded {
                    viewModel.reloadSubtitleStore()
                }
            }
            .onAppear {
                if !settings.hasSeenOnboarding {
                    showOnboarding = true
                }
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView()
            }
            .onChange(of: viewModel.isRecognizing) { recognizing in
                // 开始识别自动收起菜单，停止后菜单常显。
                if recognizing {
                    withAnimation(.easeInOut(duration: 0.25)) { menuToggled = false }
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
            return [stationTheme.primary, stationTheme.secondary]
        case .preset:
            return settings.backgroundPreset.gradientColors
        case .custom:
            return [settings.customBackgroundColor,
                    settings.customBackgroundColor.opacity(0.55)]
        }
    }

    private var immersiveBackground: some View {
        ImmersiveBackgroundView(colors: backgroundColors, focusMode: focusMode,
                                isLight: isLightBackground)
            .equatable()
            .ignoresSafeArea(.all)
            .animation(.easeInOut(duration: 0.6), value: viewModel.stationNameEN)
            .animation(.easeInOut(duration: 0.4), value: focusMode)
            .animation(.easeInOut(duration: 0.4), value: settings.backgroundMode)
    }

    // MARK: - 布局

    private func landscapeLayout(size: CGSize) -> some View {
        Group {
            if centeredLayout {
                subtitlePanel(alignment: .center, size: size)
                    .frame(maxWidth: min(900, size.width - 72))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                HStack(alignment: .center, spacing: size.width < 900 ? 28 : 48) {
                    if !focusMode {
                        stationPanel(logoSize: min(230, size.width * 0.20), compact: false)
                            .frame(width: min(320, max(230, size.width * 0.30)))
                            .transition(.opacity)
                    }
                    subtitlePanel(alignment: focusMode ? .center : .leading, size: size)
                        .frame(maxWidth: .infinity,
                               alignment: focusMode ? .center : .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 顶栏与右下控制（ViceFrequency 式半透明胶囊）

    private func topChrome(size: CGSize) -> some View {
        VStack {
            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.subheadline.weight(.bold))
                    if size.width >= 560 {
                        Text("Vice Radio")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                    }
                    if centeredLayout {
                        StationBadge(theme: stationTheme,
                                     isActive: viewModel.isRecognizing,
                                     size: size.width < 560 ? 28 : 34)
                        Text(displayStationZH ?? displayStationEN ?? "")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundColor(foreground)
                .opacity(focusMode ? 0 : 0.9)
                Spacer()
                // 识别状态：右上角小圆点弱化，异常才带文字（0.1.11）。
                if let notice = statusNotice {
                    HStack(spacing: 6) {
                        if viewModel.isPreparing {
                            ProgressView().controlSize(.small)
                        }
                        Text(notice)
                    }
                        .font(.caption.weight(.semibold))
                        .foregroundColor(foreground)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(
                            VicePalette.sunsetOrange.opacity(0.28)))
                        .overlay(Capsule().strokeBorder(
                            VicePalette.sunsetOrange.opacity(0.55), lineWidth: 1))
                }
                RecognitionDot(isActive: viewModel.isRecognizing,
                               isLocked: isLocked,
                               accessibilityText: viewModel.statusText)
                    .opacity(focusMode ? 0 : 1)
                HStack(spacing: 4) {
                    chromeButton(icon: centeredLayout ? "rectangle.split.2x1" : "text.aligncenter",
                                 active: centeredLayout, label: "布局切换") {
                        withAnimation(.easeInOut(duration: 0.3)) { centeredLayout.toggle() }
                    }
                    chromeButton(icon: focusMode ? "eye.slash.fill" : "eye",
                                 active: focusMode,
                                 label: focusMode ? "退出专注模式" : "专注模式") {
                        withAnimation(.easeInOut(duration: 0.3)) { focusMode.toggle() }
                    }
                    chromeButton(icon: "globe", active: false,
                                 label: "语言模式 \(settings.languageMode.displayName)") {
                        let modes = SubtitleLanguageMode.allCases
                        if let i = modes.firstIndex(of: settings.languageMode) {
                            settings.languageMode = modes[(i + 1) % modes.count]
                        }
                    }
                    NavigationLink { SettingsView() } label: {
                        Image(systemName: "gearshape")
                            .font(.body.weight(.semibold))
                            .foregroundColor(foreground)
                            .frame(width: size.width < 560 ? 38 : 44, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.ultraThinMaterial)
                    .overlay(Capsule().strokeBorder(chipStroke, lineWidth: 1)))
                // 专注模式顶栏保持可点（退出入口），不淡出。
                .opacity(1)
            }
            Spacer()
        }
        .padding(.horizontal, size.width < 560 ? 14 : 28)
        .padding(.top, 18)
    }

    private func chromeButton(icon: String, active: Bool, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundColor(active ? accentOnBackground : foreground)
                .frame(width: 40, height: 40)
                .background(Circle().fill(foreground.opacity(active ? 0.18 : 0)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func bottomRightControl(size: CGSize) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button {
                    viewModel.toggleRecognition()
                } label: {
                    Label(viewModel.isRecognizing ? "暂停" : "开始",
                          systemImage: viewModel.isRecognizing ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(foreground)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(.ultraThinMaterial)
                            .overlay(Capsule().strokeBorder(
                                chipStroke, lineWidth: 1)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(viewModel.isRecognizing ? "停止识别" : "开始识别")
                .opacity(focusMode ? 0 : 1)
                .allowsHitTesting(!focusMode)
            }
        }
        .padding(.horizontal, size.width < 560 ? 14 : 28)
        .padding(.bottom, menuVisible ? (size.width < 820 ? 302 : 238) : 26)
        .animation(.easeInOut(duration: 0.25), value: menuVisible)
    }

    private func portraitLayout(size: CGSize) -> some View {
        let compact = windowClass(for: size) == .compact || size.height < 560
        return VStack(spacing: compact ? 18 : 32) {
            if !focusMode {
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

    // MARK: - 左侧台标面板

    @ViewBuilder
    private func stationPanel(logoSize: CGFloat, compact: Bool) -> some View {
        if compact {
            // 小窗横排台标：logo 左、台名/标签右，不占字幕高度。
            HStack(alignment: .center, spacing: 14) {
                StationBadge(theme: stationTheme,
                             isActive: viewModel.isRecognizing, size: logoSize)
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
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.spring(response: 0.45, dampingFraction: 0.82),
                       value: viewModel.stationName)
        } else {
            stationPanelVertical(logoSize: logoSize)
        }
    }

    /// 主布局：图标居中，电台名在图标正下方居中（中文一行、英文一行），
    /// 标签行同轴居中（0.1.11）。
    private func stationPanelVertical(logoSize: CGFloat) -> some View {
        VStack(alignment: .center, spacing: 18) {
            StationBadge(theme: stationTheme, isActive: viewModel.isRecognizing, size: logoSize)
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
    private func tagRow(centered: Bool) -> some View {
        if viewModel.libraryKind != nil || viewModel.contentTitle != nil {
            HStack(spacing: 8) {
                if let libraryKind = viewModel.libraryKind {
                    tagChip(icon: libraryTagIcon,
                            text: libraryTagText(libraryKind))
                }
                if let title = viewModel.contentTitle, !title.isEmpty {
                    tagChip(icon: contentTagIcon, text: title)
                        .frame(maxWidth: 280)
                        .layoutPriority(-1)
                }
            }
            .frame(maxWidth: .infinity,
                   alignment: centered ? .center : .leading)
        }
    }

    private func tagChip(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
            Text(text)
                .font(.caption.weight(.bold))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundColor(foreground)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(chipFill))
        .overlay(Capsule().strokeBorder(chipStroke, lineWidth: 1))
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

    private func subtitlePanel(alignment: HorizontalAlignment, size: CGSize) -> some View {
        // Equatable 子视图：麦克风电平每 0.15s 刷新时，
        // 字幕内容没变就不重绘，滚动动画不被打断（流畅度优化）。
        SubtitlePanelView(
            previousLine: viewModel.previousLine,
            currentLine: viewModel.currentLine,
            nextLine: viewModel.nextLine,
            speaker: displaySpeaker,
            fontSize: effectiveFontSize(for: size),
            languageMode: settings.languageMode,
            focusMode: focusMode,
            centered: alignment == .center,
            isRecognizing: viewModel.isRecognizing,
            compactHeight: size.height < 560,
            foreground: foreground,
            isLightBackground: isLightBackground,
            isGap: viewModel.isSubtitleGap)
        .equatable()
    }

    // MARK: - 二级菜单

    private func secondaryMenu(size: CGSize) -> some View {
        let compact = size.width < 760
        return VStack(spacing: compact ? 12 : 14) {
            filterRow
            if compact {
                // 小窗堆叠：每行只放得下的内容，按钮不挤出屏幕。
                HStack(spacing: 10) {
                    startButton(compact: true)
                    Spacer(minLength: 0)
                    menuLink(icon: "shippingbox", label: "资源包") { ResourcePackView() }
                    menuLink(icon: "waveform.path.ecg", label: "诊断") {
                        DiagnosticsView(log: viewModel.diagnosticLog)
                    }
                    menuLink(icon: "gearshape", label: "设置") { SettingsView() }
                }
                levelMeterRow
                fontSliderRow(compact: true)
                HStack(spacing: 12) {
                    appearancePicker(width: 168)
                    Spacer(minLength: 0)
                    themeCircles(diameter: 24)
                }
                matchMetaRow
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 18) {
                    startButton(compact: false)
                    levelMeterRow
                    Spacer()
                    menuLink(icon: "shippingbox", label: "资源包") { ResourcePackView() }
                    menuLink(icon: "waveform.path.ecg", label: "诊断") {
                        DiagnosticsView(log: viewModel.diagnosticLog)
                    }
                    menuLink(icon: "gearshape", label: "设置") { SettingsView() }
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
        .padding(compact ? 14 : 18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(chipStroke, lineWidth: 1)))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
    }

    /// 识别源 + 频道筛选快捷菜单（默认全部/全部频道）。
    private var filterRow: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("识别源", selection: $settings.recognitionSource) {
                    ForEach(RecognitionSource.allCases) { source in
                        Text(source.displayName).tag(source)
                    }
                }
            } label: {
                filterChip(icon: "antenna.radiowaves.left.and.right",
                           text: settings.recognitionSource.displayName)
            }
            Menu {
                Picker("频道筛选", selection: $settings.stationFilterEN) {
                    Text("全部频道").tag(String?.none)
                    ForEach(StationNames.filterableStations, id: \.self) { station in
                        Text(StationNames.chineseName(for: station)
                             .map { "\($0)（\(station)）" } ?? station)
                            .tag(String?.some(station))
                    }
                }
            } label: {
                filterChip(
                    icon: "line.3.horizontal.decrease.circle",
                    text: settings.stationFilterEN.map {
                        StationNames.chineseName(for: $0) ?? $0
                    } ?? "全部频道")
            }
            Spacer(minLength: 0)
        }
    }

    private func filterChip(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.bold))
                .opacity(0.7)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundColor(foreground)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(chipFill)
            .overlay(Capsule().strokeBorder(
                chipStroke, lineWidth: 1)))
    }

    private func startButton(compact: Bool) -> some View {
        Button {
            viewModel.toggleRecognition()
        } label: {
            Label(viewModel.isRecognizing ? "停止识别" : "开始识别",
                  systemImage: viewModel.isRecognizing ? "stop.fill" : "mic.fill")
                .font(compact ? .subheadline.bold() : .headline.bold())
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, compact ? 16 : 26)
                .padding(.vertical, compact ? 11 : 13)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(viewModel.isRecognizing
                              ? AnyShapeStyle(LinearGradient(
                                    colors: [Color.red, VicePalette.sunsetOrange],
                                    startPoint: .leading, endPoint: .trailing))
                              : AnyShapeStyle(VicePalette.brandGradient)))
        }
        .buttonStyle(.plain)
    }

    private var levelMeterRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "mic.fill")
                    .foregroundColor(viewModel.isRecognizing ? accentOnBackground : .secondary)
                Text(viewModel.isRecognizing ? "麦克风电平" : "未采集")
                    .font(.footnote.weight(.medium))
                Text("\(Int(viewModel.inputLevel * 100))%")
                    .font(.footnote.monospacedDigit())
            }
            .foregroundColor(foreground.opacity(0.9))
            SegmentedLevelMeter(level: Double(viewModel.inputLevel), height: 10)
                .frame(maxWidth: 180)
        }
    }

    private func fontSliderRow(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "textformat.size.smaller")
                .foregroundColor(foregroundDim)
            Slider(value: $settings.fontSize, in: AppSettings.fontSizeRange, step: 1)
                .tint(settings.accentTheme.color)
                .frame(width: compact ? nil : 220)
                .frame(maxWidth: compact ? .infinity : nil)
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
        .frame(width: width)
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
                        .overlay(
                            Circle().strokeBorder(
                                foreground.opacity(
                                    settings.accentTheme == theme ? 0.95 : 0.3),
                                lineWidth: 2))
                        .overlay {
                            if settings.accentTheme == theme {
                                Image(systemName: "checkmark")
                                    .font(.caption.bold())
                                    .foregroundColor(.white)
                            }
                        }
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
            .frame(width: 62, height: 52)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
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
    /// 浅底（白/黄/橙图标底色）不压黑罩，保底色原貌与深字对比度；
    /// 深底轻压黑加深，白字更稳。
    let isLight: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: colors,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if !focusMode {
                if !isLight {
                    Color.black.opacity(0.16)
                }
                RadialGradient(
                    colors: [Color.white.opacity(isLight ? 0.20 : 0.14), .clear],
                    center: .topLeading, startRadius: 0, endRadius: 640)
            }
        }
    }
}

// MARK: - 字幕面板（Equatable + 平滑滚动）

/// 前/当前/后三行字幕。行切换用弹簧上移+渐隐，
/// 前后行预留最小高度避免布局跳动；内容不变时父视图刷新不重绘本面板。
private struct SubtitlePanelView: View, Equatable {
    let previousLine: SubtitleLine?
    let currentLine: SubtitleLine?
    let nextLine: SubtitleLine?
    let speaker: String?
    let fontSize: Double
    let languageMode: SubtitleLanguageMode
    let focusMode: Bool
    let centered: Bool
    let isRecognizing: Bool
    let compactHeight: Bool
    /// 正文色（浅底深字/深底白字，由父视图按背景底色算好）。
    let foreground: Color
    let isLightBackground: Bool
    /// 语音间歇：当前句保持显示但弱化，不弹检测字样。
    let isGap: Bool

    private var alignment: HorizontalAlignment { centered ? .center : .leading }

    var body: some View {
        VStack(alignment: alignment, spacing: compactHeight ? 14 : 24) {
            if !focusMode, let speaker, !speaker.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "person.wave.2.fill").font(.caption)
                    if let zh = SpeakerNames.chineseName(for: speaker) {
                        Text(zh).font(.subheadline.weight(.bold))
                        Text(speaker).font(.caption.weight(.semibold)).opacity(0.8)
                    } else {
                        Text(speaker).font(.subheadline.weight(.bold))
                    }
                }
                .foregroundColor(foreground)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(foreground.opacity(
                    isLightBackground ? 0.10 : 0.20)))
                .opacity(isGap ? 0.55 : 1)
                .transition(.opacity)
            }

            // 前后行在小高度窗口隐藏，保当前行完整显示不裁切。
            if !focusMode, !compactHeight {
                Group {
                    if let previousLine {
                        subtitleText(for: previousLine, isCurrent: false)
                            .id(previousLine.id)
                            .transition(.opacity)
                    } else {
                        Color.clear.frame(height: fontSize * 1.15)
                    }
                }
                .frame(minHeight: fontSize * 1.15, alignment: .bottom)
            }

            if let currentLine {
                subtitleText(for: currentLine, isCurrent: true)
                    .opacity(isGap ? 0.5 : 1)
                    .animation(.easeInOut(duration: 0.35), value: isGap)
                    .id(currentLine.id)
                    .transition(.asymmetric(
                        insertion: .offset(y: 26).combined(with: .opacity),
                        removal: .offset(y: -26).combined(with: .opacity)))
            } else {
                VStack(alignment: alignment, spacing: 12) {
                    Image(systemName: isRecognizing ? "ear" : "radio")
                        .font(.system(size: compactHeight ? 32 : 44, weight: .light))
                        .foregroundColor(foreground.opacity(0.9))
                    Text(isRecognizing ? "正在聆听外放声音…" : "点按下方按钮开始识别")
                        .font(.system(size: fontSize * 0.9, weight: .bold))
                        .foregroundColor(foreground)
                        .multilineTextAlignment(centered ? .center : .leading)
                    Text("把 iPad 放在电视/音箱旁，电台、歌词与对讲字幕将在这里双语显示")
                        .font(.subheadline)
                        .foregroundColor(foreground.opacity(0.78))
                        .multilineTextAlignment(centered ? .center : .leading)
                }
                .transition(.opacity)
            }

            if !focusMode, !compactHeight {
                Group {
                    if let nextLine {
                        subtitleText(for: nextLine, isCurrent: false)
                            .id(nextLine.id)
                            .transition(.opacity)
                    } else {
                        Color.clear.frame(height: fontSize * 1.15)
                    }
                }
                .frame(minHeight: fontSize * 1.15, alignment: .top)
            }
        }
        // 弹簧滚动：新行从下方滑入、旧行上移淡出，不硬切。
        .animation(.spring(response: 0.48, dampingFraction: 0.92),
                   value: currentLine?.id)
        .animation(.easeInOut(duration: 0.3), value: speaker)
        .animation(.easeInOut(duration: 0.3), value: fontSize)
    }

    @ViewBuilder
    private func subtitleText(for line: SubtitleLine, isCurrent: Bool) -> some View {
        let scale: Double = isCurrent ? 1.0 : 0.62
        let textAlignment: TextAlignment = centered ? .center : .leading
        VStack(alignment: alignment, spacing: isCurrent ? 8 : 4) {
            if languageMode != .englishOnly, !line.textZH.isEmpty {
                Text(line.textZH)
                    .font(.system(size: fontSize * 1.10 * scale,
                                  weight: isCurrent ? .bold : .regular))
                    .lineSpacing(fontSize * scale * 0.20)
                    .multilineTextAlignment(textAlignment)
                    .foregroundColor(foreground)
                    .shadow(color: (isLightBackground ? Color.white : Color.black)
                        .opacity(isCurrent ? 0.25 : 0), radius: 3, y: 1)
            }
            if languageMode != .chineseOnly, !line.textEN.isEmpty {
                Text(line.textEN)
                    .font(.system(size: fontSize * 0.82 * scale,
                                  weight: isCurrent ? .semibold : .regular,
                                  design: .rounded))
                    .lineSpacing(fontSize * scale * 0.16)
                    .multilineTextAlignment(textAlignment)
                    .foregroundColor(foreground.opacity(isCurrent ? 0.88 : 0.8))
            }
        }
        .opacity(isCurrent ? 1.0 : 0.42)
        .lineLimit(isCurrent ? nil : 2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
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
