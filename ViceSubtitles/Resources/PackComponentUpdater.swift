import Foundation
import CryptoKit
import Combine

/// 0.2.0(5)：资源包组件化更新 manifest（离线优先）。
/// 设计目标（Rio 2026-12-23 邮件确认的方向）：
/// - IPA 保持轻量，基础包与警用包仍按现有两个入口下载；
/// - 之后字幕库只更新变了的组件：manifest 逐组件登记版本、大小、SHA-256、地址、最低 App 版本；
/// - 检查失败静默、不强制更新、不要求登录；识别本身完全离线；
/// - 下载后校验整包 SHA-256 与字节数，解压到临时目录，备份旧文件后原子替换，失败自动回滚。
///
/// manifest 示例（发布在 GitHub Release 资产 packs-manifest-v1/manifest.json）：
/// {
///   "schema": 1,
///   "generated_at": "2026-12-23T12:00:00Z",
///   "components": [{
///     "id": "base-music-subtitles", "kind": "base", "lib": "music",
///     "version": "1.4.0", "bytes": 1711176,
///     "sha256": "…", "url": "https://…/music-v1.4.0.zip",
///     "min_app_version": "0.2.0", "notes": "音乐歌词校正"
///   }]
/// }
/// zip 内为相对包根目录的待替换文件（例如 base 组件为 music/subtitles.sqlite、music/manifest.json）。
struct PackComponentManifest: Codable, Equatable {
    var schema: Int?
    var generatedAt: String?
    var components: [PackComponent]

    enum CodingKeys: String, CodingKey {
        case schema
        case generatedAt = "generated_at"
        case components
    }
}

struct PackComponent: Codable, Equatable, Identifiable {
    var id: String
    /// "base" 或 "police"，对应 AppPaths.packDirectory(for:)。
    var kind: String
    var lib: String?
    var version: String
    var bytes: Int64
    var sha256: String
    var url: String
    var minAppVersion: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, lib, version, bytes, sha256, url
        case minAppVersion = "min_app_version"
    }

    var displayName: String {
        switch (kind, lib) {
        case ("base", "music"): return "基础包 · 音乐字幕"
        case ("base", "radio"): return "基础包 · 电台字幕"
        case ("base", "npc"): return "基础包 · NPC 对话"
        case ("police", _): return "警用对讲包"
        default: return "\(kind)/\(lib ?? id)"
        }
    }
}

enum PackComponentInstallState: Equatable {
    case idle
    case checking
    case downloading(component: String, progress: Double)
    case installing(component: String)
    case upToDate
    case failed(String)   // 仅手动点击后展示；静默检查失败不提示

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .idle: return ""
        case .checking: return "正在检查组件更新…"
        case .downloading(let name, let p): return "正在下载 \(name) \(Int(p * 100))%"
        case .installing(let name): return "正在校验并替换 \(name)…"
        case .upToDate: return "字幕库已是最新"
        case .failed(let message): return "更新失败：\(message)"
        }
    }
}

final class PackComponentUpdater: ObservableObject {
    static let shared = PackComponentUpdater()
    static let didInstallNotification = Notification.Name("PackComponentUpdater.didInstall")

    @Published private(set) var available: [PackComponent] = []
    @Published private(set) var state: PackComponentInstallState = .idle
    @Published private(set) var installedVersions: [String: String] = [:]

    private let lastCheckKey = "resourcePacks.componentLastCheckAt"
    private var checkTask: Task<Void, Never>?

    private init() {
        installedVersions = Self.loadInstalledVersions()
    }

    private var installedFileURL: URL {
        AppPaths.resourcePacksDirectory.appendingPathComponent("components-installed.json")
    }

