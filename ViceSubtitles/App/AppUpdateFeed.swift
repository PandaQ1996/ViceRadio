import Foundation

/// 0.2.4：启动更新检查的版本数据模型与解析纯逻辑（Foundation-only，可被单元测试直接覆盖）。
/// 只认 `vX.Y.Z` 形式的正式版本 tag；资源包镜像 release（packs-*）与带后缀的旧版本 tag 自动忽略。
struct AppUpdateInfo: Equatable, Identifiable {
    let version: String
    let tag: String
    /// Gitee 直链下载地址（IPA）。
    let downloadURL: URL
    /// Gitee Release 页（直链不可用时的兜底入口）。
    let releasePageURL: URL
    var id: String { tag }
}

enum AppUpdateFeed {
    static let giteeRepoURL = "https://gitee.com/PandaQ1996/ViceRadio"
    static let giteeReleasesAPI = URL(
        string: "https://gitee.com/api/v5/repos/PandaQ1996/ViceRadio/releases?page=1&per_page=30")!
    static let githubReleasesAPI = URL(
        string: "https://api.github.com/repos/PandaQ1996/ViceRadio/releases?per_page=30")!

    /// 从 `v0.2.3` 解析出 `0.2.3`；非正式版本（`packs-*`、`v0.2.0-p0.8`、`v0.1.25-26`）返回 nil。
    static func appVersion(fromTag tag: String) -> String? {
        guard tag.hasPrefix("v") else { return nil }
        let v = String(tag.dropFirst())
        let parts = v.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty,
              parts.allSatisfy({ part in
                  !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber }
              }) else { return nil }
        return v
    }

    /// 数字逐段比较（缺失段按 0）。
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

    /// 0.2.5：手动「检查更新」的结果文案（纯逻辑，测试可直接校验）。
    static func manualResultMessage(info: AppUpdateInfo?, reachable: Bool,
                                    current: String) -> String {
        if let info {
            return "发现新版本 \(info.version)（当前 \(current)），点弹窗里的「前往下载」获取 Gitee 直链 IPA。"
        }
        if reachable {
            return "已是最新版本（当前 \(current)）。"
        }
        return "检查更新失败：网络不可用或仓库无法访问，请稍后再试。"
    }

    /// 从 Release 列表 JSON（Gitee / GitHub 同形：数组，含 `tag_name` 与 `assets[].name`）中挑出高于当前版本的最新正式版。
    static func latest(fromReleasesData data: Data, currentVersion: String) -> AppUpdateInfo? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return nil
        }
        var best: (version: String, tag: String, assetName: String?)?
        for release in list {
            guard let tag = release["tag_name"] as? String,
                  let version = appVersion(fromTag: tag) else { continue }
            if let current = best, compareVersion(version, current.version) <= 0 { continue }
            var assetName: String?
            if let assets = release["assets"] as? [[String: Any]] {
                for asset in assets {
                    guard let name = asset["name"] as? String else { continue }
                    if name.lowercased().hasSuffix(".ipa"), name.lowercased().contains("viceradio") {
                        assetName = name
                        break
                    }
                }
            }
            best = (version, tag, assetName)
        }
        guard let best, compareVersion(best.version, currentVersion) > 0 else { return nil }
        // 启动提示固定跳 Gitee 直链下载覆盖安装（国内直连更稳，不依赖 GitHub 连通性）。
        let name = best.assetName ?? "ViceRadio-unsigned-\(best.version).ipa"
        guard let direct = URL(string:
                "\(giteeRepoURL)/releases/download/\(best.tag)/\(name)"),
              let page = URL(string: "\(giteeRepoURL)/releases/tag/\(best.tag)") else {
            return nil
        }
        return AppUpdateInfo(version: best.version, tag: best.tag,
                             downloadURL: direct, releasePageURL: page)
    }
}
