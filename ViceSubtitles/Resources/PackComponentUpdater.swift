import Foundation
import CryptoKit
import Combine

/// 0.2.0(5)：资源包组件化更新 manifest（离线优先）。
/// 0.2.0(6)：按 Lotus 22:26 / 22:35 确认补齐——
/// - 组件 URL 强制 HTTPS；
/// - manifest 独立签名文件 manifest.json.sig（Ed25519，公钥内置 App，签 manifest.json 原始字节）；
/// - 指纹与字幕配对校验（组件 manifest.json 的 id/tracks/cues 必须与声明及已装 fp_index 配对的轨数一致）；
/// - 组件删除清单 delete（替换后删除旧文件，删除项同样先备份可回滚）；
/// - baseline 按「实际已装 manifest 的 tracks/cues」匹配，不假入账；匹配不了宁可提示重下；
/// - 自动检查开关 + 手动检查；
/// - 保留上一版备份（文件 + 清单），支持事后回滚；
/// - 只下版本变了的组件；字节数与 SHA-256 整包校验；失败自动回滚；检查失败静默、不强制、不要求登录。
///
/// manifest 示例（发布在 GitHub Release 资产 packs-manifest-v1/manifest.json）：
/// {
///   "schema": 1,
///   "generated_at": "2026-12-24T00:00:00Z",
///   "baseline": [
///     { "id": "base-music", "kind": "base", "lib": "music", "version": "1.3.0",
///       "tracks": 827, "cues": 33869 }
///   ],
///   "components": [{
///     "id": "base-music", "kind": "base", "lib": "music",
///     "version": "1.4.0", "tracks": 827, "cues": 34120,
///     "bytes": 1711176, "sha256": "…",
///     "url": "https://…/base-music-v1.4.0.zip",
///     "min_app_version": "0.2.0", "delete": ["music/old.bin"], "notes": "音乐歌词校正"
///   }]
/// }
/// 签名文件：同目录 manifest.json.sig，内容为 Ed25519 签名（128 位十六进制，签 manifest.json 原始字节）。
struct PackComponentManifest: Codable, Equatable {
    var schema: Int?
    var generatedAt: String?
    var baseline: [PackComponentBaseline]?
    var components: [PackComponent]

    enum CodingKeys: String, CodingKey {
        case schema
        case generatedAt = "generated_at"
        case baseline
        case components
    }
}

/// baseline：服务器当前完整资源包（基础包/警用包）对应的组件版本与其 manifest 指纹，
/// 仅用于把「盘上实际已装版本」认出来，不直接当已装版本写入。
struct PackComponentBaseline: Codable, Equatable {
    var id: String
    var kind: String
    var lib: String?
    var version: String
    var tracks: Int?
    var cues: Int?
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
    /// 组件 manifest.json 的 tracks/cues（用于指纹与字幕配对校验与已装版本识别）。
    var tracks: Int?
    var cues: Int?
    /// 替换后需删除的旧文件（相对包根目录，如 music/old.bin）。
    var delete: [String]?
    var notes: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, lib, version, bytes, sha256, url, tracks, cues, delete, notes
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

    /// 该组件对应的库标识（manifest.json 的 id）。
    var libraryId: String {
        if let lib, !lib.isEmpty { return lib }
        return kind == "police" ? "police" : id
    }
}

enum PackComponentInstallState: Equatable {
    case idle
    case checking
    case downloading(component: String, progress: Double)
    case installing(component: String)
    case rollingBack(component: String)
    case upToDate
    case failed(String)   // 仅手动点击后展示；静默检查失败不提示

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing, .rollingBack: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .idle: return ""
        case .checking: return "正在检查组件更新…"
        case .downloading(let name, let p): return "正在下载 \(name) \(Int(p * 100))%"
        case .installing(let name): return "正在校验并替换 \(name)…"
        case .rollingBack(let name): return "正在回滚 \(name)…"
        case .upToDate: return "字幕库已是最新"
        case .failed(let message): return "更新失败：\(message)"
        }
    }
}

/// 上一版备份清单（存于 component-backups/<id>/previous/meta.json）。
private struct PackComponentBackupMeta: Codable {
    var componentId: String
    var previousVersion: String
    var backedUpFiles: [String]
    var addedFiles: [String]
    var deletedFiles: [String]
}

