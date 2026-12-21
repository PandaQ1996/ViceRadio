import SwiftUI

/// 资源包管理页：基础包下载/解压进度、警用库可选下载（二期，默认关）。
struct ResourcePackView: View {
    @EnvironmentObject private var resourcePackManager: ResourcePackManager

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
                Text(ResourcePackKind.police.detailText + "默认关闭，不影响电台/歌曲/NPC 识别。已下载部分保存在本机，链接过期会自动刷新续传；支持暂停与锁屏后台继续（暂停时当前未下完的一小段会丢弃）。")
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
            case .downloading(let progress), .extracting(let progress),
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
            Button("下载") {
                resourcePackManager.download(kind)
            }
            .buttonStyle(.borderedProminent)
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
                Button("删除", role: .destructive) {
                    resourcePackManager.deletePack(kind)
                }
            } label: {
                Label("已就绪", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
            }
        case .failed:
            Button("重试") {
                // 清旧 resumeData（旧签名链接），保留本机断点续传。
                resourcePackManager.retryDownload(kind)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func stateColor(_ state: ResourcePackState) -> Color {
        switch state {
        case .ready: return .green
        case .failed: return .red
        case .downloading, .extracting: return .accentColor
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

struct ResourcePackView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            ResourcePackView()
                .environmentObject(ResourcePackManager())
        }
    }
}
