import SwiftUI

/// 设置页：字号、深浅色、字幕语言模式、主题色、引擎选择、资源包入口。
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var viewModel: SubtitleViewModel
    @EnvironmentObject private var resourcePackManager: ResourcePackManager
    @State private var showOnboarding = false
    /// 0.2.6：显示优先级排序是否进入拖拽编辑态。
    @State private var editPriorityOrder = false
    /// 0.2.5：设置页手动检查更新（启动静默检测保留在 ContentView）。
    @StateObject private var updateChecker = AppUpdateChecker()
    @Environment(\.openURL) private var openURL

    private func priorityIndex(of track: DisplayTrack) -> Int {
        settings.displayPriorityOrder.firstIndex(of: track) ?? 0
    }

    var body: some View {
        Form {
            // 0.2.0(8)：重看首次使用引导提到设置页最上方（原藏在「帮助」底部不易发现，
            // 0.2.0(7) 验收反馈设置里找不到入口）。
            Section("入门") {
                Button {
                    showOnboarding = true
                } label: {
                    Label("重新查看首次使用引导", systemImage: "sparkles")
                }
                Text("5 页快速上手：资源包下载、开始识别、专注与布局、出问题时如何反馈。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("字幕显示") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("字号")
                        Spacer()
                        Text("\(Int(settings.fontSize))")
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.fontSize, in: AppSettings.fontSizeRange, step: 1)
                    // 实时预览：与主界面当前行字幕完全同层级——中文在前
                    // 1.10 倍粗体、英文在后 0.82 倍 rounded semibold，
                    // 两行同 foreground（英文 0.88 不透明弱化），
                    // 不再中文主题色/英文在前。行距与主界面一致。
                    // 0.2.4：字号上限提到 80，预览按最多 40 号等比显示，避免卡片被撑爆。
                    let previewSize = min(settings.fontSize, 40)
                    VStack(alignment: .leading, spacing: 8) {
                        if settings.languageMode != .englishOnly {
                            Text("欢迎回到罪恶都市。")
                                .font(.system(size: previewSize * 1.10, weight: .bold))
                                .foregroundColor(.primary)
                                .lineSpacing(previewSize * 0.20)
                        }
                        if settings.languageMode != .chineseOnly {
                            Text("Welcome back to Vice City.")
                                .font(.system(size: previewSize * 0.82,
                                              weight: .semibold, design: .rounded))
                                .foregroundColor(Color.primary.opacity(0.88))
                                .lineSpacing(previewSize * 0.16)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .viceCard(cornerRadius: ViceRadius.card, highlighted: true,
                              highlightColors: [settings.accentTheme.color, VicePalette.bayCyan])
                    .padding(.vertical, 4)
                    Text(settings.fontSize > 40
                         ? "字号上限 80；上方预览按最多 40 号等比显示，主界面按屏幕高度自动封顶。"
                         : "字号上限 80；主界面按屏幕高度自动封顶，大字号下歌词当前句自动收紧行数。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Picker("深浅色", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("字幕语言", selection: $settings.languageMode) {
                    ForEach(SubtitleLanguageMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("主题色", selection: $settings.accentTheme) {
                    ForEach(AccentTheme.allCases) { theme in
                        HStack {
                            Circle()
                                .fill(theme.color)
                                .frame(width: 16, height: 16)
                            Text(theme.displayName)
                        }
                        .tag(theme)
                    }
                }
            }

            Section("显示优先级（0.2.6）") {
                Picker("排序预设", selection: Binding(
                    get: { settings.displayPriorityPreset },
                    set: { preset in
                        if let preset { settings.displayPriorityOrder = preset.order }
                    }
                )) {
                    ForEach(DisplayPriorityPreset.allCases) { preset in
                        Text(preset.displayName).tag(Optional(preset))
                    }
                    if settings.displayPriorityPreset == nil {
                        Text("自定义").tag(Optional<DisplayPriorityPreset>.none)
                    }
                }
                ForEach(settings.displayPriorityOrder, id: \.self) { track in
                    HStack(spacing: 10) {
                        Text("\(priorityIndex(of: track) + 1)")
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 16, alignment: .leading)
                        Image(systemName: track.iconName)
                            .frame(width: 20)
                        Text(track.displayName)
                    }
                }
                .onMove { source, destination in
                    var order = settings.displayPriorityOrder
                    order.move(fromOffsets: source, toOffset: destination)
                    settings.displayPriorityOrder = order
                }
                Button(editPriorityOrder ? "完成排序" : "调整顺序（拖拽）") {
                    withAnimation { editPriorityOrder.toggle() }
                }
                Text("三路（电台/音乐、警用、路人）各自持续识别，排序只决定谁在主画面、谁进底部叠加条（最多 2 条）；排在后面的不会停止识别。默认：电台/音乐 > 警用 > 路人。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("背景") {
                Picker("背景模式", selection: $settings.backgroundMode) {
                    ForEach(BackgroundMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                if settings.backgroundMode == .preset {
                    Picker("预设主题", selection: $settings.backgroundPreset) {
                        ForEach(BackgroundPreset.allCases) { preset in
                            HStack {
                                // 28×16 微型色块保留 4pt（24 评估）：
                                // ViceRadius.control=13 接近高度一半，
                                // 会压成胶囊形；此为三档圆角的唯一例外，
                                // 见 DesignSystem ViceRadius 注释。
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(LinearGradient(
                                        colors: preset.gradientColors,
                                        startPoint: .leading, endPoint: .trailing))
                                    .frame(width: 28, height: 16)
                                Text(preset.displayName)
                            }
                            .tag(preset)
                        }
                    }
                }
                if settings.backgroundMode == .custom {
                    ColorPicker("自定义背景色",
                                selection: $settings.customBackgroundColor,
                                supportsOpacity: false)
                }
                Text("电台主题色按当前电台 logo 主色自动渐变；专注模式始终纯黑。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("识别引擎") {
                Picker("引擎", selection: $viewModel.engineKind) {
                    ForEach(EngineKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                Text("默认使用 C++ 指纹引擎（移植自开源安卓项目 cuicui-V5/gtavi-radio-zh-android），需先在「资源包」页下载基础资源包；「Mock 演示引擎」只用于提前预览界面，不会真正识别。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("识别灵敏度（0.1.25，下次开始识别生效）") {
                HStack {
                    Text("预设档位")
                    Spacer()
                    Menu {
                        ForEach(RecognitionSensitivityPreset.allCases) { preset in
                            Button {
                                settings.applyPreset(preset)
                            } label: {
                                Text("\(preset.displayName)（\(preset.minVotes) 票 / \(String(format: "%.2f", preset.margin)) / \(preset.stepIntervalMs)ms）")
                            }
                        }
                    } label: {
                        Text(settings.matchingPreset?.displayName ?? "手动微调")
                            .foregroundColor(settings.accentTheme.color)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("命中票数下限")
                        Spacer()
                        Text("\(Int(settings.minVotes.rounded())) 票")
                            .foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $settings.minVotes, in: 4...20, step: 1)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("判定余量")
                        Spacer()
                        Text(String(format: "%.2f×", settings.margin))
                            .foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $settings.margin, in: 1.10...2.50, step: 0.05)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("步进间隔")
                        Spacer()
                        Text("\(Int(settings.stepIntervalMs.rounded())) ms")
                            .foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $settings.stepIntervalMs, in: 250...700, step: 25)
                }
                Text("默认「极限+」：8 票 / 1.45 / 350ms；手动拖动滑杆即进入微调。调参只影响下一次开始识别，识别中改参数不打断当前会话。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("麦克风（0.1.25，下次开始识别生效）") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("增益")
                        Spacer()
                        Text(String(format: "%.1f×", settings.micGain))
                            .foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $settings.micGain, in: 1.0...8.0, step: 0.1)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("静音阈值")
                        Spacer()
                        Text(String(format: "%.0f dB", settings.silenceDb))
                            .foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $settings.silenceDb, in: -90...(-40), step: 1)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("同步偏移")
                        Spacer()
                        Text(String(format: "%.0f ms", settings.syncOffsetMs))
                            .foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $settings.syncOffsetMs, in: -1000...1000, step: 10)
                }
                Toggle("测量模式（Measurement，推荐）", isOn: $settings.micMeasurementMode)
                Toggle("安全单麦档（关闭=自动多麦）", isOn: $settings.micSafeMono)
                Text("默认 3.5× / -78 dB / 0 ms。摆放：尽量靠近电视/音箱、麦克风不要被遮挡；避免放在桌面共振/遮挡处（可垫软物、别贴桌面），电平以诊断页约 -20～-12 dB 为宜。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text("以上灵敏度与麦克风参数只对「麦克风」音源生效；主界面选择「Xbox 串流」时使用固定 profile（8 票 / 1.45 / 350ms / 3.5× / -78dB / 极限 / 自动多麦 / 0ms），不受这些滑杆影响。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("路人对话（0.2.6 起参与显示优先级）") {
                Toggle("显示路人对话（主画面 / 底部叠加条）", isOn: $settings.npcOverlayEnabled)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("NPC 浮层字体大小")
                        Spacer()
                        Text(String(format: "%.2f×", settings.npcOverlayFontScale))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.npcOverlayFontScale, in: 0.8...1.8, step: 0.05)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("NPC 浮层方块大小")
                        Spacer()
                        Text(String(format: "%.2f×", settings.npcOverlayBoxScale))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.npcOverlayBoxScale, in: 0.8...1.5, step: 0.05)
                }
                Text("两项只影响路人对话显示（主画面/叠加条字号与宽度），不影响主字幕字号。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text("0.2.6 起路人对话作为第三路参与显示优先级：排序第一且已确认时上全屏主画面（说话人标签 + 冒号 + 按说话人分色的名字），否则进底部固定预留区叠加条（来源标识、字号小一档、最多两行）；不做 TTS 朗读。无说话人数据时标签统一显示「路人」，颜色按轨号在该段对话内保持稳定，不编造角色名。电视对白/环境短句较多时可按需关闭。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            // 0.2.5：删除「识别源与频道筛选」——被动识别是游戏播什么就认什么，筛选只会漏；
            // 设置对象强制回到全部/不筛选（见 AppSettings.init），不再提供入口。

            Section("麦克风模式（识别慢/漏认先看这里）") {
                Label("选「宽谱」，不要选「语音隔离」", systemImage: "mic.fill")
                Text("开始识别后，从屏幕右上角下滑打开控制中心，点「麦克风模式」，选「宽谱（Wide Spectrum）」。语音隔离会把电视/音箱的声音当背景噪声压掉，是识别慢、经常丢失的常见原因；本版已声明通话类采集，识别中控制中心应可选；若仍显示不可用请发诊断日志。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text("摆放：设备尽量靠近电视/音箱、麦克风不要被遮挡，音量开到诊断页电平约 -20～-12 dB。电平长期低于 -25 dB 时先调大音量或拉近距离，再考虑其它设置。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("资源包") {
                NavigationLink {
                    ResourcePackView()
                } label: {
                    HStack {
                        Label("资源包管理", systemImage: "shippingbox")
                        Spacer()
                        Text(resourcePackManager.basePackState.statusText)
                            .foregroundColor(.secondary)
                    }
                }
                Toggle("警用对讲库", isOn: $resourcePackManager.policePackEnabled)
                Text("警用库默认关闭；开启后可在资源包管理中单独下载。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            // 0.2.4：0.2.2 清理 P0 调试入口时把设置页 Xbox 入口一并移除，pan 找不到串流设置；
            // 恢复为正式「Xbox 串流设置」入口（账号/主机/串流状态/识别验证）。
            Section("Xbox 串流（实验性）") {
                NavigationLink {
                    XboxP0View()
                } label: {
                    Label("Xbox 串流设置", systemImage: "gamecontroller")
                }
                Text("xHome 局域网串流只取主机音频（设备不出声、不显示画面），需微软账号登录并选择同局域网主机；也可在主界面选「Xbox 串流」后由一键连接面板引导。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("诊断") {
                NavigationLink {
                    DiagnosticsView(log: viewModel.diagnosticLog)
                } label: {
                    Label("诊断与日志导出", systemImage: "waveform.path.ecg")
                }
                Text("实时查看麦克风电平与匹配分数；出问题时点「发送给 Rio」，附设备信息与诊断日志反馈。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("帮助") {
                NavigationLink {
                    GuideView()
                } label: {
                    Label("操作指引", systemImage: "questionmark.circle")
                }
                Text("隐藏功能栏、专注模式、资源包下载等操作说明。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("关于") {
                LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")
                // 0.2.5：手动检查更新（启动时静默检测保留）；有新版弹窗跳 Gitee 直链，不强制不热更新。
                Button {
                    updateChecker.checkManually()
                } label: {
                    HStack {
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if updateChecker.isChecking {
                            ProgressView()
                        }
                    }
                }
                .disabled(updateChecker.isChecking)
                if let message = updateChecker.manualMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Text("启动时也会静默检查一次；有新版仅弹窗提示，点「前往下载」跳转 Gitee 直链 IPA 覆盖安装，不强制、不自动下载、不热更新。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                LabeledContent("系统要求", value: "iOS / iPadOS 16.0+")
                LabeledContent("安装方式", value: "未签名 IPA + TrollStore")
                Text("麦克风音频仅在本机用于识别，不上传。识别核心将移植开源项目 cuicui-V5/gtavi-radio-zh-android 的 C++ 指纹引擎。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ViceBackground())
        .tint(settings.accentTheme.color)
        .environment(\.editMode, .constant(editPriorityOrder ? .active : .inactive))
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showOnboarding) {
            // 显式注入，避免个别 iPadOS 16 场景 sheet 未继承环境对象导致引导空白/无响应。
            OnboardingView()
                .environmentObject(settings)
        }
        // 0.2.5：手动检查到新版时，与启动提示同一个弹窗（前往下载 = Gitee 直链）。
        .alert(item: $updateChecker.prompt) { info in
            Alert(
                title: Text("发现新版本 \(info.version)"),
                message: Text("当前版本 \(AppUpdateChecker.currentVersion)，最新版 \(info.version) 已发布。\n点「前往下载」打开 Gitee 直链下载安装包（IPA），用 TrollStore 或自签工具覆盖安装即可，数据与资源包保留。\n不强制更新，也不会自动下载或热更新。"),
                primaryButton: .default(Text("前往下载")) {
                    openURL(info.downloadURL)
                },
                secondaryButton: .cancel(Text("稍后")))
        }
    }
}

/// 操作指引页：主界面手势、功能栏、资源包下载步骤。
struct GuideView: View {
    var body: some View {
        Form {
            Section("开始识别") {
                guideRow("mic.fill", "点右下角「开始」或底部功能栏「开始识别」，把设备放在电视/音箱旁，音量适中即可；识别到电台后字幕自动同步显示。")
                guideRow("cpu", "默认引擎即为「C++ 指纹引擎」，在「资源包」页下载基础资源包后即可开始识别；「Mock 演示引擎」只用于预览界面。")
                guideRow("mic.fill", "麦克风模式选「宽谱」：开始识别后从右上角下滑打开控制中心→麦克风模式→宽谱。语音隔离会压掉电视声音，导致识别慢/漏认；电平保持约 -20～-12 dB（诊断页可看）。")
            }

            Section("识别状态图例") {
                // 与主界面右上角状态圆点同语义同色（RecognitionDot）：
                // 金=识别中、绿=已锁定、灰=未识别。
                legendRow(isActive: true, isLocked: false,
                          text: "金色（呼吸）：识别中，正在聆听外放声音，尚未锁定电台。")
                legendRow(isActive: true, isLocked: true,
                          text: "绿色：已锁定，已认出当前电台/节目，字幕同步显示中。")
                legendRow(isActive: false, isLocked: false,
                          text: "灰色：未识别，未开始或已停止识别；异常时圆点旁会另显文字提示。")
            }

            Section("功能栏与专注模式") {
                guideRow("hand.tap", "隐藏/显示功能栏：点按屏幕任意空白处。识别中功能栏默认隐藏，点一下空白处呼出，再点一下隐藏。")
                guideRow("textformat.size", "底部功能栏可调字号、深浅色与主题色；右下角胶囊按钮随时开始/暂停识别。")
                guideRow("eye", "专注模式：点右上角眼睛图标进入，纯黑背景只留字幕；再点任意处或眼睛图标退出。")
                guideRow("rectangle.split.2x1", "布局切换：右上角第一个图标在左右分栏与居中布局间切换；地球图标切换字幕语言（双语/仅中文/仅英文）。")
            }

            Section("资源包下载") {
                guideRow("arrow.down.circle", "资源包页点「下载」即可，下载中可暂停/继续，支持断点续传；锁屏/切后台会自动挂起并保留已下部分，回到前台自动续传（建议用 Wi-Fi）。")
                guideRow("shield.lefthalf.filled", "警用对讲库默认关闭：先打开「启用警用对讲库」开关，再下载警用对讲库（约 1.83 GiB，预留约 4.5 GB 空间）。")
                guideRow("square.and.arrow.down", "已有资源包 zip 文件时不用重新下载：资源包页点「从文件导入」，选择 base_packs.zip 或 police_pack.zip，校验通过后自动解压。")
            }

            Section("出问题时") {
                guideRow("waveform.path.ecg", "识别不准/下载失败：进「诊断」页看电平与匹配分数，点「发送给 Rio」填症状并附日志反馈。")
                guideRow("arrow.counterclockwise", "资源包损坏：在资源包页删除后重新下载。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(ViceBackground())
        .navigationTitle("操作指引")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func legendRow(isActive: Bool, isLocked: Bool, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RecognitionDot(isActive: isActive, isLocked: isLocked)
                .frame(width: 24)
                .padding(.top, 5)
            Text(text)
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    private func guideRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundColor(VicePalette.bayCyan)
                .frame(width: 24)
            Text(text)
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}

struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            SettingsView()
                .environmentObject(AppSettings())
                .environmentObject(SubtitleViewModel())
                .environmentObject(ResourcePackManager())
        }
    }
}