    private static func loadInstalledVersions() -> [String: String] {
        let url = AppPaths.resourcePacksDirectory.appendingPathComponent("components-installed.json")
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveInstalledVersions() {
        guard let data = try? JSONEncoder().encode(installedVersions) else { return }
        try? data.write(to: installedFileURL, options: .atomic)
    }

    /// 静默检查：离线/404/解析失败一律不打扰用户；24 小时内最多自动检查一次。
    func checkIfNeeded(force: Bool = false) {
        guard !state.isBusy else { return }
        if !force, let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 3600 {
            return
        }
        checkTask?.cancel()
        state = .checking
        checkTask = Task { [weak self] in
            guard let self else { return }
            do {
                var request = URLRequest(url: ResourcePackConfig.componentManifestURL)
                request.timeoutInterval = 10
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw NSError(domain: "ViceRadio.PackManifest", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "manifest 暂不可用"])
                }
                let manifest = try JSONDecoder().decode(PackComponentManifest.self, from: data)
                let updates = self.filterApplicable(manifest.components)
                let installed = self.installedVersions
                let pending = updates.filter { installed[$0.id] != $0.version }
                await MainActor.run {
                    self.available = pending
                    self.state = pending.isEmpty
                        ? (force ? .upToDate : .idle)
                        : .idle
                    UserDefaults.standard.set(Date(), forKey: self.lastCheckKey)
                }
            } catch {
                // 离线优先：静默失败，保留本地旧组件与旧流程。
                DiagnosticLog.shared.log("PACK", "组件 manifest 检查跳过：\(error.localizedDescription)")
                await MainActor.run {
                    self.state = force ? .failed("检查失败（可离线使用，稍后再试）：\(error.localizedDescription)") : .idle
                }
            }
        }
    }

    private func filterApplicable(_ components: [PackComponent]) -> [PackComponent] {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return components.filter { comp in
            guard let minVersion = comp.minAppVersion, !minVersion.isEmpty else { return true }
            return Self.compareVersion(appVersion, minVersion) >= 0
        }
    }

    /// 简易语义版本比较（主.次.修订，仅数字）。
    static func compareVersion(_ a: String, _ b: String) -> Int {
        let lhs = a.split(separator: ".").map { Int($0) ?? 0 }
        let rhs = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(lhs.count, rhs.count) {
            let x = i < lhs.count ? lhs[i] : 0
            let y = i < rhs.count ? rhs[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// 只更新变了的组件；逐个下载 → 校验字节数/SHA-256 → 解压 → 备份旧文件 → 原子替换 → 失败回滚。
    func updateAll() {
        guard !state.isBusy, !available.isEmpty else { return }
        let targets = available
        Task { [weak self] in
            guard let self else { return }
            for comp in targets {
                do {
                    try await self.install(comp)
                    await MainActor.run {
                        self.installedVersions[comp.id] = comp.version
                        self.saveInstalledVersions()
                        self.available.removeAll { $0.id == comp.id }
                    }
                } catch {
                    await MainActor.run { self.state = .failed(error.localizedDescription) }
                    return
                }
            }
            await MainActor.run { self.state = .upToDate }
            NotificationCenter.default.post(name: Self.didInstallNotification, object: nil)
        }
    }

    private func install(_ comp: PackComponent) async throws {
        guard let url = URL(string: comp.url) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "组件下载地址无效"])
        }
        await MainActor.run { self.state = .downloading(component: comp.displayName, progress: 0) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 600
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "下载失败（HTTP 非 200）"])
        }
        guard Int64(data.count) == comp.bytes else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "大小校验失败：期望 \(comp.bytes) B，实际 \(data.count) B，旧组件保持不变"])
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest.lowercased() == comp.sha256.lowercased() else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "SHA-256 校验失败，旧组件保持不变"])
        }

        await MainActor.run { self.state = .installing(component: comp.displayName) }
        let kind: ResourcePackKind = comp.kind == "police" ? .police : .base
        let targetRoot = AppPaths.packDirectory(for: kind)
        let fm = FileManager.default
        let workDir = AppPaths.resourcePacksDirectory
            .appendingPathComponent("component-update.tmp", isDirectory: true)
        let extractedDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        let backupDir = workDir.appendingPathComponent("backup", isDirectory: true)
        try? fm.removeItem(at: workDir)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let zipURL = workDir.appendingPathComponent("component.zip")
        try data.write(to: zipURL, options: .atomic)
        _ = try ZipExtractor.validate(zipAt: zipURL)
        try ZipExtractor.extract(zipAt: zipURL, to: extractedDir)

        // 收集待替换文件（相对路径），备份后逐个原子替换；任一步失败回滚全部。
        guard let enumerator = fm.enumerator(at: extractedDir, includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "组件包解压结果为空"])
        }
        var files: [(src: URL, rel: String, dst: URL)] = []
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let rel = String(fileURL.path.dropFirst(extractedDir.path.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty, !rel.contains("..") else { continue }
            files.append((fileURL, rel, targetRoot.appendingPathComponent(rel)))
        }
        guard !files.isEmpty else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "组件包内没有可替换文件"])
        }
        try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        var backedUp: [(backup: URL, original: URL)] = []
        var written: [URL] = []
        do {
            for item in files {
                try fm.createDirectory(at: item.dst.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                if fm.fileExists(atPath: item.dst.path) {
                    let backup = backupDir.appendingPathComponent(item.rel)
                    try fm.createDirectory(at: backup.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    try fm.moveItem(at: item.dst, to: backup)
                    backedUp.append((backup, item.dst))
                }
                let newData = try Data(contentsOf: item.src)
                try newData.write(to: item.dst, options: .atomic)
                written.append(item.dst)
            }
        } catch {
            // 回滚：删除新写文件，把备份移回原位。
            for url in written { try? fm.removeItem(at: url) }
            for pair in backedUp {
                try? fm.createDirectory(at: pair.original.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
                try? fm.moveItem(at: pair.backup, to: pair.original)
            }
            throw error
        }
        DiagnosticLog.shared.log("PACK",
            "组件更新完成：\(comp.displayName) \(comp.version)（替换 \(files.count) 个文件，SHA-256 校验通过）")
    }
}
