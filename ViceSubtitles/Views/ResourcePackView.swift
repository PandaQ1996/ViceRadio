import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 资源包管理页：基础包下载/解压进度、警用库可选下载（二期，默认关）。
struct ResourcePackView: View {
    @EnvironmentObject private var resourcePackManager: ResourcePackManager
    /// 正在为哪个包选文件导入（V5 外部导入）。用 sheet(item:) 携带 kind，
    /// 不再用 SwiftUI fileImporter + @State 回调读 kind：Form 随下载进度
    /// 高频重渲染时 @State 可能被重置，回调 guard 静默失败、选文件毫无反应
    /// （police_pack 2.zip 两次实测）。UIKit 选择器的 coordinator 直接持有
    /// kind 值，选中即回调，不依赖视图状态存活。
    @State private var importingKind: ResourcePackKind?
    /// 刚复制直链的包（按钮短暂显示「已复制」）。
    @State private var copiedKind: ResourcePackKind?

    var body: some View {
        Form {
            Section {
                packRow(kind: .base)
            } header: {
                Text("基础资源包")
            } footer: {
                Text(ResourcePackKind.base.detailText)
            }

            Section {
                Toggle("启用警用对讲库", isOn: $resourcePackManager.policePackEnabled)
                packRow(kind: .police)
                    .disabled(!resourcePackManager.policePackEnabled)
                    .opacity(resourcePackManager.policePackEnabled ? 1.0 : 0.5)
            } header: {
                Text("警用对讲库")
            } footer: {
                Text(ResourcePackKind.police.detailText + "默认关闭，不影响电台/歌曲/NPC 识别。大包也可在电脑上下载 zip 后点「导入」。")
            }

            // 外部下载直链 + 复制按钮：App 内下载失败时，复制直链到
            // Safari/电脑下载 zip，再回本页点「导入」。
            Section {
                directLinkRow(kind: .base, url: ResourcePackConfig.basePackURL)
                directLinkRow(kind: .police, url: ResourcePackConfig.policePackURL)
            } header: {
                Text("下载直链（外部导入用）")
            } footer: {
                Text("复制直链，用 Safari 或电脑下载 zip 并存入「文件」App，再点上方对应资源包的「导入」选择该 zip。警用包约 1.87 GiB，建议 Wi-Fi 下载。")
            }

            Section("存储") {
                LabeledContent(
                    "基础包占用",
                    value: Self.formatBytes(resourcePackManager.diskUsageBytes(for: .base))
                )
                LabeledContent(
                    "警用库占用",
                    value: Self.formatBytes(resourcePackManager.diskUsageBytes(for: .police))
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text("解压目录")
                    Text(AppPaths.resourcePacksDirectory.path)
                        .font(.footnote.monospaced())
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }

            if !ResourcePackConfig.isConfigured {
                Section {
                    Label(
                        "下载地址尚未配置：ResourcePackConfig 中为占位 URL，待资源包托管地址确定后填入并开启。",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundColor(.orange)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ViceBackground())
        .tint(VicePalette.neonPink)
        .navigationTitle("资源包管理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            resourcePackManager.refreshStatesFromDisk()
        }
        .sheet(item: $importingKind) { kind in
            ZipDocumentPicker(kind: kind) { url in
                importingKind = nil
                // 选中文件立即记日志，导入链路任何一步失败都能在诊断页看到。
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 已选择导入文件 \(url.lastPathComponent)")
                resourcePackManager.importPack(kind, from: url)
            } onCancel: {
                importingKind = nil
                DiagnosticLog.shared.logPack("\(kind.displayName) 取消选择导入文件")
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func packRow(kind: ResourcePackKind) -> some View {
        let state = resourcePackManager.state(for: kind)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(kind == .base
                              ? AnyShapeStyle(VicePalette.brandGradient)
                              : AnyShapeStyle(LinearGradient(
                                    colors: [VicePalette.bayCyan, VicePalette.nightPurple],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                    Image(systemName: kind == .base ? "radio.fill" : "shield.lefthalf.filled")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                }
                .frame(width: 52, height: 52)
                .shadow(color: VicePalette.neonPink.opacity(0.25), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 3) {
                    Text(kind.displayName)
                        .font(.headline)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(stateColor(state))
                            .frame(width: 8, height: 8)
                        Text(state.statusText)
                            .font(.subheadline)
                            .foregroundColor(stateColor(state))
                    }
                }
                Spacer()
                packActionButton(kind: kind, state: state)
            }

            switch state {
            case .downloading(let progress), .extracting(let progress), .importing(let progress),
                 .paused(let progress):
                ProgressView(value: progress, total: 1.0)
                    .tint(VicePalette.neonPink)
            default:
                EmptyView()
            }

            // 下载速度 + 剩余时间（V4）。
            if case .downloading = state,
               let info = resourcePackManager.downloadInfo[kind],
               info.totalBytes > 0 {
                HStack(spacing: 12) {
                    Label(Self.formatSpeed(info.bytesPerSecond),
                          systemImage: "arrow.down.circle")
                    if let eta = info.etaSeconds {
                        Label("剩余约 \(Self.formatETA(eta))",
                              systemImage: "timer")
                    }
                    Text("\(Self.formatBytes(info.bytesWritten)) / \(Self.formatBytes(info.totalBytes))")
                }
                .font(.footnote.monospacedDigit())
                .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func packActionButton(kind: ResourcePackKind, state: ResourcePackState) -> some View {
        switch state {
        case .notDownloaded:
            HStack(spacing: 8) {
                Button("下载") {
                    resourcePackManager.download(kind)
                }
                .buttonStyle(.borderedProminent)
                Button("导入") {
                    importingKind = kind
                }
                .buttonStyle(.bordered)
            }
        case .downloading:
            HStack(spacing: 8) {
                Button("暂停") {
                    resourcePackManager.pauseDownload(kind)
                }
                .buttonStyle(.bordered)
                Button("取消", role: .destructive) {
                    resourcePackManager.cancelDownload(kind)
                }
                .buttonStyle(.bordered)
            }
        case .paused:
            HStack(spacing: 8) {
                Button("继续下载") {
                    resourcePackManager.download(kind)
                }
                .buttonStyle(.borderedProminent)
                Button("取消", role: .destructive) {
                    resourcePackManager.cancelDownload(kind)
                }
                .buttonStyle(.bordered)
            }
        case .importing:
            HStack(spacing: 6) { ProgressView(); Text("导入中") }
                .font(.subheadline).foregroundColor(.secondary)
        case .extracting:
            Button("取消", role: .destructive) {
                resourcePackManager.cancelDownload(kind)
            }
            .buttonStyle(.bordered)
        case .ready:
            Menu {
                Button("重新下载") {
                    resourcePackManager.download(kind)
                }
                Button("导入替换") {
                    importingKind = kind
                }
                Button("删除", role: .destructive) {
                    resourcePackManager.deletePack(kind)
                }
            } label: {
                Label("已导入", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
            }
        case .failed:
            HStack(spacing: 8) {
                Button("重试") {
                    resourcePackManager.download(kind)
                }
                .buttonStyle(.borderedProminent)
                Button("导入") {
                    importingKind = kind
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func directLinkRow(kind: ResourcePackKind, url: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(kind.displayName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copiedKind = kind
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        if copiedKind == kind { copiedKind = nil }
                    }
                } label: {
                    Label(copiedKind == kind ? "已复制" : "复制直链",
                          systemImage: copiedKind == kind
                              ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }
            Text(url.absoluteString)
                .font(.footnote.monospaced())
                .foregroundColor(.secondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private func stateColor(_ state: ResourcePackState) -> Color {
        switch state {
        case .ready: return .green
        case .failed: return .red
        case .downloading, .extracting, .importing: return .accentColor
        case .paused: return .orange
        case .notDownloaded: return .secondary
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func formatSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "测速中…" }
        return ByteCountFormatter.string(
            fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    private static func formatETA(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        if total < 3600 { return "\(total / 60) 分 \(total % 60) 秒" }
        return "\(total / 3600) 小时 \(total % 3600 / 60) 分"
    }
}

extension ResourcePackKind: Identifiable {
    var id: String { rawValue }
}

/// UIKit 文档选择器（替代 SwiftUI fileImporter，见 importingKind 注释）。
/// asCopy=false 给安全作用域 URL，importPack 内 start/stop 访问并分块复制带进度。
private struct ZipDocumentPicker: UIViewControllerRepresentable {
    let kind: ResourcePackKind
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.zip, .archive], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(
        _ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            guard let url = urls.first else {
                DiagnosticLog.shared.logPack("文件选择器回调但无文件 URL")
                onCancel()
                return
            }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

struct ResourcePackView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            ResourcePackView()
                .environmentObject(ResourcePackManager())
        }
    }
}
