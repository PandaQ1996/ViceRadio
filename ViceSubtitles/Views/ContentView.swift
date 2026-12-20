import SwiftUI

/// 字幕主界面：Vice City 霓虹深色底、电台台标徽章与主题色、
/// 双语字幕层级（当前句高亮、前后句弱化）、状态胶囊与电平表。
/// iPad mini 横屏左右分栏、竖屏上下堆叠（GeometryReader 按宽高比切换）。
struct ContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var viewModel: SubtitleViewModel
    @EnvironmentObject private var resourcePackManager: ResourcePackManager

    private var stationTheme: StationTheme {
        StationTheme.make(stationName: viewModel.stationName, library: viewModel.libraryKind)
    }

    private var isLocked: Bool {
        viewModel.lastDiagnostic?.isLocked ?? (viewModel.currentMatch != nil)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let isLandscape = geometry.size.width > geometry.size.height
                ScrollView {
                    Group {
                        if isLandscape {
                            landscapeLayout
                        } else {
                            portraitLayout
                        }
                    }
                    .padding(isLandscape ? 24 : 20)
                    .frame(maxWidth: isLandscape ? 1240 : 860)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(ViceBackground())
            .navigationTitle("ViceSubtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        DiagnosticsView(log: viewModel.diagnosticLog)
                    } label: {
                        Image(systemName: "waveform.path.ecg")
                    }
                    .accessibilityLabel("诊断")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
            .onChange(of: resourcePackManager.basePackState) { state in
                // 资源包导入完成/删除后，重新打开（或关闭）字幕库。
                if state == .ready || state == .notDownloaded {
                    viewModel.reloadSubtitleStore()
                }
            }
        }
    }

    // MARK: - 布局

    private var portraitLayout: some View {
        VStack(spacing: 18) {
            stationHeader
            subtitleCard
            matchMetaRow
            recognitionControls
            displayControls
        }
    }

    private var landscapeLayout: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(spacing: 18) {
                stationHeader
                recognitionControls
                displayControls
            }
            .frame(width: 380)
            VStack(spacing: 14) {
                subtitleCard
                matchMetaRow
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - 电台信息头

    private var stationHeader: some View {
        HStack(spacing: 16) {
            StationBadge(theme: stationTheme, isActive: viewModel.isRecognizing, size: 84)
                // 切台时徽章翻转过渡。
                .id(viewModel.stationName ?? "none")
                .transition(.scale(scale: 0.8).combined(with: .opacity))

            VStack(alignment: .leading, spacing: 5) {
                Text(viewModel.stationName ?? "尚未识别到电台")
                    .font(.title2.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .id(viewModel.stationName ?? "none")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                HStack(spacing: 8) {
                    if let libraryKind = viewModel.libraryKind {
                        Text(libraryKind.displayName)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(VicePalette.libraryColor(libraryKind)))
                    }
                    Text(stationSubtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StatusPill(
                text: viewModel.statusText,
                isActive: viewModel.isRecognizing,
                isLocked: isLocked
            )
        }
        .padding(18)
        .viceCard(highlighted: isLocked,
                  highlightColors: [stationTheme.primary, stationTheme.secondary])
        .animation(.spring(response: 0.45, dampingFraction: 0.82),
                   value: viewModel.stationName)
    }

    private var stationSubtitle: String {
        if let title = viewModel.contentTitle {
            return title
        }
        return viewModel.isRecognizing
            ? "正在聆听，认出后显示节目/曲目"
            : "开始识别后，这里显示电台与当前内容"
    }

    // MARK: - 字幕卡

    private var subtitleCard: some View {
        VStack(spacing: 20) {
            if let speaker = viewModel.currentLine?.speaker, !speaker.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "person.wave.2.fill")
                        .font(.caption)
                    if let zh = SpeakerNames.chineseName(for: speaker) {
                        Text(zh)
                            .font(.subheadline.weight(.bold))
                        Text(speaker)
                            .font(.caption.weight(.semibold))
                            .opacity(0.75)
                    } else {
                        Text(speaker)
                            .font(.subheadline.weight(.bold))
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(stationTheme.gradient))
                .transition(.opacity)
            }

            if let previousLine = viewModel.previousLine {
                subtitleText(for: previousLine, isCurrent: false)
            }

            if let currentLine = viewModel.currentLine {
                subtitleText(for: currentLine, isCurrent: true)
                    .id(currentLine.id)
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
            } else {
                VStack(spacing: 10) {
                    Image(systemName: viewModel.isRecognizing ? "ear" : "radio")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(stationTheme.gradient)
                    Text(viewModel.isRecognizing ? "正在聆听外放声音…" : "点击下方按钮开始识别")
                        .font(.system(size: settings.fontSize * 0.78, weight: .semibold))
                        .multilineTextAlignment(.center)
                    Text("把 iPad 放在电视/音箱旁，电台、歌词与对讲字幕将在这里双语显示")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 12)
            }

            if let nextLine = viewModel.nextLine {
                subtitleText(for: nextLine, isCurrent: false)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .padding(.horizontal, 30)
        .padding(.vertical, 26)
        .viceCard(
            cornerRadius: 28,
            highlighted: viewModel.currentLine != nil,
            highlightColors: [stationTheme.primary, stationTheme.secondary]
        )
        .animation(.easeInOut(duration: 0.35), value: viewModel.currentLine?.id)
        .animation(.easeInOut(duration: 0.3), value: viewModel.currentLine?.speaker)
    }

    @ViewBuilder
    private func subtitleText(for line: SubtitleLine, isCurrent: Bool) -> some View {
        let scale: Double = isCurrent ? 1.0 : 0.60
        VStack(spacing: isCurrent ? 8 : 4) {
            if settings.languageMode != .chineseOnly, !line.textEN.isEmpty {
                Text(line.textEN)
                    .font(.system(
                        size: settings.fontSize * scale,
                        weight: isCurrent ? .semibold : .regular,
                        design: .rounded
                    ))
                    .lineSpacing(settings.fontSize * scale * 0.16)
                    .multilineTextAlignment(.center)
                    .foregroundColor(isCurrent ? .primary : .secondary)
            }
            if settings.languageMode != .englishOnly, !line.textZH.isEmpty {
                Text(line.textZH)
                    .font(.system(
                        size: settings.fontSize * 1.04 * scale,
                        weight: isCurrent ? .bold : .regular
                    ))
                    .lineSpacing(settings.fontSize * scale * 0.20)
                    .multilineTextAlignment(.center)
                    .foregroundColor(isCurrent ? stationTheme.primary : .secondary)
            }
        }
        .opacity(isCurrent ? 1.0 : 0.45)
        .lineLimit(isCurrent ? nil : 2)
        .clipped()
    }

    // MARK: - 匹配信息

    private var matchMetaRow: some View {
        HStack(spacing: 18) {
            if let match = viewModel.currentMatch {
                Label("位置 \(Self.formatTime(match.offsetSeconds))", systemImage: "timer")
                if let votes = match.votes {
                    Label("票数 \(votes)", systemImage: "hand.thumbsup")
                }
                // 引擎 confidence 不保证归一化，展示时钳制到 0-100%。
                Label(
                    "置信度 \(Int(min(max(match.confidence, 0), 1) * 100))%",
                    systemImage: "waveform"
                )
            } else {
                Label("暂无匹配", systemImage: "waveform.slash")
            }
            Spacer()
            Label(
                viewModel.subtitleDatabaseReady ? "字幕库已加载" : "演示字幕（资源包未导入）",
                systemImage: viewModel.subtitleDatabaseReady ? "books.vertical.fill" : "book"
            )
            .foregroundColor(viewModel.subtitleDatabaseReady ? VicePalette.palmGreen : .secondary)
        }
        .font(.footnote.weight(.medium).monospacedDigit())
        .foregroundColor(.secondary)
        .padding(.horizontal, 6)
    }

    // MARK: - 识别控制

    private var recognitionControls: some View {
        VStack(spacing: 16) {
            Button {
                viewModel.toggleRecognition()
            } label: {
                Label(
                    viewModel.isRecognizing ? "停止识别" : "开始识别",
                    systemImage: viewModel.isRecognizing ? "stop.fill" : "mic.fill"
                )
                .font(.title3.bold())
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(viewModel.isRecognizing
                              ? AnyShapeStyle(LinearGradient(
                                    colors: [Color.red, VicePalette.sunsetOrange],
                                    startPoint: .leading, endPoint: .trailing))
                              : AnyShapeStyle(VicePalette.brandGradient))
                )
                .shadow(
                    color: (viewModel.isRecognizing ? Color.red : VicePalette.neonPink)
                        .opacity(0.35),
                    radius: 14, y: 5
                )
            }
            .buttonStyle(.plain)

            // 麦克风输入电平：确认 iPad 真的听到了外放声音。
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "mic.fill")
                        .foregroundColor(viewModel.isRecognizing ? VicePalette.bayCyan : .secondary)
                    Text(viewModel.isRecognizing ? "麦克风电平" : "未采集")
                        .font(.footnote.weight(.medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(Int(viewModel.inputLevel * 100))%")
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                SegmentedLevelMeter(level: Double(viewModel.inputLevel), height: 11)
            }
        }
        .padding(18)
        .viceCard()
    }

    // MARK: - 显示调节

    private var displayControls: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "textformat.size.smaller")
                    .foregroundColor(.secondary)
                Slider(value: $settings.fontSize, in: AppSettings.fontSizeRange, step: 1)
                    .tint(settings.accentTheme.color)
                Image(systemName: "textformat.size.larger")
                    .foregroundColor(.secondary)
                Text("\(Int(settings.fontSize))")
                    .font(.subheadline.monospacedDigit())
                    .frame(width: 36, alignment: .trailing)
            }

            HStack(spacing: 16) {
                Picker("深浅色", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 10) {
                    ForEach(AccentTheme.allCases) { theme in
                        Button {
                            settings.accentTheme = theme
                        } label: {
                            Circle()
                                .fill(theme.color)
                                .frame(width: 30, height: 30)
                                .overlay(
                                    Circle().strokeBorder(
                                        Color.white.opacity(
                                            settings.accentTheme == theme ? 0.9 : 0.25),
                                        lineWidth: 2)
                                )
                                .overlay {
                                    if settings.accentTheme == theme {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundColor(.white)
                                    }
                                }
                                .shadow(color: theme.color.opacity(0.5), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("主题色 \(theme.displayName)")
                    }
                }
            }
        }
        .padding(18)
        .viceCard()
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
