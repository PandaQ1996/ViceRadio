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

    init(log: DiagnosticLog) {
        _log = ObservedObject(wrappedValue: log)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                liveCard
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
        .confirmationDialog("清空诊断日志？", isPresented: $showClearConfirm) {
            Button("清空并开始新会话", role: .destructive) { log.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("旧日志文件仍保留在 Documents/Diagnostics，仅清空预览并开始新文件。")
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
                columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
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

            Text("调参参考：电平长期低于 10% 多半是外放太小或 iPad 离太远；分数有起伏但不 LOCKED，多半是阈值/增益问题——导出日志发我看票数与电平曲线。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(20)
        .viceCard(highlighted: viewModel.lastDiagnostic?.isLocked ?? false)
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
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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

            Text("日志只记录电平、分数、认出电台与时间点，不含音频；导出由你手动分享。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(20)
        .viceCard()
    }

    private func lineColor(_ line: String) -> Color {
        if line.contains("[ERROR]") { return .red }
        if line.contains("[MATCH]") { return VicePalette.palmGreen }
        if line.contains("[STEP]") { return Color.white.opacity(0.75) }
        return Color.white.opacity(0.55)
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
