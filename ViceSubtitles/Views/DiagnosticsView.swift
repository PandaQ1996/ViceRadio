import MessageUI
import SwiftUI

/// 诊断页：实时麦克风电平、匹配分数/票数、引擎状态、日志预览与导出。
/// 真机调参流程：识别中打开本页看电平与分数；结束后点
/// 「导出诊断日志」经系统分享把 .log 文件发给开发者。
struct DiagnosticsView: View {
    @EnvironmentObject private var viewModel: SubtitleViewModel
    @ObservedObject private var log: DiagnosticLog

    @State private var exportURL: URL?
    @State private var showShare = false
    @State private var showClearConfirm = false
    @State private var showFeedback = false
    /// 0.2.6：显示优先级内部调参面板（折叠区，默认收起；改完即时生效，不为调参发版）。
    @State private var priorityConfig = DisplayPriorityConfig.default
    @State private var priorityTrack: DisplayTrack = .radio
    @State private var showPriorityTuning = false

    init(log: DiagnosticLog) {
        _log = ObservedObject(wrappedValue: log)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                liveCard
                priorityTuningCard
                logCard
            }
            .padding(20)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .background(ViceBackground())
        .navigationTitle("诊断")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showShare) {
            if let exportURL {
                ActivityView(items: [exportURL])
            }
        }
        // 0.2.0(8)：表单与系统邮件在同一个 sheet 内原位切换（见 FeedbackFlowView），
        // 不再用两个 .sheet 接力，正文不会丢。
        .sheet(isPresented: $showFeedback) {
            FeedbackFlowView(log: log)
        }
        .confirmationDialog("清空诊断日志？", isPresented: $showClearConfirm) {
            Button("清空并开始新会话", role: .destructive) { log.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("旧日志文件仍保留在 Documents/Diagnostics，仅清空预览并开始新文件。")
        }
    }

    // MARK: - 0.2.6 显示优先级参数（内部）

    /// 折叠区：三路（电台/警用/路人）各自的过期/宽限/提前退/保持/最短显示 + 确认帧数与间隔 + 恢复默认。
    /// 数值写入 UserDefaults（settings.dp.*），ViewModel 每个评估 tick 读取，改完即时生效。
    private var priorityTuningCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureGroup(isExpanded: $showPriorityTuning) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("轨道", selection: $priorityTrack) {
                        ForEach(DisplayTrack.allCases) { track in
                            Text(track.displayName).tag(track)
                        }
                    }
                    .pickerStyle(.segmented)
                    ForEach(DisplayPrioritySettings.Field.allCases, id: \.self) { field in
                        prioritySliderRow(
                            title: DisplayPrioritySettings.title(for: field),
                            value: priorityBinding(for: field),
                            range: DisplayPrioritySettings.range(for: field),
                            unit: "s", step: 0.1)
                    }
                    prioritySliderRow(
                        title: "确认帧数",
                        value: Binding(
                            get: { Double(priorityConfig.confirmFrames) },
                            set: { newValue in
                                let range = DisplayPrioritySettings.confirmFramesRange
                                priorityConfig.confirmFrames = min(max(Int(newValue.rounded()),
                                                                      range.lowerBound),
                                                                   range.upperBound)
                                DisplayPrioritySettings.save(priorityConfig)
                            }),
                        range: Double(DisplayPrioritySettings.confirmFramesRange.lowerBound)...Double(DisplayPrioritySettings.confirmFramesRange.upperBound),
                        unit: " 帧", step: 1)
                    prioritySliderRow(
                        title: "确认间隔",
                        value: Binding(
                            get: { priorityConfig.confirmInterval },
                            set: { newValue in
                                priorityConfig.confirmInterval = newValue
                                DisplayPrioritySettings.save(priorityConfig)
                            }),
                        range: DisplayPrioritySettings.confirmIntervalRange,
                        unit: "s", step: 0.05)
                    HStack(spacing: 12) {
                        Text(DisplayPrioritySettings.isDefault(priorityConfig)
                             ? "当前为默认参数（0.2.6 参数表）"
                             : "当前为自定义参数（改完即时生效，无需重启识别）")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 0)
                        Button("恢复默认") {
                            DisplayPrioritySettings.reset()
                            priorityConfig = DisplayPrioritySettings.load()
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    Text("过期 / 宽限 / 保持 / 最短显示越大越稳但切得慢；确认帧数/间隔越小升级越快但单帧误识别更容易上主画面。叠加条永远比主画面提前退。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.top, 10)
            } label: {
                Label("显示优先级参数（内部）", systemImage: "slider.horizontal.3")
                    .font(.headline)
            }
        }
        .padding(20)
        .viceCard()
        .onAppear { priorityConfig = DisplayPrioritySettings.load() }
    }

    private func priorityBinding(for field: DisplayPrioritySettings.Field) -> Binding<Double> {
        Binding(
            get: {
                DisplayPrioritySettings.value(
                    of: priorityConfig.config(for: priorityTrack), field: field)
            },
            set: { newValue in
                var trackConfig = priorityConfig.config(for: priorityTrack)
                DisplayPrioritySettings.setValue(newValue, of: field, in: &trackConfig)
                priorityConfig.set(trackConfig, for: priorityTrack)
                DisplayPrioritySettings.save(priorityConfig)
            })
    }

    private func prioritySliderRow(title: String, value: Binding<Double>,
                                   range: ClosedRange<Double>, unit: String,
                                   step: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(step < 1
                     ? String(format: "%.2f%@", value.wrappedValue, unit)
                     : String(format: "%.0f%@", value.wrappedValue, unit))
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    // MARK: - 实时指标

    private var liveCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("实时指标", systemImage: "waveform.path.ecg")
                    .font(.headline)
                Spacer()
                StatusPill(
                    text: viewModel.lastDiagnostic?.stateText ?? viewModel.statusText,
                    isActive: viewModel.isRecognizing,
                    isLocked: viewModel.lastDiagnostic?.isLocked ?? false
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("麦克风电平")
                        .font(.subheadline)
                    Spacer()
                    Text(levelText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                SegmentedLevelMeter(level: Double(viewModel.inputLevel), height: 12)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("匹配分数")
                        .font(.subheadline)
                    Spacer()
                    Text(scoreText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                SegmentedLevelMeter(
                    level: viewModel.lastDiagnostic?.normalizedScore ?? 0,
                    height: 12
                )
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 128), spacing: 12)],
                alignment: .leading,
                spacing: 12
            ) {
                metric("票数", votesText)
                metric("认出电台", viewModel.stationName ?? "—")
                metric("库 / 轨", libraryTrackText)
                metric("位置", positionText)
                metric("匹配耗时", matchMsText)
                metric("级联阶段", stageText)
            }

            candidateCard

            Text("调参参考：电平长期低于 10% 多半是外放太小或设备离太远；分数有起伏但不 LOCKED，多半是阈值/增益问题；警用总认不出时看「候选投票」——首选票数够但领先不足要降余量，首选票数本身就低要查电平/增益。导出日志发我看票数与电平曲线。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(20)
        .viceCard(highlighted: viewModel.lastDiagnostic?.isLocked ?? false)
    }

    /// 0.1.25 候选投票诊断：首选/次选轨名、票数与领先幅度（警用识别率排查用）。
    @ViewBuilder
    private var candidateCard: some View {
        if let diagnostic = viewModel.lastDiagnostic, diagnostic.candidateCount > 0 {
            let topName = diagnostic.candidateTopName
                ?? diagnostic.candidateTopTrackN.map { "轨\($0)" } ?? "—"
            let runnerName = diagnostic.candidateRunnerName
                ?? diagnostic.candidateRunnerTrackN.map { "轨\($0)" } ?? "—"
            let leadText: String = {
                guard diagnostic.candidateRunnerVotes > 0 else { return "无次候选" }
                return String(format: "%.2f×",
                              Double(diagnostic.candidateTopVotes)
                                  / Double(diagnostic.candidateRunnerVotes))
            }()
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("候选投票")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("领先 \(leadText) · 共 \(diagnostic.candidateCount) 个候选")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                Text("首选 \(topName) · \(diagnostic.candidateTopVotes) 票")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text("次选 \(runnerName) · \(diagnostic.candidateRunnerVotes) 票")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: ViceRadius.control, style: .continuous))
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.body.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var levelText: String {
        let ui = Int(viewModel.inputLevel * 100)
        if let db = viewModel.lastDiagnostic?.levelDb {
            return "\(ui)% · \(String(format: "%.1f", db)) dB"
        }
        return viewModel.isRecognizing ? "\(ui)%" : "未采集"
    }

    private var scoreText: String {
        guard let diagnostic = viewModel.lastDiagnostic else { return "暂无 step" }
        return "置信度 \(String(format: "%.3f", diagnostic.confidence))"
    }

    private var votesText: String {
        viewModel.lastDiagnostic?.votes.map(String.init) ?? "—"
    }

    private var libraryTrackText: String {
        guard let diagnostic = viewModel.lastDiagnostic else { return "—" }
        let library = diagnostic.library?.displayName ?? "—"
        let track = diagnostic.trackN.map(String.init) ?? "—"
        return "\(library) / \(track)"
    }

    private var positionText: String {
        guard let diagnostic = viewModel.lastDiagnostic else { return "—" }
        let total = max(0, Int(diagnostic.positionSeconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private var matchMsText: String {
        viewModel.lastDiagnostic?.matchMs.map { String(format: "%.0f ms", $0) } ?? "—"
    }

    private var stageText: String {
        viewModel.lastDiagnostic?.matchStage.map(String.init) ?? "—"
    }

    // MARK: - 日志预览与导出

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("诊断日志", systemImage: "doc.text.magnifyingglass")
                    .font(.headline)
                Spacer()
                Text("\(log.totalLineCount) 行")
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(log.recentLines.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(lineColor(line))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(12)
                }
                .frame(height: 260)
                .background(Color.black.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: ViceRadius.control, style: .continuous))
                .onChange(of: log.recentLines.count) { count in
                    if count > 0 {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(count - 1, anchor: .bottom)
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    exportURL = log.exportFileURL()
                    showShare = exportURL != nil
                } label: {
                    Label("导出诊断日志", systemImage: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(VicePalette.neonPink)
                .disabled(log.totalLineCount == 0)

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清空", systemImage: "trash")
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }

            Button {
                showFeedback = true
            } label: {
                Label("发送给 Rio", systemImage: "paperplane.fill")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .tint(VicePalette.bayCyan)

            Text("日志记录电平、分数、认出电台、资源包下载事件与时间点，不含音频；发送由你手动确认。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(20)
        .viceCard()
    }

    private func lineColor(_ line: String) -> Color {
        if line.contains("[ERROR]") { return .red }
        if line.contains("[MATCH]") { return VicePalette.palmGreen }
        if line.contains("[PACK]") { return VicePalette.bayCyan }
        if line.contains("[STEP]") { return Color.white.opacity(0.75) }
        return Color.white.opacity(0.55)
    }
}

/// 0.2.0(8)：反馈流程（表单 → 系统邮件）收在同一个 sheet 里原位切换。
/// 0.2.0(7) 用两个 .sheet 接力（关表单在 onDismiss 里再开邮件），iPadOS 16 上
/// 第二次呈现拿不到已生成的正文，邮件正文为空；改为同一 hosting 内换内容后正文稳定带入。
struct FeedbackFlowView: View {
    @ObservedObject var log: DiagnosticLog
    @Environment(\.dismiss) private var dismiss
    @State private var symptom = ""
    /// 非 nil 时显示系统邮件撰写页；正文随状态就值传入 setMessageBody，不存在时序空档。
    @State private var mailBody: String?
    @State private var showNoMailAlert = false

    var body: some View {
        Group {
            if let body = mailBody {
                MailComposerView(
                    recipients: ["deanpan@muse.ai", "pandaq@muse.ai"],
                    subject: "Vice Radio 问题反馈",
                    body: body,
                    attachmentURL: log.exportFileURL(),
                    onFinish: { dismiss() })
            } else {
                feedbackForm
            }
        }
        .alert("未设置邮件账户", isPresented: $showNoMailAlert) {
            Button("知道了", role: .cancel) { dismiss() }
        } message: {
            Text("本机没有可用的邮件账户，无法直接发送。请先关闭本页，用「导出诊断日志」把日志发给 Rio（deanpan@muse.ai / pandaq@muse.ai）。")
        }
    }

    /// 反馈表单：填症状 -> 邮件发 deanpan@muse.ai、pandaq@muse.ai（附设备/系统/日志）。
    private var feedbackForm: some View {
        NavigationStack {
            Form {
                Section("问题症状") {
                    TextEditor(text: $symptom)
                        .frame(minHeight: 140)
                    Text("例：警用包下载到 82% 失败；切电台后歌名对但电台名没变。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Section("将附带") {
                    // 0.2.3：设备信息与收件人较长，改为上下两行，iPhone 窄屏不截断。
                    VStack(alignment: .leading, spacing: 3) {
                        Text("设备信息")
                        Text(DiagnosticLog.deviceDescription)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledContent("诊断日志", value: "\(log.totalLineCount) 行")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("收件人")
                        Text("deanpan@muse.ai、pandaq@muse.ai")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("发送给 Rio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("写邮件") {
                        let body = log.feedbackMailBody(symptom: symptom)
                        if MFMailComposeViewController.canSendMail() {
                            // 同一 sheet 内切到系统邮件：正文直接随本次状态赋值传入。
                            mailBody = body
                        } else {
                            showNoMailAlert = true
                        }
                    }
                }
            }
        }
    }
}

/// 系统邮件撰写（iPadOS 16.6 可用），附件为诊断日志快照。
/// 0.2.0(8)：收件人支持多地址；结束回调用于关闭外层 sheet。
struct MailComposerView: UIViewControllerRepresentable {
    let recipients: [String]
    let subject: String
    let body: String
    let attachmentURL: URL?
    var onFinish: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = context.coordinator
        context.coordinator.onFinish = onFinish
        composer.setToRecipients(recipients)
        composer.setSubject(subject)
        composer.setMessageBody(body, isHTML: false)
        if let attachmentURL,
           let data = try? Data(contentsOf: attachmentURL) {
            composer.addAttachmentData(
                data, mimeType: "text/plain",
                fileName: attachmentURL.lastPathComponent)
        }
        return composer
    }

    func updateUIViewController(
        _ uiViewController: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        var onFinish: (() -> Void)?

        func mailComposeController(
            _ controller: MFMailComposeViewController,
            didFinishWith result: MFMailComposeResult,
            error: Error?
        ) {
            controller.dismiss(animated: true)
            onFinish?()
        }
    }
}

struct DiagnosticsView_Previews: PreviewProvider {
    static var previews: some View {
        let viewModel = SubtitleViewModel()
        return NavigationStack {
            DiagnosticsView(log: viewModel.diagnosticLog)
                .environmentObject(viewModel)
        }
        .preferredColorScheme(.dark)
    }
}
