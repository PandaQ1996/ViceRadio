import SwiftUI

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

    /// 未识别时菜单常显；识别中由点按切换。
    private var menuVisible: Bool {
        !focusMode && (!viewModel.isRecognizing || menuToggled)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let isLandscape = geometry.size.width > geometry.size.height
                ZStack {
                    immersiveBackground
                    Group {
                        if isLandscape {
                            landscapeLayout
                        } else {
                            portraitLayout
                        }
                    }
                    .padding(.horizontal, 44)
                    .padding(.vertical, 36)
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
                            secondaryMenu
                        }
                        .padding(20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    topChrome
                    bottomRightControl
                }
            }
            .ignoresSafeArea()
            .navigationBarHidden(true)
            .onChange(of: resourcePackManager.basePackState) { state in
                if state == .ready || state == .notDownloaded {
                    viewModel.reloadSubtitleStore()
                }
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
        ZStack {
            LinearGradient(
                colors: backgroundColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if !focusMode {
                // 压暗保证白字可读，保留主题色氛围。
                Color.black.opacity(0.28)
                RadialGradient(
                    colors: [Color.white.opacity(0.16), .clear],
                    center: .topLeading, startRadius: 0, endRadius: 640
                )
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: viewModel.stationNameEN)
        .animation(.easeInOut(duration: 0.4), value: focusMode)
        .animation(.easeInOut(duration: 0.4), value: settings.backgroundMode)
    }

    // MARK: - 布局

    private var landscapeLayout: some View {
        Group {
            if centeredLayout {
                subtitlePanel(alignment: .center)
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                HStack(alignment: .center, spacing: 48) {
                    if !focusMode {
                        stationPanel(logoSize: 230)
                            .frame(width: 320)
                            .transition(.opacity)
                    }
                    subtitlePanel(alignment: focusMode ? .center : .leading)
                        .frame(maxWidth: .infinity,
                               alignment: focusMode ? .center : .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 顶栏与右下控制（ViceFrequency 式半透明胶囊）

    private var topChrome: some View {
        VStack {
            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.subheadline.weight(.bold))
                    Text("Vice Radio")
                        .font(.subheadline.weight(.bold))
                    if centeredLayout {
                        StationBadge(theme: stationTheme,
                                     isActive: viewModel.isRecognizing, size: 34)
                        Text(viewModel.stationNameZH ?? viewModel.stationNameEN ?? "")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundColor(.white)
                .opacity(focusMode ? 0 : 0.9)
                Spacer()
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
                            .foregroundColor(.white)
                            .frame(width: 44, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.ultraThinMaterial)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1)))
                // 专注模式顶栏保持可点（退出入口），不淡出。
                .opacity(1)
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
    }

    private func chromeButton(icon: String, active: Bool, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundColor(active ? VicePalette.bayCyan : .white)
                .frame(width: 44, height: 40)
                .background(Circle().fill(Color.white.opacity(active ? 0.2 : 0)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var bottomRightControl: some View {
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
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(.ultraThinMaterial)
                            .overlay(Capsule().strokeBorder(
                                Color.white.opacity(0.25), lineWidth: 1)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(viewModel.isRecognizing ? "停止识别" : "开始识别")
                .opacity(focusMode ? 0 : 1)
                .allowsHitTesting(!focusMode)
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, menuVisible ? 190 : 26)
        .animation(.easeInOut(duration: 0.25), value: menuVisible)
    }

    private var portraitLayout: some View {
        VStack(spacing: 36) {
            if !focusMode {
                stationPanel(logoSize: 180)
            }
            subtitlePanel(alignment: .center)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 左侧台标面板

    private func stationPanel(logoSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            StationBadge(theme: stationTheme, isActive: viewModel.isRecognizing, size: logoSize)
                .id(viewModel.stationName ?? "none")
                .transition(.scale(scale: 0.85).combined(with: .opacity))

            VStack(alignment: .leading, spacing: 6) {
                // 电台名两行居中：中文一行、英文下一行（V4）。
                VStack(spacing: 2) {
                    Text(viewModel.stationNameZH
                         ?? viewModel.stationNameEN ?? "尚未识别到电台")
                        .font(.title2.bold())
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let en = viewModel.stationNameEN,
                       viewModel.stationNameZH != nil {
                        Text(en)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
                .id(viewModel.stationNameEN ?? viewModel.stationName ?? "none")
                .transition(.move(edge: .bottom).combined(with: .opacity))

                HStack(spacing: 8) {
                    if let libraryKind = viewModel.libraryKind {
                        Text(libraryKind.displayName)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.25)))
                    }
                    Text(stationSubtitle)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(2)
                }

                StatusPill(
                    text: viewModel.statusText,
                    isActive: viewModel.isRecognizing,
                    isLocked: isLocked
                )
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.82),
                   value: viewModel.stationName)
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

    private var stationSubtitle: String {
        if let title = viewModel.contentTitle {
            return title
        }
        return viewModel.isRecognizing
            ? "正在聆听，认出后显示节目/曲目"
            : "开始识别后，这里显示电台与当前内容"
    }

    // MARK: - 右侧字幕

    private func subtitlePanel(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 26) {
            // 说话人胶囊（字幕上方）：警用对讲库内说话人多为
            // Central/heli dispatch（显示「调度员」），个别行 speaker
            // 为空时按调度员兜底，保证警察对讲始终有说话人标识。
            if !focusMode, let speaker = displaySpeaker, !speaker.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "person.wave.2.fill").font(.caption)
                    if let zh = SpeakerNames.chineseName(for: speaker) {
                        Text(zh).font(.subheadline.weight(.bold))
                        Text(speaker).font(.caption.weight(.semibold)).opacity(0.8)
                    } else {
                        Text(speaker).font(.subheadline.weight(.bold))
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.22)))
                .transition(.opacity)
            }

            if !focusMode, let previousLine = viewModel.previousLine {
                subtitleText(for: previousLine, isCurrent: false, alignment: alignment)
            }

            if let currentLine = viewModel.currentLine {
                subtitleText(for: currentLine, isCurrent: true, alignment: alignment)
                    .id(currentLine.id)
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
            } else {
                VStack(alignment: alignment, spacing: 12) {
                    Image(systemName: viewModel.isRecognizing ? "ear" : "radio")
                        .font(.system(size: 44, weight: .light))
                        .foregroundColor(.white.opacity(0.9))
                    Text(viewModel.isRecognizing ? "正在聆听外放声音…" : "点按下方按钮开始识别")
                        .font(.system(size: settings.fontSize * 0.9, weight: .bold))
                        .foregroundColor(.white)
                    Text("把 iPad 放在电视/音箱旁，电台、歌词与对讲字幕将在这里双语显示")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.75))
                }
            }

            if !focusMode, let nextLine = viewModel.nextLine {
                subtitleText(for: nextLine, isCurrent: false, alignment: alignment)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: viewModel.currentLine?.id)
        .animation(.easeInOut(duration: 0.3), value: viewModel.currentLine?.speaker)
    }

    @ViewBuilder
    private func subtitleText(for line: SubtitleLine, isCurrent: Bool,
                              alignment: HorizontalAlignment) -> some View {
        let scale: Double = isCurrent ? 1.0 : 0.62
        let textAlignment: TextAlignment = alignment == .center ? .center : .leading
        VStack(alignment: alignment, spacing: isCurrent ? 8 : 4) {
            // 中文为主：大字加粗；英文次级在下。
            if settings.languageMode != .englishOnly, !line.textZH.isEmpty {
                Text(line.textZH)
                    .font(.system(
                        size: settings.fontSize * 1.10 * scale,
                        weight: isCurrent ? .bold : .regular
                    ))
                    .lineSpacing(settings.fontSize * scale * 0.20)
                    .multilineTextAlignment(textAlignment)
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(isCurrent ? 0.25 : 0), radius: 3, y: 1)
            }
            if settings.languageMode != .chineseOnly, !line.textEN.isEmpty {
                Text(line.textEN)
                    .font(.system(
                        size: settings.fontSize * 0.82 * scale,
                        weight: isCurrent ? .semibold : .regular,
                        design: .rounded
                    ))
                    .lineSpacing(settings.fontSize * scale * 0.16)
                    .multilineTextAlignment(textAlignment)
                    .foregroundColor(.white.opacity(isCurrent ? 0.88 : 0.8))
            }
        }
        .opacity(isCurrent ? 1.0 : 0.42)
        .lineLimit(isCurrent ? nil : 2)
        .clipped()
    }

    // MARK: - 二级菜单

    private var secondaryMenu: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                Button {
                    viewModel.toggleRecognition()
                } label: {
                    Label(
                        viewModel.isRecognizing ? "停止识别" : "开始识别",
                        systemImage: viewModel.isRecognizing ? "stop.fill" : "mic.fill"
                    )
                    .font(.headline.bold())
                    .foregroundColor(.white)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(viewModel.isRecognizing
                                  ? AnyShapeStyle(LinearGradient(
                                        colors: [Color.red, VicePalette.sunsetOrange],
                                        startPoint: .leading, endPoint: .trailing))
                                  : AnyShapeStyle(VicePalette.brandGradient))
                    )
                }
                .buttonStyle(.plain)

                // 麦克风电平
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.fill")
                            .foregroundColor(viewModel.isRecognizing ? VicePalette.bayCyan : .secondary)
                        Text(viewModel.isRecognizing ? "麦克风电平" : "未采集")
                            .font(.footnote.weight(.medium))
                        Text("\(Int(viewModel.inputLevel * 100))%")
                            .font(.footnote.monospacedDigit())
                    }
                    .foregroundColor(.white.opacity(0.9))
                    SegmentedLevelMeter(level: Double(viewModel.inputLevel), height: 10)
                        .frame(width: 180)
                }

                Spacer()

                menuLink(icon: "shippingbox", label: "资源包") { ResourcePackView() }
                menuLink(icon: "waveform.path.ecg", label: "诊断") {
                    DiagnosticsView(log: viewModel.diagnosticLog)
                }
                menuLink(icon: "gearshape", label: "设置") { SettingsView() }
            }

            HStack(spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: "textformat.size.smaller")
                        .foregroundColor(.white.opacity(0.8))
                    Slider(value: $settings.fontSize, in: AppSettings.fontSizeRange, step: 1)
                        .tint(settings.accentTheme.color)
                        .frame(width: 220)
                    Image(systemName: "textformat.size.larger")
                        .foregroundColor(.white.opacity(0.8))
                    Text("\(Int(settings.fontSize))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.white)
                        .frame(width: 34, alignment: .trailing)
                }

                Picker("深浅色", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 210)

                HStack(spacing: 10) {
                    ForEach(AccentTheme.allCases) { theme in
                        Button {
                            settings.accentTheme = theme
                        } label: {
                            Circle()
                                .fill(theme.color)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle().strokeBorder(
                                        Color.white.opacity(
                                            settings.accentTheme == theme ? 0.95 : 0.3),
                                        lineWidth: 2)
                                )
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

                Spacer()
                matchMetaRow
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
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
            .foregroundColor(.white)
            .frame(width: 62, height: 52)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.14))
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
                viewModel.subtitleDatabaseReady ? "字幕库已加载" : "演示字幕（资源包未导入）",
                systemImage: viewModel.subtitleDatabaseReady ? "books.vertical.fill" : "book"
            )
            .foregroundColor(viewModel.subtitleDatabaseReady ? VicePalette.palmGreen : .white.opacity(0.7))
        }
        .font(.footnote.weight(.medium).monospacedDigit())
        .foregroundColor(.white.opacity(0.85))
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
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
