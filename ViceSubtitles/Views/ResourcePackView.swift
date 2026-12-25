import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 资源包管理页：基础包下载/解压进度、警用库可选下载（二期，默认关）。
/// 2026-12-21 恢复外部文件导入：已下载的 zip 可直接选文件导入。
struct ResourcePackView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var resourcePackManager: ResourcePackManager
    @ObservedObject private var componentUpdater = PackComponentUpdater.shared
    /// 已点导入、等待系统复制所选文件（asCopy 复制阶段无进度 API，
    /// 回调前只能显示等待提示，防误以为没反应而取消/退出）。
    @State private var awaitingImportKind: ResourcePackKind?
    /// 0.2.4：等待复制看门狗令牌——选到文件/取消/超时都会让旧令牌失效。
    @State private var importWatchToken: UUID?
    /// 0.2.4：等待超时（180 秒未收到系统回调）后解除等待提示并给出下一步指引，
    /// 避免一直转圈、没有任何报错（玩家只能杀进程）。
    @State private var importCopyTimedOutKind: ResourcePackKind?

    /// 主题色（20）：浅色时压暗（相对亮度 ≤0.10，同 ContentView
    /// accentOnBackground 阈值）——海湾青/落日橙原色在浅底 Form 上
    /// 作 tint、状态字、info 图标对比不足看不清；深色用原色。
    /// 本页所有主题色出现处（tint/图标/描边/进度/状态/图标渐变首色/
    /// 阴影）统一走此值；bayCyan/nightPurple 品牌渐变色非主题色，不动。
    private var accentOnBackground: Color {
        colorScheme == .light
            ? ViceColorContrast.darkened(settings.accentTheme.color,
                                         maxLuminance: 0.10)
            : settings.accentTheme.color
    }

    var body: some View {
        Form {
            Section {
                packRow(kind: .base)
                baseSubPackRows
                infoCard(ResourcePackKind.base.detailText
                         + "0.2.0(8) 起拆成音乐/电台/NPC 三包下载（单包 32–67 MB，逐包 SHA-256 校验、解压后合并）；已安装且版本一致的库自动跳过不重下。已有旧版 base_packs.zip 文件时，仍可点「从文件导入」直接导入。")
                warningGroup(
                    "选中文件后系统会先复制约 150MB 文件，可能等待数十秒，期间不要取消或退出，复制完成后会自动开始导入并显示进度。")
            } header: {
                Text("基础资源包")
            }

            // 0.1.25 字幕增量 v1.3.0（纯字幕；独立 Release 资产 packs-v1.3.0）。
            Section {
                incrementRow
                infoCard("只整文件替换 music/subtitles.sqlite：827 轨不变，cue 32,797 → 33,869（净增 1,072，校正 43 首歌的歌词/时间轴），下载仅约 1.7 MB。不重下基础包、更不重下 1.83 GiB 警用包；指纹索引 fp_index 不变。安装采用原子替换，失败保留旧字幕库。")
            } header: {
                Text("字幕增量 v1.3.0")
            }

            // 0.2.0(5) 组件化更新：只下变了的组件；检查失败静默、不强制、不要求登录。
            // 0.2.0(6)：自动检查开关 + 手动检查 + 事后回滚。
            Section {
                Toggle("自动检查组件更新", isOn: $componentUpdater.autoCheckEnabled)
                Button {
                    componentUpdater.checkIfNeeded(force: true)
                } label: {
                    Label("检查更新", systemImage: "arrow.clockwise")
                }
                .disabled(componentUpdater.state.isBusy)
                if !componentUpdater.available.isEmpty {
                    ForEach(componentUpdater.available) { comp in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(comp.displayName) → \(comp.version)")
                                .font(.subheadline.weight(.semibold))
                            Text("约 \(ByteCountFormatter.string(fromByteCount: comp.bytes, countStyle: .file))")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                if !componentUpdater.state.statusText.isEmpty {
                    Text(componentUpdater.state.statusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                if !componentUpdater.available.isEmpty {
                    Button {
                        componentUpdater.updateAll()
                    } label: {
                        Label("更新变了的组件", systemImage: "arrow.down.circle")
                    }
                    .disabled(componentUpdater.state.isBusy)
                }
                if !componentUpdater.backupVersions.isEmpty {
                    ForEach(componentUpdater.backupVersions.keys.sorted(), id: \.self) { id in
                        Button {
                            componentUpdater.rollback(componentId: id)
                        } label: {
                            Label("回滚 \(id) 到上一版（\(componentUpdater.backupVersions[id] ?? "上一版")）",
                                  systemImage: "arrow.uturn.backward")
                        }
                        .disabled(componentUpdater.state.isBusy)
                    }
                }
                infoCard("只下载版本变了的字幕库组件（HTTPS 下载、manifest 验签、整包 SHA-256 校验、指纹与字幕配对校验、删除清单、备份旧文件后原子替换，失败自动回滚并保留上一版可回滚）。识别本身完全离线；关闭自动检查后不发起网络请求，检查失败不会提示或阻断使用，不要求登录。")
            } header: {
                Text("字幕库组件更新")
            }

            Section {
                Toggle("启用警用对讲库", isOn: $resourcePackManager.policePackEnabled)
                packRow(kind: .police)
                    .disabled(!resourcePackManager.policePackEnabled)
                    .opacity(resourcePackManager.policePackEnabled ? 1.0 : 0.5)
                // 0.2.0(7)：警用包 1.83 GiB 不上 Gitee，GitHub 下载不动时可用夸克网盘手动下载后外部导入。
                if let quark = URL(string: "https://pan.quark.cn/s/30cf0990d4a6") {
                    Link(destination: quark) {
                        Label("夸克网盘下载警用包（手动下载后从「从文件导入」选择 police_pack.zip）",
                              systemImage: "link")
                            .font(.footnote.weight(.semibold))
                    }
                }
                infoCard(ResourcePackKind.police.detailText
                         + "默认关闭，不影响电台/歌曲/NPC 识别。支持暂停与断点续传，已下部分不会丢；若下载链接过期（HTTP 618），会自动换新链接从断点续传，不会整包重下。下载时请保持 App 在前台。已有 police_pack.zip 时点「从文件导入」选择。")
                warningGroup(
                    "选中文件后系统会先复制约 1.9–2.0 GB 文件（警用包上游原始版约 2.01 GB、App 打包版约 1.97 GB，按实际所选文件大小复制并预留空间），可能等待数十秒，期间不要取消或退出，复制完成后会自动开始导入并显示进度。警用包支持上游原始版与 App 重新打包版（按内容校验）；若选择文件没反应，请把 zip 先存到「文件」App 后重新点「从文件导入」。")
            } header: {
                Text("警用对讲库")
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
        .tint(accentOnBackground)
        .navigationTitle("资源包管理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            resourcePackManager.refreshStatesFromDisk()
            // 0.1.9：进页面不自动扫描/导入 Documents，防闪退循环；
            // 兜底通道改为下方手动按钮触发。
            // 0.2.0(6)：静默检查组件 manifest（离线/失败不打扰，24 小时内最多一次；可关闭自动检查）。
            componentUpdater.checkIfNeeded()
        }
    }

    /// 0.1.25 字幕增量行：状态 + 安装按钮（下载/校验/替换期间显示进度指示）。
    @ViewBuilder
    private var incrementRow: some View {
        let state = resourcePackManager.incrementState
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: ViceRadius.control, style: .continuous)
                    .fill(LinearGradient(colors: [VicePalette.neonPink, VicePalette.nightPurple],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text("歌曲字幕增量包（约 1.7 MB）")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 6) {
                    switch state {
                    case .installed:
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(VicePalette.palmGreen)
                    case .failed:
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    case .downloading, .installing:
                        ProgressView().controlSize(.mini)
                    default:
                        Circle().fill(Color.secondary).frame(width: 7, height: 7)
                    }
                    Text(state.statusText)
                        .font(.footnote)
                        .foregroundColor(stateColor(for: state))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            switch state {
            case .downloading, .installing:
                EmptyView()
            case .installed:
                EmptyView()
            case .failed:
                Button("重试") { resourcePackManager.installMusicIncrement() }
                    .buttonStyle(.bordered)
            case .idle:
                Button("安装增量") { resourcePackManager.installMusicIncrement() }
                    .buttonStyle(.borderedProminent)
                    .disabled(resourcePackManager.state(for: .base) != .ready)
            }
        }
        .padding(.vertical, 2)
    }

    private func stateColor(for state: IncrementInstallState) -> Color {
        switch state {
        case .installed: return VicePalette.palmGreen
        case .failed: return .orange
        case .downloading, .installing: return secondaryOrAccent
        default: return .secondary
        }
    }

    private var secondaryOrAccent: Color { accentOnBackground }

    /// 说明 info 卡：原 section footer 的常规说明拆到此处，
    /// 语义图标 info.circle.fill + 主题色描边，不再挤在 footer 小字里。
    private func infoCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundColor(accentOnBackground)
            Text(text)
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                .fill(accentOnBackground.opacity(0.08)))
        .overlay(
            RoundedRectangle(cornerRadius: ViceRadius.card, style: .continuous)
                .strokeBorder(accentOnBackground.opacity(0.18), lineWidth: 1))
    }

    /// 警告 DisclosureGroup：原 footer 里的警告 emoji 段落拆到此处折叠展示，
    /// 用语义图标 exclamationmark.triangle.fill（橙）替代 emoji。
    private func warningGroup(_ text: String) -> some View {
        DisclosureGroup {
            Text(text)
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        } label: {
            Label("导入注意事项", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.orange)
        }
        .tint(.orange)
    }

    /// 选文件导入：由 UIKit 真正模态弹出选择器（见文件末尾 ZipImportPicker）。
    private func startImport(kind: ResourcePackKind) {
        awaitingImportKind = kind
        importCopyTimedOutKind = nil
        let token = UUID()
        importWatchToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
            guard awaitingImportKind == kind, importWatchToken == token else { return }
            awaitingImportKind = nil
            importWatchToken = nil
            importCopyTimedOutKind = kind
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 等待系统复制所选文件超过 180 秒，已解除等待提示")
        }
        ZipImportPicker.present(kind: kind, onPick: { url in
            importWatchToken = nil
            awaitingImportKind = nil
            resourcePackManager.importPack(kind, from: url)
        }, onCancel: {
            importWatchToken = nil
            awaitingImportKind = nil
        })
    }

    /// 0.2.3：包图标（基础包 / 警用包）抽成独立视图，iPhone 窄屏行内复用。
    private func packIcon(kind: ResourcePackKind) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: ViceRadius.control, style: .continuous)
                .fill(kind == .base
                      ? AnyShapeStyle(LinearGradient(
                            colors: [accentOnBackground, VicePalette.bayCyan],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                      : AnyShapeStyle(LinearGradient(
                            colors: [VicePalette.bayCyan, VicePalette.nightPurple],
                            startPoint: .topLeading, endPoint: .bottomTrailing)))
            Image(systemName: kind == .base ? "radio.fill" : "shield.lefthalf.filled")
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: 52, height: 52)
        .shadow(color: accentOnBackground.opacity(0.25), radius: 8, y: 3)
    }

    @ViewBuilder
    private func packRow(kind: ResourcePackKind) -> some View {
        let state = resourcePackManager.state(for: kind)
        // 0.2.3：iPhone 窄屏把操作按钮放到标题行下方，避免「下载 / 从文件导入 / 取消」
        // 与图标、标题挤在同一行导致溢出或标题被压缩。
        let stacked = ViceDeviceLayout.isPhone
        VStack(alignment: .leading, spacing: 10) {
            if stacked {
                HStack(spacing: 12) {
                    packIcon(kind: kind)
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
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    packActionButton(kind: kind, state: state)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 14) {
                    packIcon(kind: kind)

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
            }

            switch state {
            case .downloading(let progress), .importing(let progress),
                 .extracting(let progress), .paused(let progress):
                ProgressView(value: progress, total: 1.0)
                    .tint(accentOnBackground)
            default:
                EmptyView()
            }

            // 系统复制所选文件阶段（asCopy）：无进度可报，显示等待提示。
            if awaitingImportKind == kind {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(kind == .police
                         ? "等待系统复制所选文件（约 1.9–2.0 GB，本机文件通常数十秒，云盘/外置存储可能更久），请不要取消或退出…"
                         : "等待系统复制所选文件（约 150MB，可能需要数十秒），请不要取消或退出…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.orange)
                }
            } else if importCopyTimedOutKind == kind {
                // 0.2.4：超时后不再无限转圈，明确告知并给出可执行的下一步。
                Label("等待系统复制超时（3 分钟未收到系统完成回调）。请返回上一页重新进入后再点「从文件导入」；若所选 zip 在 iCloud 云盘 / 网盘 / 外置存储，请先下载到本机「文件」App 再选。已就绪的旧包不受影响。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 下载/导入速度 + 剩余时间（V4，导入复用同一信息行）。
            if isTransferring(state),
               let info = resourcePackManager.downloadInfo[kind],
               info.totalBytes > 0 {
                HStack(spacing: 12) {
                    Label(Self.formatSpeed(info.bytesPerSecond),
                          systemImage: isImporting(state)
                              ? "square.and.arrow.down" : "arrow.down.circle")
                    if let eta = info.etaSeconds {
                        Label("剩余约 \(Self.formatETA(eta))",
                              systemImage: "timer")
                    }
                    Text("\(Self.formatBytes(info.bytesWritten)) / \(Self.formatBytes(info.totalBytes))")
                }
                .font(.footnote.monospacedDigit())
                .foregroundColor(.secondary)
                // 0.2.3：iPhone 窄屏三项信息一行放不下时等比缩小，不截断数字。
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            }
        }
        .padding(.vertical, 4)
    }

    private func isImporting(_ state: ResourcePackState) -> Bool {
        if case .importing = state { return true }
        return false
    }

    private func isTransferring(_ state: ResourcePackState) -> Bool {
        switch state {
        case .downloading, .importing: return true
        default: return false
        }
    }

    /// 0.2.0(8) 基础包三包明细：每包安装/下载状态与进度（已装库不重下）。
    @ViewBuilder
    private var baseSubPackRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(ResourcePackConfig.baseSubPacks, id: \.lib) { pack in
                let installed = resourcePackManager.isBaseSubPackInstalled(pack)
                let progress = resourcePackManager.baseSubPackProgress(for: pack.lib)
                HStack(spacing: 8) {
                    Image(systemName: installed ? "checkmark.circle.fill"
                                                : (progress != nil ? "arrow.down.circle.fill"
                                                                   : "circle.dotted"))
                        .foregroundColor(installed ? .green : accentOnBackground)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(pack.displayName) \(pack.version)")
                            .font(.footnote.weight(.semibold))
                        Text(installed
                             ? "已安装 \(Self.formatBytes(pack.bytes))"
                             : (progress.map { "已下载 \(Int(($0 * 100).rounded()))% · \(Self.formatBytes(pack.bytes))" }
                                ?? "待下载 \(Self.formatBytes(pack.bytes))"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 6)
                    if !installed, let progress {
                        ProgressView(value: min(max(progress, 0), 1), total: 1)
                            .frame(width: 70)
                            .tint(accentOnBackground)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func importButton(kind: ResourcePackKind) -> some View {
        Button("从文件导入") {
            startImport(kind: kind)
        }
        .buttonStyle(.bordered)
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
                importButton(kind: kind)
            }
        case .needsUpdate:
            HStack(spacing: 8) {
                Button("更新") {
                    resourcePackManager.download(kind)
                }
                .buttonStyle(.borderedProminent)
                importButton(kind: kind)
            }
        case .importing:
            Button("取消", role: .destructive) {
                resourcePackManager.cancelImport(kind)
            }
            .buttonStyle(.bordered)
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
        case .paused(let progress):
            HStack(spacing: 8) {
                Button(progress >= 1 ? "开始解压" : "继续下载") {
                    resourcePackManager.download(kind)
                }
                .buttonStyle(.borderedProminent)
                importButton(kind: kind)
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
                Button("从文件导入") {
                    startImport(kind: kind)
                }
                Button("删除", role: .destructive) {
                    resourcePackManager.deletePack(kind)
                }
            } label: {
                Label("已就绪", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
            }
        case .failed:
            HStack(spacing: 8) {
                Button("重试") {
                    // 失败后重试从 partial 已下字节 Range 续传；
                    // 导入/解压失败且完整文件在盘时直接再试解压。
                    resourcePackManager.retryDownload(kind)
                }
                .buttonStyle(.borderedProminent)
                importButton(kind: kind)
            }
        }
    }

    private func stateColor(_ state: ResourcePackState) -> Color {
        switch state {
        case .ready: return .green
        case .failed: return .red
        case .downloading, .importing, .extracting: return accentOnBackground
        case .paused: return .orange
        case .notDownloaded: return .secondary
        case .needsUpdate: return .orange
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

/// 资源包 zip 文件选择器：由 UIKit 真正模态 present 弹出。
///
/// 此前两版分别用 SwiftUI `.fileImporter`、以及把
/// `UIDocumentPickerViewController` 当 `UIViewControllerRepresentable`
/// 塞进 `.sheet(item:)`。两者都是被 SwiftUI 当作子控制器嵌入，
/// 真机（iPadOS 16.6）上表现为：选择器能弹出，但选中文件后
/// `didPickDocumentsAt` 不回调——不导入、不报错、诊断日志一行都没有，
/// 看起来就是「点了没反应」；取消走另一条路径，反而正常。
/// 现改为找到最顶层 UIViewController，做真正的 present。
final class ZipImportPicker: NSObject, UIDocumentPickerDelegate {
    /// 强持有当前选择器：delegate 是 weak，且避免连点两次时
    /// 前一个选择器被释放导致回调丢失。
    private static var active: ZipImportPicker?

    private let kind: ResourcePackKind
    private let onPick: (URL) -> Void
    private let onCancel: () -> Void

    private init(kind: ResourcePackKind, onPick: @escaping (URL) -> Void,
                 onCancel: @escaping () -> Void) {
        self.kind = kind
        self.onPick = onPick
        self.onCancel = onCancel
    }

    static func present(kind: ResourcePackKind, onPick: @escaping (URL) -> Void,
                        onCancel: @escaping () -> Void = {}) {
        guard active == nil else {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 文件选择器已在展示，忽略重复点击")
            onCancel()
            return
        }
        let picker = ZipImportPicker(kind: kind, onPick: onPick, onCancel: onCancel)
        active = picker
        picker.start()
    }

    private func start() {
        guard let presenter = Self.topViewController() else {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 导入失败：找不到可弹出文件选择器的页面")
            // 0.2.4：必须回调 onCancel，否则页面上的「等待系统复制」提示会永久残留。
            onCancel()
            release()
            return
        }
        // asCopy=true（复制/导入模式）：系统把所选 zip 复制进本 App 的
        // tmp 目录，再交回一个普通本地 URL，不依赖安全作用域授权。
        // 0.1.7(8) 用 asCopy=false（原地打开），真机实测选中文件后
        // didPick 永不回调、仅取消回调正常——开权限的授权交还在这台
        // iPadOS 16.6 + 巨魔安装机器上没有发生，故改复制模式。
        // 代价：系统先复制一份（2 GB 需约 2 GB 临时空间，耗时数秒到数十秒，
        // 期间界面似乎没反应属正常）；导入结束后 performImport 会删掉副本。
        // 类型给 .zip + .data：部分下载器存的 zip MIME 不标准，
        // 只认 .zip 会在选择器里灰掉选不了；错文件由大小 + zip 校验拦截。
        // 空间预检：asCopy 先复制一份 zip 进容器，之后解压再占一份，
        // 峰值约 zip + 解压后大小；不足时系统复制可能静默失败，
        // 提前在日志里说清（仍弹出选择器，用户可先清空间再选）。
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let extractedEstimate: Int64 = kind == .police ? 2_216_743_569 : 210_000_000
        let requiredBytes = expected + extractedEstimate + 100_000_000
        if let available = try? AppPaths.documentsDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage, available < requiredBytes {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 导入空间可能不足：需约 "
                + "\(Double(requiredBytes) / 1_000_000_000) GB，可用约 "
                + "\(Double(available) / 1_000_000_000) GB")
        }
        let controller = UIDocumentPickerViewController(
            forOpeningContentTypes: [.zip, .data], asCopy: true)
        controller.delegate = self
        controller.allowsMultipleSelection = false
        // iPad 全屏模态，避开 formSheet/pageSheet 下的回调兼容问题。
        controller.modalPresentationStyle = .fullScreen
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 弹出文件选择器（UIKit 模态 present，asCopy=true 复制模式）")
        presenter.present(controller, animated: true)
    }

    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        // 这行没出现 = 回调没送达，问题在选择器；
        // 出现了 = 问题在 importPack 内部，顺着后续日志看。
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 选择器回调 didPickDocumentsAt，共 \(urls.count) 个 URL")
        guard let url = urls.first else {
            DiagnosticLog.shared.logPack("\(kind.displayName) 选择器回调但 URL 列表为空")
            // 0.2.4：空列表同样视为未选到文件，清掉等待提示。
            onCancel()
            release()
            return
        }
        // 0.2.2（P3）：只记文件名，不把容器/个人目录完整路径写进诊断日志。
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 已选择导入文件 \(url.lastPathComponent)")
        onPick(url)
        release()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        DiagnosticLog.shared.logPack("\(kind.displayName) 取消选择导入文件")
        release()
    }

    /// 异步释放：不在自身回调栈内把 self 释放掉。
    private func release() {
        DispatchQueue.main.async { ZipImportPicker.active = nil }
    }

    /// 最顶层可见控制器：沿 presentedViewController 链走到尽头，
    /// 保证选择器压在最上层，不会被别的页面盖住或呈现失败。
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let ordered = scenes.sorted {
            ($0.activationState == .foregroundActive ? 0 : 1)
                < ($1.activationState == .foregroundActive ? 0 : 1)
        }
        for scene in ordered {
            let windows = scene.windows
            guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first,
                  var top = window.rootViewController else { continue }
            while let presented = top.presentedViewController, !presented.isBeingDismissed {
                top = presented
            }
            return top
        }
        return nil
    }
}

struct ResourcePackView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            ResourcePackView()
                .environmentObject(AppSettings())
                .environmentObject(ResourcePackManager())
        }
    }
}