final class PackComponentUpdater: ObservableObject {
    static let shared = PackComponentUpdater()
    static let didInstallNotification = Notification.Name("PackComponentUpdater.didInstall")

    /// Ed25519 manifest 验签公钥（raw 32 字节，base64）。
    /// 公钥指纹（SHA-256(raw public key)）= 2ede506d41a49af47e6238b8bbc1af378fe67e752532c4c655dcdaf1554f9390
    static let manifestPublicKeyBase64 = "2BglUtgYk6tMJQ58lFpNylNFIpkNbfNZ1T76olThBPw="

    @Published private(set) var available: [PackComponent] = []
    @Published private(set) var state: PackComponentInstallState = .idle
    @Published private(set) var installedVersions: [String: String] = [:]
    /// 有备份可回滚的组件：id -> 上一版版本号。
    @Published private(set) var backupVersions: [String: String] = [:]
    @Published private(set) var lastCheckedAt: Date?

    /// 0.2.0(6)：自动检查开关（默认开；关闭后不发起任何网络请求）。
    @Published var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: Self.autoCheckKey)
        }
    }

    private static let autoCheckKey = "resourcePacks.componentAutoCheckEnabled"
    private let lastCheckKey = "resourcePacks.componentLastCheckAt"
    private var checkTask: Task<Void, Never>?

    private init() {
        if UserDefaults.standard.object(forKey: Self.autoCheckKey) == nil {
            autoCheckEnabled = true
        } else {
            autoCheckEnabled = UserDefaults.standard.bool(forKey: Self.autoCheckKey)
        }
        installedVersions = Self.loadInstalledVersions()
        lastCheckedAt = UserDefaults.standard.object(forKey: lastCheckKey) as? Date
        backupVersions = Self.loadBackupVersions()
    }

    private static var resourcePacksDirectory: URL { AppPaths.resourcePacksDirectory }
    private static var backupsDirectory: URL {
        resourcePacksDirectory.appendingPathComponent("component-backups", isDirectory: true)
    }

    private var installedFileURL: URL {
        Self.resourcePacksDirectory.appendingPathComponent("components-installed.json")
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

    private static func backupDirectory(for componentId: String) -> URL {
        backupsDirectory.appendingPathComponent(componentId, isDirectory: true)
            .appendingPathComponent("previous", isDirectory: true)
    }

    private static func loadBackupVersions() -> [String: String] {
        let fm = FileManager.default
        guard let ids = try? fm.contentsOfDirectory(atPath: backupsDirectory.path) else { return [:] }
        var result: [String: String] = [:]
        for id in ids {
            let metaURL = backupDirectory(for: id).appendingPathComponent("meta.json")
            if let data = try? Data(contentsOf: metaURL),
               let meta = try? JSONDecoder().decode(PackComponentBackupMeta.self, from: data),
               meta.previousVersion != "unknown" {
                result[id] = meta.previousVersion
            } else {
                result[id] = "上一版"
            }
        }
        return result
    }

    // MARK: - 检查

    /// 静默检查：离线/404/验签失败/解析失败一律不打扰用户；24 小时内最多自动检查一次。
    /// force = true 为手动「检查更新」，失败会给出提示。
    func checkIfNeeded(force: Bool = false) {
        guard !state.isBusy else { return }
        if !force && !autoCheckEnabled { return }
        if !force, let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 3600 {
            return
        }
        checkTask?.cancel()
        state = .checking
        checkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await Self.fetchManifestData()
                let manifest = try JSONDecoder().decode(PackComponentManifest.self, from: data)
                let updates = self.filterApplicable(manifest.components)
                let resolved = self.resolveInstalledVersions(components: updates,
                                                             baseline: manifest.baseline ?? [])
                let pending = self.pendingComponents(updates, installed: resolved)
                await MainActor.run {
                    self.installedVersions.merge(resolved) { _, new in new }
                    self.saveInstalledVersions()
                    self.available = pending
                    self.state = pending.isEmpty ? (force ? .upToDate : .idle) : .idle
                    let now = Date()
                    self.lastCheckedAt = now
                    UserDefaults.standard.set(now, forKey: self.lastCheckKey)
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

    /// 0.2.0(7) 双源：GitHub 主源 + Gitee 镜像（同仓库同名 Release 同路径）。
    /// manifest 结构不变；组件 url 仍是 GitHub 绝对地址，下载失败时自动改拼 Gitee 前缀重试。
    private static func mirrorURL(for url: URL) -> URL? {
        let github = "https://github.com/PandaQ1996/ViceRadio/releases/download/"
        let gitee = "https://gitee.com/PandaQ1996/ViceRadio/releases/download/"
        let s = url.absoluteString
        if s.hasPrefix(github) {
            return URL(string: gitee + String(s.dropFirst(github.count)))
        }
        return nil
    }

    /// 从单一源拉取 manifest.json 与 manifest.json.sig 并验签（失败抛错）。
    private static func fetchManifest(from base: URL) async throws -> Data {
        var request = URLRequest(url: base)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "manifest 暂不可用"])
        }
        let sigURL = base.appendingPathExtension("sig")
        var sigRequest = URLRequest(url: sigURL)
        sigRequest.timeoutInterval = 8
        sigRequest.cachePolicy = .reloadIgnoringLocalCacheData
        let (sigData, sigResponse) = try await URLSession.shared.data(for: sigRequest)
        guard let sigHTTP = sigResponse as? HTTPURLResponse, (200..<300).contains(sigHTTP.statusCode) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "manifest 签名文件缺失，已拒绝更新"])
        }
        try verifySignature(manifestData: data, signatureData: sigData)
        return data
    }

    /// 拉取 manifest：后台并行探测 GitHub 与 Gitee，取「连通且验签通过」中最先返回的源；
    /// 验签、SHA-256 校验规则与单源完全一致，不要求用户挂代理或手动切换。
    private static func fetchManifestData() async throws -> Data {
        let primary = ResourcePackConfig.componentManifestURL
        var sources: [(String, URL)] = [("GitHub", primary)]
        if let mirror = mirrorURL(for: primary) { sources.append(("Gitee", mirror)) }
        let outcome: Result<Data, Error> = await withTaskGroup(of: (String, Result<Data, Error>).self) { group in
            for (name, url) in sources {
                group.addTask {
                    do {
                        return (name, Result<Data, Error>.success(try await fetchManifest(from: url)))
                    } catch {
                        return (name, Result<Data, Error>.failure(error))
                    }
                }
            }
            var firstError: Error?
            while let (name, result) = await group.next() {
                switch result {
                case .success(let data):
                    DiagnosticLog.shared.log("PACK", "manifest 来源=\(name)（双源自动选，验签通过）")
                    group.cancelAll()
                    return .success(data)
                case .failure(let error):
                    if firstError == nil { firstError = error }
                    DiagnosticLog.shared.log("PACK", "manifest 来源=\(name) 失败：\(error.localizedDescription)")
                }
            }
            return .failure(firstError ?? NSError(domain: "ViceRadio.PackManifest", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "manifest 暂不可用"]))
        }
        return try outcome.get()
    }

    /// Ed25519 验签：签 manifest.json 原始字节；签名文件内容为十六进制（允许首尾空白/换行）。
    private static func verifySignature(manifestData: Data, signatureData: Data) throws {
        let text = (String(data: signatureData, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = Data(hexEncoded: text), signature.count == 64 else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "manifest 签名格式无效，已拒绝更新"])
        }
        guard let rawKey = Data(base64Encoded: manifestPublicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "内置验签公钥无效"])
        }
        guard publicKey.isValidSignature(signature, for: manifestData) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "manifest 验签失败，已拒绝更新"])
        }
    }

    // MARK: - 0.2.2（P3）防回滚

    /// 各组件已装过的最高版本（持久化）。低于该版本的签名 manifest 视为降级重放，拒绝。
    private static func versionFloorKey(_ id: String) -> String {
        "packComponents.versionFloor.\(id)"
    }

    private static func versionFloor(for id: String) -> String? {
        UserDefaults.standard.string(forKey: versionFloorKey(id))
    }

    private static func raiseVersionFloor(id: String, version: String) {
        let current = UserDefaults.standard.string(forKey: versionFloorKey(id)) ?? ""
        if current.isEmpty || compareVersion(version, current) > 0 {
            UserDefaults.standard.set(version, forKey: versionFloorKey(id))
        }
    }

    private func filterApplicable(_ components: [PackComponent]) -> [PackComponent] {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return components.filter { comp in
            if let floor = Self.versionFloor(for: comp.id), !floor.isEmpty,
               Self.compareVersion(comp.version, floor) < 0 {
                DiagnosticLog.shared.log("PACK",
                    "组件 \(comp.id) manifest 版本 \(comp.version) 低于已装最高 \(floor)，防降级跳过")
                return false
            }
            guard let minVersion = comp.minAppVersion, !minVersion.isEmpty else { return true }
            // 组件要求的 min_app_version 高于当前 App 版本时跳过；当前版本 >= 要求版本才可用。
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

    // MARK: - baseline / 实际已装版本

    /// 只认盘上实际 manifest（tracks/cues）能对上的版本，不写假入账。
    /// 已有记录保留；无记录时读盘对照 components + baseline：
    /// 匹配到哪条就记哪条版本；匹配不到则不记（由 pendingComponents 视为需更新/重下）。
    private func resolveInstalledVersions(components: [PackComponent],
                                          baseline: [PackComponentBaseline]) -> [String: String] {
        var result = installedVersions
        for comp in components {
            if let known = result[comp.id], !known.isEmpty { continue }
            guard let local = installedFingerprint(for: comp) else { continue }
            var candidates: [PackComponentBaseline] = components
                .filter { $0.id == comp.id }
                .map { PackComponentBaseline(id: $0.id, kind: $0.kind, lib: $0.lib,
                                             version: $0.version, tracks: $0.tracks, cues: $0.cues) }
            candidates += baseline.filter { $0.id == comp.id }
            if let matched = candidates.first(where: { c in
                guard let ct = c.tracks else { return false }
                guard ct == local.tracks else { return false }
                if let cc = c.cues, let lc = local.cues, cc != lc { return false }
                return true
            }) {
                result[comp.id] = matched.version
                Self.raiseVersionFloor(id: comp.id, version: matched.version)
                DiagnosticLog.shared.log("PACK",
                    "组件 \(comp.id) 按盘上实际 manifest 识别为 \(matched.version)（tracks=\(local.tracks) cues=\(local.cues ?? -1)）")
            } else {
                DiagnosticLog.shared.log("PACK",
                    "组件 \(comp.id) 盘上 manifest 与 manifest/baseline 均不匹配（tracks=\(local.tracks) cues=\(local.cues ?? -1)），不记入已装版本")
            }
        }
        for id in Array(result.keys) {
            guard let comp = components.first(where: { $0.id == id }) else { continue }
            if installedFingerprint(for: comp) == nil {
                result.removeValue(forKey: id)
            }
        }
        return result
    }

    private func pendingComponents(_ components: [PackComponent], installed: [String: String]) -> [PackComponent] {
        components.filter { comp in
            if let v = installed[comp.id], !v.isEmpty {
                return v != comp.version
            }
            // 无版本记录：盘上有该库（匹配不到任何版本）→ 提示更新/重下；盘上没有该库 → 等用户先下整包。
            return installedFingerprint(for: comp) != nil
        }
    }

    /// 读取盘上该组件对应库的实际 manifest 指纹（tracks/cues）；库不存在或 manifest 缺失返回 nil。
    private func installedFingerprint(for comp: PackComponent) -> (tracks: Int, cues: Int?)? {
        let kind: ResourcePackKind = comp.kind == "police" ? .police : .base
        let root = AppPaths.packDirectory(for: kind)
        let fm = FileManager.default
        var manifestURL = root.appendingPathComponent(comp.libraryId).appendingPathComponent("manifest.json")
        if comp.kind == "police" {
            manifestURL = root.appendingPathComponent("manifest.json")
        }
        guard fm.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracks = (obj["tracks"] as? NSNumber)?.intValue else {
            return nil
        }
        if let id = obj["id"] as? String, id != comp.libraryId { return nil }
        let cues = (obj["cues"] as? NSNumber)?.intValue
        return (tracks, cues)
    }

    // MARK: - 更新

    /// 只更新变了的组件；逐个下载 → 校验字节数/SHA-256 → 解压 → 配对校验 →
    /// 备份旧文件与删除清单 → 原子替换/删除 → 失败回滚（保留上一版备份可事后回滚）。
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
                        Self.raiseVersionFloor(id: comp.id, version: comp.version)
                        self.saveInstalledVersions()
                        self.available.removeAll { $0.id == comp.id }
                        self.backupVersions = Self.loadBackupVersions()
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
        // 0.2.0(6)：组件 URL 仅接受 HTTPS。
        guard url.scheme?.lowercased() == "https" else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "组件下载地址必须为 HTTPS，已拒绝 \(comp.displayName)"])
        }
        await MainActor.run { self.state = .downloading(component: comp.displayName, progress: 0) }
        // 0.2.0(7) 双源下载：先 GitHub 主源，失败（超时/非 200/网络不可达）自动改拼 Gitee 镜像重试；
        // 字节数与 SHA-256 校验在拿到数据后统一执行，规则不变。
        var downloadURLs: [URL] = [url]
        if let mirror = Self.mirrorURL(for: url) { downloadURLs.append(mirror) }
        var downloaded: Data?
        var lastDownloadError: Error?
        for (index, candidate) in downloadURLs.enumerated() {
            var request = URLRequest(url: candidate)
            request.timeoutInterval = 600
            request.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (chunk, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw NSError(domain: "ViceRadio.PackManifest", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "下载失败（HTTP 非 200）"])
                }
                downloaded = chunk
                if index > 0 {
                    DiagnosticLog.shared.log("PACK", "组件 \(comp.id) 从镜像源 \(candidate.host ?? "-") 下载成功")
                }
                break
            } catch {
                lastDownloadError = error
                DiagnosticLog.shared.log("PACK", "组件 \(comp.id) 下载源 \(candidate.host ?? "-") 失败：\(error.localizedDescription)")
            }
        }
        guard let data = downloaded else {
            throw lastDownloadError ?? NSError(domain: "ViceRadio.PackManifest", code: 3, userInfo: [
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
        let workDir = Self.resourcePacksDirectory
            .appendingPathComponent("component-update.tmp", isDirectory: true)
        let extractedDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        try? fm.removeItem(at: workDir)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let zipURL = workDir.appendingPathComponent("component.zip")
        try data.write(to: zipURL, options: .atomic)
        _ = try ZipExtractor.validate(zipAt: zipURL)
        try ZipExtractor.extract(zipAt: zipURL, to: extractedDir)

        // 收集待替换文件（相对路径），跳过越界路径；conversations.bin 为内置 NPC 上下文，禁止覆盖。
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
            guard Self.isSafeRelativePath(rel) else { continue }
            guard fileURL.lastPathComponent != "conversations.bin" else {
                throw NSError(domain: "ViceRadio.PackManifest", code: 13, userInfo: [
                    NSLocalizedDescriptionKey: "组件包不得包含 conversations.bin，已拒绝"])
            }
            files.append((fileURL, rel, targetRoot.appendingPathComponent(rel)))
        }
        guard !files.isEmpty else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "组件包内没有可替换文件"])
        }

        // 指纹与字幕配对校验：组件内 manifest.json 必须是本库、tracks/cues 与声明一致，
        // 且 tracks 与已装 fp_index 配对的轨数一致（不允许字幕与指纹错配单独更新）。
        try Self.validatePairing(comp: comp, extractedDir: extractedDir, targetRoot: targetRoot)

        // 删除清单校验。
        var deleteRels: [String] = []
        for raw in comp.delete ?? [] {
            let rel = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard Self.isSafeRelativePath(rel) else {
                throw NSError(domain: "ViceRadio.PackManifest", code: 14, userInfo: [
                    NSLocalizedDescriptionKey: "组件删除清单路径非法：\(raw)"])
            }
            guard URL(fileURLWithPath: rel).lastPathComponent != "conversations.bin" else {
                throw NSError(domain: "ViceRadio.PackManifest", code: 15, userInfo: [
                    NSLocalizedDescriptionKey: "组件删除清单不得删除 conversations.bin"])
            }
            deleteRels.append(rel)
        }

        // 永久保留上一版备份（文件 + 清单），用于事后回滚；只保留最近一份。
        let backupRoot = Self.backupDirectory(for: comp.id)
        let backupFilesDir = backupRoot.appendingPathComponent("files", isDirectory: true)
        try? fm.removeItem(at: backupRoot)
        try fm.createDirectory(at: backupFilesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)

        var backedUp: [String] = []
        var written: [String] = []
        do {
            // 1) 备份将被覆盖的旧文件
            for item in files where fm.fileExists(atPath: item.dst.path) {
                let backup = backupFilesDir.appendingPathComponent(item.rel)
                try fm.createDirectory(at: backup.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try fm.moveItem(at: item.dst, to: backup)
                backedUp.append(item.rel)
            }
            // 2) 备份并移除删除清单里的旧文件
            var deleted: [String] = []
            for rel in deleteRels {
                let dst = targetRoot.appendingPathComponent(rel)
                guard fm.fileExists(atPath: dst.path) else { continue }
                let backup = backupFilesDir.appendingPathComponent(rel)
                try fm.createDirectory(at: backup.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try fm.moveItem(at: dst, to: backup)
                backedUp.append(rel)
                deleted.append(rel)
            }
            // 3) 写入新文件
            for item in files {
                try fm.createDirectory(at: item.dst.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                let newData = try Data(contentsOf: item.src)
                try newData.write(to: item.dst, options: .atomic)
                written.append(item.rel)
            }
            // 4) 写备份清单（prev 版本取实际已装记录，不知道则 "unknown"）
            let prevVersion = installedVersions[comp.id] ?? "unknown"
            let meta = PackComponentBackupMeta(
                componentId: comp.id,
                previousVersion: prevVersion,
                backedUpFiles: backedUp,
                addedFiles: written.filter { !backedUp.contains($0) },
                deletedFiles: deleted
            )
            if let metaData = try? JSONEncoder().encode(meta) {
                try? metaData.write(to: backupRoot.appendingPathComponent("meta.json"), options: .atomic)
            }
        } catch {
            // 回滚本次安装：删除新写文件，把备份移回原位。
            Self.rollbackInPlace(written: written, backedUp: backedUp,
                                 backupFilesDir: backupFilesDir, targetRoot: targetRoot)
            try? fm.removeItem(at: backupRoot)
            throw error
        }
        DiagnosticLog.shared.log("PACK",
            "组件更新完成：\(comp.displayName) \(comp.version)（替换 \(files.count) 个文件，删除 \(deleteRels.count) 项，SHA-256 校验通过，已保留上一版备份）")
    }

    private static func rollbackInPlace(written: [String], backedUp: [String],
                                        backupFilesDir: URL, targetRoot: URL) {
        let fm = FileManager.default
        for rel in written {
            try? fm.removeItem(at: targetRoot.appendingPathComponent(rel))
        }
        for rel in backedUp {
            let backup = backupFilesDir.appendingPathComponent(rel)
            let dst = targetRoot.appendingPathComponent(rel)
            guard fm.fileExists(atPath: backup.path) else { continue }
            try? fm.createDirectory(at: dst.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            try? fm.moveItem(at: backup, to: dst)
        }
    }

    // MARK: - 事后回滚

    /// 回滚到上一版（使用安装时保留的备份文件与清单）。
    func rollback(componentId: String) {
        guard !state.isBusy else { return }
        guard let metaData = try? Data(contentsOf: Self.backupDirectory(for: componentId)
            .appendingPathComponent("meta.json")),
              let meta = try? JSONDecoder().decode(PackComponentBackupMeta.self, from: metaData) else {
            return
        }
        let name = available.first { $0.id == componentId }?.displayName ?? componentId
        state = .rollingBack(component: name)
        let kind: ResourcePackKind = componentId.hasPrefix("police") ? .police : .base
        let targetRoot = AppPaths.packDirectory(for: kind)
        let backupRoot = Self.backupDirectory(for: componentId)
        let backupFilesDir = backupRoot.appendingPathComponent("files", isDirectory: true)
        let fm = FileManager.default
        for rel in meta.addedFiles {
            try? fm.removeItem(at: targetRoot.appendingPathComponent(rel))
        }
        for rel in meta.backedUpFiles {
            let backup = backupFilesDir.appendingPathComponent(rel)
            let dst = targetRoot.appendingPathComponent(rel)
            guard fm.fileExists(atPath: backup.path) else { continue }
            try? fm.createDirectory(at: dst.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            try? fm.removeItem(at: dst)
            try? fm.moveItem(at: backup, to: dst)
        }
        try? fm.removeItem(at: backupRoot)
        if meta.previousVersion != "unknown", !meta.previousVersion.isEmpty {
            installedVersions[componentId] = meta.previousVersion
        } else {
            installedVersions.removeValue(forKey: componentId)
        }
        saveInstalledVersions()
        backupVersions = Self.loadBackupVersions()
        state = .upToDate
        DiagnosticLog.shared.log("PACK",
            "组件已回滚：\(componentId) → \(meta.previousVersion)（恢复 \(meta.backedUpFiles.count) 项，移除新增 \(meta.addedFiles.count) 项）")
        NotificationCenter.default.post(name: Self.didInstallNotification, object: nil)
    }

    // MARK: - 辅助

    private static func isSafeRelativePath(_ rel: String) -> Bool {
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.contains("..") else { return false }
        return true
    }

    /// 组件包内 manifest.json 的 id/tracks/cues 必须与声明及已装 fp_index 配对。
    private static func validatePairing(comp: PackComponent, extractedDir: URL, targetRoot: URL) throws {
        let fm = FileManager.default
        let lib = comp.libraryId
        let manifestRel = comp.kind == "police" ? "manifest.json" : "\(lib)/manifest.json"
        let dbRel = comp.kind == "police" ? "subtitles.sqlite" : "\(lib)/subtitles.sqlite"
        let manifestURL = extractedDir.appendingPathComponent(manifestRel)
        let dbURL = extractedDir.appendingPathComponent(dbRel)
        guard fm.fileExists(atPath: manifestURL.path),
              let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any] else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 16, userInfo: [
                NSLocalizedDescriptionKey: "组件包缺少 \(manifestRel)，无法校验指纹与字幕配对，已拒绝"])
        }
        guard fm.fileExists(atPath: dbURL.path) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 17, userInfo: [
                NSLocalizedDescriptionKey: "组件包缺少 \(dbRel)，无法校验配对，已拒绝"])
        }
        if let id = manifest["id"] as? String, id != lib {
            throw NSError(domain: "ViceRadio.PackManifest", code: 18, userInfo: [
                NSLocalizedDescriptionKey: "组件 manifest id=\(id) 与声明库 \(lib) 不一致，已拒绝"])
        }
        guard let tracks = (manifest["tracks"] as? NSNumber)?.intValue, tracks > 0 else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 19, userInfo: [
                NSLocalizedDescriptionKey: "组件 manifest 缺少 tracks，无法校验配对，已拒绝"])
        }
        let cues = (manifest["cues"] as? NSNumber)?.intValue
        if let expectedTracks = comp.tracks, expectedTracks != tracks {
            throw NSError(domain: "ViceRadio.PackManifest", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "组件 tracks=\(tracks) 与 manifest 声明 \(expectedTracks) 不一致，已拒绝"])
        }
        if let expectedCues = comp.cues, let cues, expectedCues != cues {
            throw NSError(domain: "ViceRadio.PackManifest", code: 21, userInfo: [
                NSLocalizedDescriptionKey: "组件 cues=\(cues) 与 manifest 声明 \(expectedCues) 不一致，已拒绝"])
        }
        // 与已装 fp_index 配对的轨数一致（fp_index 不被组件更新，tracks 必须不变）。
        let installedManifestURL = comp.kind == "police"
            ? targetRoot.appendingPathComponent("manifest.json")
            : targetRoot.appendingPathComponent(lib).appendingPathComponent("manifest.json")
        if let installedData = try? Data(contentsOf: installedManifestURL),
           let installedObj = try? JSONSerialization.jsonObject(with: installedData) as? [String: Any],
           let installedTracks = (installedObj["tracks"] as? NSNumber)?.intValue,
           installedTracks != tracks {
            throw NSError(domain: "ViceRadio.PackManifest", code: 22, userInfo: [
                NSLocalizedDescriptionKey: "组件 tracks=\(tracks) 与已装指纹索引配对的轨数 \(installedTracks) 不一致，不单独更新此组件"])
        }
    }
}

private extension Data {
    /// 十六进制字符串转 Data（允许大小写；奇数长度/非法字符返回 nil）。
    init?(hexEncoded string: String) {
        let chars = Array(string)
        guard chars.count % 2 == 0, !chars.isEmpty else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let hi = Data.hexValue(chars[index]),
                  let lo = Data.hexValue(chars[index + 1]) else { return nil }
            bytes.append((hi << 4) | lo)
            index += 2
        }
        self.init(bytes)
    }

    private static func hexValue(_ c: Character) -> UInt8? {
        guard let scalar = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return nil }
        switch scalar {
        case "0"..."9": return UInt8(scalar.value - 48)
        case "a"..."f": return UInt8(scalar.value - 87)
        case "A"..."F": return UInt8(scalar.value - 55)
        default: return nil
        }
    }
}
