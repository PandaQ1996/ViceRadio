import Foundation
import Darwin
import CryptoKit
import UIKit

/// 一个库在磁盘上的文件集合（fp_index.bin + subtitles.sqlite 同目录，
/// npc 另有 conversations.bin）。
struct ResourcePackFiles {
    let library: LibraryKind
    let directory: URL
    let fingerprintIndexURL: URL
    let subtitleDatabaseURL: URL
    /// npc 的 conversations.bin（GSCNV1 对话上下文），其余库为 nil。
    let conversationsURL: URL?
}

/// App 内文件路径约定：资源包解压到 Documents/ResourcePacks/<包名>/。
///
/// base_packs.zip 内部层级已实测（2026-12-20 下载解压验证）：
/// 顶层直接是 {radio,music,npc}/{fp_index.bin, subtitles.sqlite,
/// manifest.json} 共 9 个条目，**不含 conversations.bin**
/// （NPC 对话上下文在基础包中不可用，引擎挂载失败降级属预期）。
/// locatePacks 仍递归查找以容忍上游未来改层级：
/// fp_index.bin，以其所在目录为库目录、同目录 subtitles.sqlite 配对，
/// 库类型优先按路径分量（radio/music/npc/police）判定，
/// 判定不了再读同目录 manifest.json 的 id 字段。
enum AppPaths {
    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    static var resourcePacksDirectory: URL {
        documentsDirectory.appendingPathComponent("ResourcePacks", isDirectory: true)
    }

    static func packDirectory(for kind: ResourcePackKind) -> URL {
        resourcePacksDirectory.appendingPathComponent(kind.directoryName, isDirectory: true)
    }

    /// 基础包三库（radio/music/npc）在磁盘上的定位结果；缺哪库就不含哪库。
    static func locateBasePacks() -> [LibraryKind: ResourcePackFiles] {
        locatePacks(in: packDirectory(for: .base))
    }

    /// 基础包缺失的库（空数组 = 三库齐全、可识别）。
    static var missingBaseLibraries: [LibraryKind] {
        let located = locateBasePacks()
        return [.radio, .music, .npc].filter { located[$0] == nil }
    }

    /// 在 root 下递归定位各库文件（层级容错，见类型注释）。
    static func locatePacks(in root: URL) -> [LibraryKind: ResourcePackFiles] {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }
        // 先收集全部 fp_index.bin，浅层优先（同库多份时取最外层那份）。
        var indexURLs: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "fp_index.bin" {
            indexURLs.append(fileURL)
        }
        indexURLs.sort { $0.pathComponents.count < $1.pathComponents.count }

        var located: [LibraryKind: ResourcePackFiles] = [:]
        for indexURL in indexURLs {
            let directory = indexURL.deletingLastPathComponent()
            let subtitleURL = directory.appendingPathComponent("subtitles.sqlite")
            guard fileManager.fileExists(atPath: subtitleURL.path),
                  let library = libraryKind(forPackDirectory: directory),
                  located[library] == nil else {
                continue
            }
            let installedConversations = directory.appendingPathComponent("conversations.bin")
            // 0.1.25：base 包本身不含 conversations.bin；App 内置从
            // GTA6RadioSubs-0.17.45 IPA 提取的 npc/conversations.bin（GSCNV1，
            // 35,485 轨 / 82,134 cue 与 base npc 库同版），npc 库目录缺该文件时
            // 直接用 bundle 内副本，无需用户替换 143MB 基础包、不重下警用包。
            let bundledConversations = Bundle.main.url(
                forResource: "npc-conversations", withExtension: "bin")
            let conversationsURL: URL? = fileManager.fileExists(atPath: installedConversations.path)
                ? installedConversations
                : (library == .npc ? bundledConversations : nil)
            located[library] = ResourcePackFiles(
                library: library,
                directory: directory,
                fingerprintIndexURL: indexURL,
                subtitleDatabaseURL: subtitleURL,
                conversationsURL: conversationsURL
            )
        }
        return located
    }

    /// 库类型判定：路径分量里最后一个 radio/music/npc/police；
    /// 没有则读同目录 manifest.json 的 id。
    private static func libraryKind(forPackDirectory directory: URL) -> LibraryKind? {
        for component in directory.pathComponents.reversed() {
            if let kind = LibraryKind(rawValue: component) {
                return kind
            }
        }
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String else {
            return nil
        }
        return LibraryKind(rawValue: id)
    }
}

/// 资源包种类：基础包（一期必需）+ 警用库（二期可选，默认关）。
enum ResourcePackKind: String, CaseIterable {
    case base
    case police

    var displayName: String {
        switch self {
        case .base: return "基础资源包"
        case .police: return "警用对讲库"
        }
    }

    var directoryName: String {
        switch self {
        case .base: return "base"
        case .police: return "police"
        }
    }

    var detailText: String {
        switch self {
        case .base:
            return "电台 / 歌曲 / NPC 指纹库与双语字幕库，识别功能必需。三包分别下载（约 143 MiB 合计），解压约 207 MB；已安装的库不重下。"
        case .police:
            return "警察对讲指纹与字幕，上游原始版约 1.87 GiB / App 打包版约 1.83 GiB，解压约 2.22 GB，请预留约 4.6 GB 空间并用 Wi-Fi 下载。"
        }
    }
}

/// 资源包下载地址配置（0.1.19 起：合稿 v1.2.0 + 新轨模板，发布在我们自己的 Release）。
///
/// 来源：上游翻译库 liusihang/GTAVI-LocalizationPlus-Translations v1.2.0
/// （2026-12-16）+ Veyra-LocalizationPlus 2.2.6.1 GameSub 声纹，由 Rio 的
/// 旧 schema 增量包合稿进 packs-v1.0.0：
/// - base_packs.zip（150,161,943 B，解压约 207 MB）：radio 5,109 轨 /
///   33,728 cue（+53 Snapmatic 新轨）、music 827 轨 / 32,797 cue（+29 条
///   mission_edit 剧情歌曲时间轴）、npc 沿用旧包（35,485 轨 / 82,134 cue 不变）。
///   地址沿用 packs-v1.2.0（文件未变）。
/// - police_pack.zip（1,967,568,815 B，解压约 2.22 GB）：police 1,132,246 轨 /
///   1,114,648 cue（+3,944 轨 / +2,455 cue，10-code 译文统一），并在旧包
///   dct/spectral 模板上并入 police-templates-v1.2.0 增量（新 3,944 轨
///   dct 全覆盖 + spectral 2,111 轨），manifest.templates_tracks=1,132,246。
/// 发布页 https://github.com/PandaQ1996/ViceRadio/releases/tag/packs-v1.2.0-tpl
enum ResourcePackConfig {
    static let isConfigured = true
    /// 0.2.2（P3）：GitHub / Gitee 同仓库同 Release 同路径，互为备用源。
    static func mirrorURL(for url: URL) -> URL? {
        let github = "https://github.com/PandaQ1996/ViceRadio/releases/download/"
        let gitee = "https://gitee.com/PandaQ1996/ViceRadio/releases/download/"
        let s = url.absoluteString
        if s.hasPrefix(github) {
            return URL(string: gitee + String(s.dropFirst(github.count)))
        }
        if s.hasPrefix(gitee) {
            return URL(string: github + String(s.dropFirst(gitee.count)))
        }
        return nil
    }

    static let basePackURL = URL(
        string: "https://github.com/PandaQ1996/ViceRadio/releases/download/packs-v1.2.0/base_packs.zip"
    )!
    static let policePackURL = URL(
        string: "https://github.com/PandaQ1996/ViceRadio/releases/download/packs-v1.2.0-tpl/police_pack.zip"
    )!

    static func isConfigured(for kind: ResourcePackKind) -> Bool {
        switch kind {
        case .base: return isConfigured
        case .police: return true
        }
    }

    /// 合稿 zip 字节数（下载完成校验完整性用；须与 Release 资产一致）。
    static func expectedBytes(for kind: ResourcePackKind) -> Int64 {
        switch kind {
        case .base: return 150_161_943
        case .police: return 1_967_568_815
        }
    }

    /// 0.2.1：可接受的外部导入/续传完整包字节数。警用包按上游原始数据验收——
    /// 上游原始版 2,011,477,971 B、GitHub packs-v1.2.0 1,957,398,727 B 与 App 重新打包的
    /// packs-v1.2.0-tpl 1,967,568,815 B 都接受，最终由解压后的 police 库 + dct 模板内容校验兜底。
    static let importableSizes: [ResourcePackKind: [Int64]] = [
        .base: [150_161_943],
        .police: [1_967_568_815, 2_011_477_971, 1_957_398_727],
    ]

    static func isAcceptedPackSize(_ size: Int64, for kind: ResourcePackKind) -> Bool {
        (importableSizes[kind] ?? [expectedBytes(for: kind)]).contains(size)
    }

    /// 旧版本下载文件字节数（packs-v1.0.0 / 0.1.18 的 packs-v1.2.0）：升级后残留的
    /// 旧 partial 不能给新包 Range 续传（旧 zip 前缀 + 新 zip 后缀 = 坏包），检测到即删重下。
    static let legacyBytes: [ResourcePackKind: [Int64]] = [
        .base: [147_961_270],
        .police: [2_011_477_971, 1_957_398_727],
    ]

    /// 各库内容版本指纹（manifest.json 的 tracks）：与 0.1.18 内置包一致。
    /// 盘上旧包（v1.0.0：radio 5056 / music 798 / police 1,128,302）版本不符时
    /// 状态显示「需更新」，点更新重新下载新包。
    static let requiredTrackCounts: [ResourcePackKind: [(lib: String, tracks: Int)]] = [
        .base: [("radio", 5109), ("music", 827)],
        .police: [("police", 1_132_246)],
    ]

    /// police 包还要求 dct/spectral 模板覆盖到全部轨（manifest.templates_tracks）。
    /// 0.1.18 下过的 packs-v1.2.0 警频包缺新 3,944 轨模板（无此字段），
    /// 判定版本不符 → 「需更新」重下 packs-v1.2.0-tpl。
    static let requiredTemplateTracks: [String: Int] = [
        "police": 1_132_246,
    ]

    /// 读取已安装库里某库的 manifest.json（支持 base 的 <lib>/manifest.json
    /// 与 police 平铺在包根的 manifest.json；找不到返回 nil）。
    static func installedManifest(at root: URL, lib: String) -> [String: Any]? {
        let fm = FileManager.default
        var candidates: [URL] = [
            root.appendingPathComponent(lib).appendingPathComponent("manifest.json"),
            root.appendingPathComponent("manifest.json"),
        ]
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                  options: [.skipsHiddenFiles]) {
            for case let u as URL in en where u.lastPathComponent == "manifest.json" {
                if !candidates.contains(u) { candidates.append(u) }
            }
        }
        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? String, id == lib else { continue }
            return obj
        }
        return nil
    }

    /// 读取已安装库里某库 manifest.json 的 tracks。
    static func installedTrackCount(at root: URL, lib: String) -> Int? {
        (installedManifest(at: root, lib: lib)?["tracks"] as? NSNumber)?.intValue
    }

    /// 0.2.1：上游原始警用包（未重新打包）的轨数基线。导入上游原始警用包时只按内容
    /// （police 库 + dct 模板文件齐全，见 extractAndVerify）与上游轨数校验，不再用自打包的
    /// 字节数或 templates_tracks 全覆盖字段把它拦下。
    static let upstreamPoliceMinTracks = 1_128_302

    /// 已安装版本是否与当前内置期望一致（tracks 指纹全匹配，且带新轨模板）。
    static func installedVersionMatches(at root: URL, kind: ResourcePackKind) -> Bool {
        if kind == .police {
            guard let man = installedManifest(at: root, lib: "police") else { return true }
            guard let got = (man["tracks"] as? NSNumber)?.intValue else { return true }
            return got >= upstreamPoliceMinTracks
        }
        guard let reqs = requiredTrackCounts[kind] else { return true }
        for req in reqs {
            guard let man = installedManifest(at: root, lib: req.lib),
                  let got = (man["tracks"] as? NSNumber)?.intValue,
                  got == req.tracks else { return false }
            if let tplReq = requiredTemplateTracks[req.lib] {
                let tpl = (man["templates_tracks"] as? NSNumber)?.intValue ?? 0
                if tpl != tplReq { return false }
            }
        }
        return true
    }

    static func url(for kind: ResourcePackKind) -> URL {
        switch kind {
        case .base: return basePackURL
        case .police: return policePackURL
        }
    }

    // MARK: - 0.1.25 字幕增量 v1.3.0（纯字幕，单独 Release 资产 packs-v1.3.0）

    /// 增量包地址（Release packs-v1.3.0 资产，约 1.7 MB）：只替换
    /// base/music/subtitles.sqlite（827 轨 / 32,797→33,869 cue，43 首歌校正），
    /// fp_index 与警用 1.83 GiB 包均不动、不重下。
    static let musicIncrementURL = URL(
        string: "https://github.com/PandaQ1996/ViceRadio/releases/download/packs-v1.3.0/increment-v1.3.0.zip"
    )!
    /// increment-v1.3.0.zip 精确字节数与 SHA-256（下载后校验，防坏包）。
    static let musicIncrementBytes: Int64 = 1_711_176
    static let musicIncrementSHA256 =
        "e60f7155cb2dbe36635c6d65279b12eec6da3b55a2d66c43f55a41853b5551fc"
    /// 增量内 music/manifest.json 的期望值（校验解压产物）。
    static let musicIncrementTracks = 827
    static let musicIncrementCues = 33_869

    // MARK: - 0.2.0(5) 组件化更新 manifest（字幕库后续增量推送入口）

    /// 组件 manifest（逐组件登记版本/大小/SHA-256/下载地址/最低 App 版本）。
    /// 离线优先：未发布或网络失败时静默跳过，不影响现有两个下载入口与离线识别。
    static let componentManifestURL = URL(
        string: "https://github.com/PandaQ1996/ViceRadio/releases/download/packs-manifest-v1/manifest.json"
    )!

    // MARK: - 0.2.0(8) 基础包三包（按库拆分，Gitee 可直连）

    /// 基础包按库拆成三包（music / radio / npc），单包均 < 100 MB 可放 Gitee
    /// （旧 base_packs.zip 150 MB 超 Gitee 单文件上限）。App 端逐包下载 →
    /// SHA-256 校验 → 解压 → 合并到 ResourcePacks/base/<lib>/；已装库不重下。
    /// 发布页 https://gitee.com/PandaQ1996/ViceRadio/releases/tag/packs-v1.2.0
    struct BaseSubPack {
        let lib: String
        let displayName: String
        let version: String
        let url: URL
        let bytes: Int64
        let sha256: String
        let tracks: Int
        let cues: Int
    }

    static let baseSubPacks: [BaseSubPack] = [
        BaseSubPack(
            lib: "music", displayName: "音乐库（歌曲歌词）", version: "v1.3.0",
            url: URL(string: "https://gitee.com/PandaQ1996/ViceRadio/releases/download/packs-v1.2.0/base-music-full-v1.3.0.zip")!,
            bytes: 50_327_185,
            sha256: "af08f935baaed106435050cf8eafb82b4f6a5637282679105fa7ff106f73a2da",
            tracks: 827, cues: 33_869),
        BaseSubPack(
            lib: "radio", displayName: "电台库（节目/广告/串场）", version: "v1.2.0",
            url: URL(string: "https://gitee.com/PandaQ1996/ViceRadio/releases/download/packs-v1.2.0/base-radio-full-v1.2.0.zip")!,
            bytes: 32_532_886,
            sha256: "d36dbb84bc26c02c7531845d390c1da95c6a8f3c165c777f7002e883002fc75b",
            tracks: 5109, cues: 33_728),
        BaseSubPack(
            lib: "npc", displayName: "NPC 路人对话库", version: "v1.2.0",
            url: URL(string: "https://gitee.com/PandaQ1996/ViceRadio/releases/download/packs-v1.2.0/base-npc-full-v1.2.0.zip")!,
            bytes: 67_345_340,
            sha256: "bebf398751c25999f1acc1b23925add5f0e7c94206dc129eeee0175cfe83d785",
            tracks: 35_485, cues: 82_134),
    ]

    static var baseSubPacksTotalBytes: Int64 {
        baseSubPacks.reduce(0) { $0 + $1.bytes }
    }
}

/// 0.1.25 字幕增量 v1.3.0 安装状态（仅 music 字幕库，整文件原子替换）。
enum IncrementInstallState: Equatable {
    case idle
    case downloading
    case installing
    case installed
    case failed(String)

    var statusText: String {
        switch self {
        case .idle: return "未安装（当前为 v1.2.0 字幕）"
        case .downloading: return "下载中…"
        case .installing: return "校验并替换字幕库…"
        case .installed: return "已安装 v1.3.0 字幕（下次开始识别生效）"
        case .failed(let message): return "失败：\(message)"
        }
    }

    var isBusy: Bool {
        switch self {
        case .downloading, .installing: return true
        default: return false
        }
    }
}

enum ResourcePackState: Equatable {
    case notDownloaded
    case downloading(progress: Double)
    /// 已暂停，partial 已下字节在盘上，继续时 Range 续传。
    case paused(progress: Double)
    /// 从文件导入：流式复制中（2026-12-21 恢复外部导入）。
    case importing(progress: Double)
    case extracting(progress: Double)
    case ready
    /// 盘上有旧版资源包（库文件齐全但 manifest.tracks 低于当前期望）：
    /// 提示重新下载新包（v1.2.0），旧包在下载解压完成后才被替换。
    case needsUpdate
    case failed(message: String)

    var isBusy: Bool {
        switch self {
        case .downloading, .importing, .extracting: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .notDownloaded: return "未下载"
        case .downloading(let progress): return "下载中 \(Int(progress * 100))%"
        case .importing(let progress): return "导入中 \(Int(progress * 100))%"
        case .paused(let progress):
            return progress >= 1 ? "文件已完整，等待解压"
                : "已暂停 \(Int(progress * 100))%，可继续下载"
        case .extracting(let progress): return "解压中 \(Int(progress * 100))%"
        case .ready: return "已就绪"
        case .needsUpdate: return "需更新到 v1.2.0"
        case .failed(let message): return "失败：\(message)"
        }
    }
}

/// 资源包管理：首次启动下载 base_packs.zip -> 解压 -> 就绪；
/// 警用库为可选开关（二期，默认关），开启后才允许下载。
///
/// 下载用 data task 数据流直写 partial 文件，Range 续传，
/// 618 只换新链不清 partial（见 session 注释）；
/// 解压用 ZipExtractor（系统 Compression 框架，零第三方依赖）。
/// 下载实时信息（速度/剩余时间/字节数），资源包页展示。
struct DownloadProgress: Equatable {
    var fraction: Double = 0
    var bytesWritten: Int64 = 0
    var totalBytes: Int64 = 0
    var bytesPerSecond: Double = 0
    /// 预计剩余秒数，速度未知时 nil。
    var etaSeconds: Double? {
        guard bytesPerSecond > 0, totalBytes > bytesWritten else { return nil }
        return Double(totalBytes - bytesWritten) / bytesPerSecond
    }
}

final class ResourcePackManager: NSObject, ObservableObject {
    /// 各包下载实时信息（速度/ETA），下载中约 4 次/秒刷新。
    @Published private(set) var downloadInfo: [ResourcePackKind: DownloadProgress] = [:]
    @Published private(set) var basePackState: ResourcePackState = .notDownloaded
    @Published private(set) var policePackState: ResourcePackState = .notDownloaded
    /// 0.1.25 字幕增量 v1.3.0 状态 + 安装成功修订号（订阅方重开字幕库）。
    @Published private(set) var incrementState: IncrementInstallState = .idle
    @Published private(set) var subtitleRevision = 0

    /// 警用库可选下载开关（二期），默认关，持久化。
    @Published var policePackEnabled: Bool {
        didSet { UserDefaults.standard.set(policePackEnabled, forKey: Self.policeEnabledKey) }
    }

    private static let policeEnabledKey = "resourcePacks.policeEnabled"

    /// 连续启动未就绪计数（0.1.11 遗留项）：完整文件在盘待
    /// finalize（或上次解压标记残留）却未就绪时，每次启动
    /// +1 并持久化；就绪/删除包时清零。≥2 次判定自动
    /// finalize 陷入循环（如 0.1.8 解压闪退循环）：跳过自动
    /// finalize、清理 .tmp 半成品与标记、置 failed 提示手动
    /// 处理。未下载/下载未完成不计数（正常状态，不误报）。
    private static func notReadyLaunchesKey(
        for kind: ResourcePackKind
    ) -> String {
        "resourcePacks.consecutiveNotReadyLaunches.\(kind.rawValue)"
    }

    private func consecutiveNotReadyLaunches(
        for kind: ResourcePackKind
    ) -> Int {
        UserDefaults.standard.integer(
            forKey: Self.notReadyLaunchesKey(for: kind))
    }

    private func setConsecutiveNotReadyLaunches(
        _ count: Int, for kind: ResourcePackKind
    ) {
        if count > 0 {
            UserDefaults.standard.set(
                count, forKey: Self.notReadyLaunchesKey(for: kind))
        } else {
            UserDefaults.standard.removeObject(
                forKey: Self.notReadyLaunchesKey(for: kind))
        }
    }

    /// 数据流直写下载（2026-12-21 改版）：
    ///
    /// 不用系统 downloadTask 临时文件：真机实证保存临时文件
    /// 报 513，且 stale resumeData 指向已被系统删除的临时文件，
    /// 保存失败整包白下浪费流量。改用 data task 边收边 append
    /// 写 App 容器 partial 文件（partialURL），已下字节永远在盘上：
    /// 暂停/断网/失败都保留 partial，续传用 Range 从 partial
    /// 当前大小继续，每次续传都向 github.com 原链发新请求拿
    /// 新签名跳转；618 只换新链从 partial 续传，绝不清 partial
    /// 整包重下。完成校验大小后进解压（finalizeCompletedPartial）。
    ///
    /// 代价：data task 不能用后台 session（系统只允许 download
    /// task 后台运行），锁屏/切后台下载会暂停，回到前台点继续
    /// 从 partial 续传，不丢已下字节。
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 24 * 3600
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // 0.2.2（P2）：delegate 回主队列串行执行，下载状态字典只在主线程读写，
        // 消除与 UI 线程并发读写 Swift Dictionary 的偶现崩溃。
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// 618 换新链续传上限（手动点下载/重试时清零计数）。
    private static let maxSignatureRetries = 3

    private var activeTasks: [ResourcePackKind: URLSessionDataTask] = [:]
    /// partial 文件 append 写句柄（delegate 队列写、主线程暂停时关，锁保护）。
    private var partialHandles: [ResourcePackKind: FileHandle] = [:]
    private let handleLock = NSLock()
    /// 本次任务已落盘总字节（含续传前 partial 大小）。
    private var receivedBytes: [ResourcePackKind: Int64] = [:]
    /// 618/416 后已安排换新链续传，didComplete 的 cancelled 忽略。
    private var pendingResumeRetry: Set<ResourcePackKind> = []
    /// 正在文件导入的包（主线程登记防连点，后台完成时移除）。
    private var importingKinds: Set<ResourcePackKind> = []
    /// 本次运行已尝试过的 Documents 免选择器导入源（路径），
    /// 避免失败后每次刷新都自动重试同一文件。
    private var manualImportAttempted: Set<String> = []
    private var consecutiveFailures: [ResourcePackKind: Int] = [:]
    /// 代次：暂停/取消/手动重启时递增，旧任务回调凭代次不符被忽略。
    private var generations: [ResourcePackKind: Int] = [:]
    /// 速度采样（EMA 平滑）+ 进度节流：didWriteData 回调极频繁，
    /// 每次都刷 @Published 会把主队列塞爆（V3 大文件下载闪退主因）。
    private var speedSamples: [ResourcePackKind: (time: Date, bytes: Int64, ema: Double)] = [:]
    private var lastProgressPublish: [ResourcePackKind: Date] = [:]
    /// delegate 队列上的最近进度（暂停/失败保存断点进度用）。
    private var lastFraction: [ResourcePackKind: Double] = [:]
    /// 本次任务开始时已有的字节数（续传时进度不回跳的下限）。
    private var initialBytes: [ResourcePackKind: Int64] = [:]
    private var loggedHTTPError: [ResourcePackKind: Bool] = [:]
    /// 0.2.0(8) 基础包三包下载器运行态（music → radio → npc 顺序，逐包校验解压合并）。
    /// 0.2.4：切后台/熄屏时被系统挂起的单文件下载（如警用包）记录在此，回前台自动续传。
    private var autoPausedKinds: Set<ResourcePackKind> = []
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var baseSubDownloader: BaseSubPackDownloader?
    private var baseSubQueue: [ResourcePackConfig.BaseSubPack] = []
    private var baseSubActivePack: ResourcePackConfig.BaseSubPack?
    private var baseSubReadyBytes: Int64 = 0
    private var baseSubTotalBytes: Int64 = 0
    private var baseSubSpeed: Double = 0
    /// 每个分片当前进度（lib -> 0..1），供资源包页三行明细展示。
    @Published private(set) var baseSubProgress: [String: Double] = [:]

    /// 下载完成后的完整 zip 暂存文件，直接进校验+解压。
    private func partialURL(for kind: ResourcePackKind) -> URL {
        AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).zip")
    }

    private func partialBytes(for kind: ResourcePackKind) -> Int64 {
        // attributesOfItem 读大小（resourceValues 真机可能读出 0）。
        ((try? FileManager.default.attributesOfItem(
            atPath: partialURL(for: kind).path))?[.size] as? NSNumber)?
            .int64Value ?? 0
    }

    /// 系统 resumeData 保存位置（暂停/断网续传用）。
    /// 618 时必须清掉：里面含已过期的签名 URL。
    private func resumeDataURL(for kind: ResourcePackKind) -> URL {
        AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).resume")
    }

    private func savedResumeProgress(for kind: ResourcePackKind) -> Double {
        UserDefaults.standard.double(
            forKey: "resourcePacks.resumeProgress.\(kind.rawValue)")
    }

    private func loadResumeData(for kind: ResourcePackKind) -> Data? {
        try? Data(contentsOf: resumeDataURL(for: kind))
    }

    private func saveResumeData(
        _ data: Data, progress: Double, for kind: ResourcePackKind
    ) {
        try? FileManager.default.createDirectory(
            at: AppPaths.resourcePacksDirectory, withIntermediateDirectories: true)
        try? data.write(to: resumeDataURL(for: kind), options: .atomic)
        UserDefaults.standard.set(
            progress, forKey: "resourcePacks.resumeProgress.\(kind.rawValue)")
    }

    private func clearResumeData(for kind: ResourcePackKind, reason: String) {
        let url = resumeDataURL(for: kind)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 已清除断点 resumeData（\(reason)）")
        }
        UserDefaults.standard.removeObject(
            forKey: "resourcePacks.resumeProgress.\(kind.rawValue)")
    }

    private func currentGeneration(for kind: ResourcePackKind) -> Int {
        generations[kind] ?? 0
    }

    @discardableResult
    private func bumpGeneration(for kind: ResourcePackKind) -> Int {
        let next = currentGeneration(for: kind) + 1
        generations[kind] = next
        return next
    }

    /// 全 App 共用一个实例：后台 session identifier 唯一，
    /// 多个实例同 identifier 建 session 会互相抢任务回调。
    static let shared = ResourcePackManager()

    override init() {
        policePackEnabled = UserDefaults.standard.bool(forKey: Self.policeEnabledKey)
        super.init()
        // 版本指纹：日志里出现这一行，才能证明跑的是 0.1.7 数据流
        // 直写版；没有就是旧 IPA（此前同版本号混淆过真机包）。
        DiagnosticLog.shared.logPack(
            "资源包模块 0.1.13(14)：0.2.4 熄屏/切后台自动挂起并保留分片、回前台自动续传（基础包分片与单文件下载均覆盖）、"
            + "ZipExtractor 本地头与中央目录尺寸校验 + inflate 失败字段日志；"
            + "连续启动未就绪计数（≥2 跳过自动 finalize+清理+提示）；"
            + "inflate 固定缓冲区；启动不自动解压/不自动导入，手动触发；data task 直写，"
            + "选择器 asCopy=true 复制模式 + Documents 免选择器兜底，"
            + "不使用系统 downloadTask 临时文件；旧保存路径代码已移除")
        // 连续启动未就绪计数须在 cleanupStartupArtifacts 删
        // 标记前捕获「上次解压未完成」证据。
        let hadExtractionMarker = Dictionary(uniqueKeysWithValues:
            ResourcePackKind.allCases.map {
                ($0, FileManager.default.fileExists(
                    atPath: extractionMarkerURL(for: $0).path))
            })
        cleanupStartupArtifacts()
        refreshStatesFromDisk()
        refreshIncrementStateFromDisk()
        // 旧版系统 resumeData 已作废（指向可能已被删的临时文件，
        // 2026-12-21 真机实证），清掉，续传只认 partial 文件大小。
        for kind in ResourcePackKind.allCases {
            clearResumeData(for: kind, reason: "改数据流直写，旧断点作废")
        }
        // 0.1.9 紧急修复：启动绝不自动解压。0.1.8 导入 2GB 包闪退后，
        // 完整 partial 留在盘上，每次启动 resumePendingExtraction 自动
        // 重进解压再崩，形成闪退循环、覆盖重装也无效（数据保留）。
        // 现只记录，状态由 refreshStatesFromDisk 置 paused(1)，
        // 用户在资源包页手动点「开始解压」才解压。
        for kind in ResourcePackKind.allCases {
            if isReadyOnDisk(kind) {
                setConsecutiveNotReadyLaunches(0, for: kind)
                continue
            }
            let completeOnDisk = ResourcePackConfig.isAcceptedPackSize(
                partialBytes(for: kind), for: kind)
            guard completeOnDisk || hadExtractionMarker[kind] == true else {
                // 未下载/下载未完成是正常状态，不计数、不误报；
                // 无完整文件也无标记时旧计数一并清掉（如已删包）。
                setConsecutiveNotReadyLaunches(0, for: kind)
                continue
            }
            let launches = consecutiveNotReadyLaunches(for: kind) + 1
            setConsecutiveNotReadyLaunches(launches, for: kind)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 连续第 \(launches) 次启动未就绪"
                + "（完整文件在盘=\(completeOnDisk)，"
                + "上次解压未完成标记=\(hadExtractionMarker[kind] == true)）")
            if launches >= 2 {
                // 跳过自动 finalize（启动本就不自动解压，此处
                // 明确拦截并清理半成品），完整文件保留，提示
                // 用户手动处理，避免自动流程反复崩溃循环。
                let tempDestination = AppPaths.resourcePacksDirectory
                    .appendingPathComponent(
                        "\(kind.directoryName).tmp", isDirectory: true)
                try? FileManager.default.removeItem(at: tempDestination)
                try? FileManager.default.removeItem(
                    at: extractionMarkerURL(for: kind))
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 连续 \(launches) 次启动未就绪，"
                    + "跳过自动 finalize，已清理半成品与解压标记，等待手动处理")
                setState(.failed(message:
                    "连续 \(launches) 次启动仍未就绪，已跳过自动解压并清理半成品。"
                    + "完整文件已保留，请点「开始解压」手动重试；"
                    + "若仍失败，请删除该资源包后重新下载/导入。"),
                    for: kind)
            } else if completeOnDisk {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 完整文件在盘，等待手动继续解压（启动不自动处理）")
            }
        }
        // 0.2.4：切后台/熄屏自动挂起下载（保留 partial），回前台自动续传。
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.handleEnterBackground()
        })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.handleEnterForeground()
        })
    }

    private func handleEnterBackground() {
        for kind in ResourcePackKind.allCases {
            guard case .downloading = state(for: kind) else { continue }
            if kind == .base, baseSubDownloader != nil {
                // 0.2.4：基础包分片下载器自行挂起/回前台续传（保留分片，不报错、不计失败）。
                continue
            }
            guard activeTasks[kind] != nil else { continue }
            autoPausedKinds.insert(kind)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) App 进入后台/熄屏：自动挂起下载并保留已下字节")
            pauseDownload(kind)
        }
    }

    private func handleEnterForeground() {
        let kinds = autoPausedKinds
        autoPausedKinds.removeAll()
        for kind in kinds {
            guard case .paused = state(for: kind) else { continue }
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 回到前台：自动继续下载（从断点续传）")
            download(kind)
        }
    }

    func state(for kind: ResourcePackKind) -> ResourcePackState {
        switch kind {
        case .base: return basePackState
        case .police: return policePackState
        }
    }

    /// 基础包是否已就绪（字幕库文件存在即视为就绪）。
    var isBasePackReady: Bool {
        basePackState == .ready
    }

    private func isReadyOnDisk(_ kind: ResourcePackKind) -> Bool {
        switch kind {
        case .base:
            return AppPaths.missingBaseLibraries.isEmpty
                && ResourcePackConfig.installedVersionMatches(
                    at: AppPaths.packDirectory(for: .base), kind: .base)
        case .police:
            return AppPaths.locatePacks(
                in: AppPaths.packDirectory(for: .police))[.police] != nil
                && ResourcePackConfig.installedVersionMatches(
                    at: AppPaths.packDirectory(for: .police), kind: .police)
        }
    }

    /// 盘上有完整旧版本包（库文件齐全但版本指纹不匹配）→ 需更新。
    private func isInstalledOutdated(_ kind: ResourcePackKind) -> Bool {
        switch kind {
        case .base:
            return AppPaths.missingBaseLibraries.isEmpty
        case .police:
            return AppPaths.locatePacks(
                in: AppPaths.packDirectory(for: .police))[.police] != nil
        }
    }


    /// 解压未完成标记：解压开始时写入，成功/失败/取消时删除；
    /// 若崩溃，下次启动凭此标记知道上次解压未完成并清理 .tmp。
    private func extractionMarkerURL(for kind: ResourcePackKind) -> URL {
        AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).extracting")
    }

    /// 启动清理（P1）：新进程里不可能有解压在跑，残留的 .tmp
    /// 半成品、解压标记、选择器 asCopy 临时副本都是上次崩溃/
    /// 中断的遗留，删掉释放空间；完整 staging zip 不动，状态置
    /// paused(1) 等手动「开始解压」（保留 0.1.9 不自动解压）。
    /// 同时记录可用空间，排障时先看是不是空间问题。
    private func cleanupStartupArtifacts() {
        let fileManager = FileManager.default
        for kind in ResourcePackKind.allCases {
            let marker = extractionMarkerURL(for: kind)
            let tempDestination = AppPaths.resourcePacksDirectory
                .appendingPathComponent("\(kind.directoryName).tmp", isDirectory: true)
            if fileManager.fileExists(atPath: marker.path) {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 检测到上次解压未完成标记，清理半成品；"
                    + "完整文件保留，等待手动点「开始解压」")
                try? fileManager.removeItem(at: marker)
            }
            if fileManager.fileExists(atPath: tempDestination.path) {
                try? fileManager.removeItem(at: tempDestination)
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 已清理启动残留解压半成品 \(kind.directoryName).tmp")
            }
        }
        // 0.2.0(8)：三包分片解压残留目录 / 安装备份目录清理。
        for pack in ResourcePackConfig.baseSubPacks {
            let tempSlice = baseSubTempDirectory(lib: pack.lib)
            if fileManager.fileExists(atPath: tempSlice.path) {
                try? fileManager.removeItem(at: tempSlice)
                DiagnosticLog.shared.logPack("已清理启动残留分片解压目录 base-\(pack.lib).tmp")
            }
            let target = AppPaths.packDirectory(for: .base)
                .appendingPathComponent(pack.lib, isDirectory: true)
            let backup = AppPaths.packDirectory(for: .base)
                .appendingPathComponent("\(pack.lib).bak", isDirectory: true)
            // 0.2.2（P1）：上次合并移走旧库后崩溃，备份仍在、目标缺失 → 恢复旧库。
            // 0.2.4：恢复/清理逻辑与测试共用 PackDirectoryInstaller。
            if PackDirectoryInstaller.recoverIfNeeded(destination: target, backup: backup,
                                                      fileManager: fileManager) {
                DiagnosticLog.shared.logPack("已从 base-\(pack.lib).bak 恢复旧库")
            }
        }
        // 0.2.2（P1）：主包替换备份 <kind>.bak 同样处理：目标在删备份，目标缺则恢复。
        for kind in ResourcePackKind.allCases {
            let backup = AppPaths.resourcePacksDirectory
                .appendingPathComponent("\(kind.directoryName).bak", isDirectory: true)
            guard fileManager.fileExists(atPath: backup.path) else { continue }
            let target = AppPaths.packDirectory(for: kind)
            if PackDirectoryInstaller.recoverIfNeeded(destination: target, backup: backup,
                                                      fileManager: fileManager) {
                DiagnosticLog.shared.logPack("\(kind.displayName) 已从替换备份恢复旧包")
            }
        }
        // 选择器 asCopy 临时副本：tmp 内全部 zip、Documents/Inbox 内
        // 与预期大小相等的 zip（Documents 根目录用户文件不动）。
        var cleanedBytes: Int64 = 0
        var cleanedCount = 0
        var expectedSizes = Set(ResourcePackKind.allCases.map {
            ResourcePackConfig.expectedBytes(for: $0)
        })
        expectedSizes.formUnion(ResourcePackConfig.baseSubPacks.map(\.bytes))
        for sizes in ResourcePackConfig.importableSizes.values {
            expectedSizes.formUnion(sizes)
        }
        let scanRoots: [(URL, Bool)] = [
            (fileManager.temporaryDirectory, false),
            (AppPaths.documentsDirectory
                .appendingPathComponent("Inbox", isDirectory: true), true),
        ]
        for (rootURL, sizeMustMatch) in scanRoots {
            let items = (try? fileManager.contentsOfDirectory(
                at: rootURL, includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
            for url in items where url.pathExtension.lowercased() == "zip" {
                let size = ((try? fileManager.attributesOfItem(atPath: url.path))?[.size]
                    as? NSNumber)?.int64Value ?? 0
                if sizeMustMatch, !expectedSizes.contains(size) { continue }
                if (try? fileManager.removeItem(at: url)) != nil {
                    cleanedBytes += size
                    cleanedCount += 1
                }
            }
        }
        if cleanedCount > 0 {
            DiagnosticLog.shared.logPack(
                "启动清理选择器临时副本 \(cleanedCount) 个，释放 \(cleanedBytes) 字节")
        }
        if let available = try? AppPaths.documentsDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage {
            DiagnosticLog.shared.logPack(
                "启动可用空间约 \(Double(available) / 1_000_000_000) GB（\(available) 字节）")
        }
    }

    func refreshStatesFromDisk() {
        for kind in ResourcePackKind.allCases {
            // 下载/解压中或刚失败的状态不被磁盘状态覆盖。
            if state(for: kind).isBusy { continue }
            if case .failed = state(for: kind) { continue }
            if isReadyOnDisk(kind) {
                setState(.ready, for: kind)
            } else if ResourcePackConfig.isAcceptedPackSize(
                        partialBytes(for: kind), for: kind) {
                // 完整文件在盘但还没解压：点继续直接进解压。
                setState(.paused(progress: 1), for: kind)
            } else if partialBytes(for: kind) > 0 {
                let expected = ResourcePackConfig.expectedBytes(for: kind)
                let progress = expected > 0
                    ? Double(min(partialBytes(for: kind), expected))
                        / Double(expected) : 0
                setState(.paused(progress: progress), for: kind)
            } else if kind == .base, let sliceProgress = baseSubPausedProgress() {
                // 0.2.0(8)：三包分片已有部分下载，显示续传进度。
                setState(.paused(progress: sliceProgress), for: kind)
            } else if isInstalledOutdated(kind) {
                // 0.1.18：旧版（v1.0.0）资源包仍在盘上，但内容版本低于当前期望。
                setState(.needsUpdate, for: kind)
            } else {
                setState(.notDownloaded, for: kind)
            }
        }
        refreshIncrementStateFromDisk()
    }

    /// 手动下载/继续下载：partial 有多少字节就 Range 续传多少，
    /// 没有 partial 才从 0 下。618 自动换新链续传，不清 partial。
    func download(_ kind: ResourcePackKind) {
        guard !state(for: kind).isBusy else { return }
        if kind == .police, !policePackEnabled {
            setState(.failed(message: "请先开启警用库开关。"), for: kind)
            return
        }
        guard ResourcePackConfig.isConfigured(for: kind) else {
            setState(.failed(message: "该资源包下载地址尚未配置。"), for: kind)
            return
        }
        if kind == .base {
            // 0.2.0(8)：基础包改三包下载器（Gitee 可直连）。盘上已有旧版单包
            // base.zip（旧 partial 或完整文件）时沿用原单包续传/解压流程，不浪费已下字节。
            if partialBytes(for: .base) > 0 {
                DiagnosticLog.shared.logPack(
                    "检测到旧单包 base.zip（\(partialBytes(for: .base)) 字节），沿用单包续传/解压流程")
            } else {
                consecutiveFailures[kind] = 0
                bumpGeneration(for: kind)
                startBaseSubPackDownload(generation: currentGeneration(for: kind))
                return
            }
        }
        consecutiveFailures[kind] = 0
        bumpGeneration(for: kind)

        let expected = ResourcePackConfig.expectedBytes(for: kind)
        // 0.2.1：已完整的外部导入包（含上游原始警用包，字节数可不同于自打包）直接校验解压，
        // 不当作旧 partial 删除，也不重下。
        if ResourcePackConfig.isAcceptedPackSize(partialBytes(for: kind), for: kind) {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 已有完整包（\(partialBytes(for: kind)) 字节，接受上游/自打包口径），"
                + "直接校验解压，不重新下载")
            finalizeCompletedPartial(kind: kind, source: "手动继续")
            return
        }
        // 0.1.18 升级：盘上旧版（v1.0.0）下载文件不能给新包 Range 续传，删除重下。
        if let legacy = ResourcePackConfig.legacyBytes[kind],
           legacy.contains(partialBytes(for: kind)) {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 检测到旧版本下载文件（\(partialBytes(for: kind)) 字节），"
                + "与新版 \(expected) 字节不符，删除重下")
            try? FileManager.default.removeItem(at: partialURL(for: kind))
        }
        // 空间预检：剩余下载字节 + 解压后文件同时在盘。
        // 已下字节以 partial 文件大小为准（续传不清零）。
        if partialBytes(for: kind) > expected {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) partial 大小异常"
                + "（\(partialBytes(for: kind))/\(expected)），删除重下")
            try? FileManager.default.removeItem(at: partialURL(for: kind))
        }
        let remaining = expected - min(partialBytes(for: kind), expected)
        let extractedEstimate: Int64 = kind == .police ? 2_216_743_569 : 210_000_000
        let requiredBytes = remaining + extractedEstimate + 100_000_000
        if let available = try? AppPaths.documentsDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage, available < requiredBytes {
            let needGB = Double(requiredBytes) / 1_000_000_000
            let haveGB = Double(available) / 1_000_000_000
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 下载被空间预检拦截：需约 \(needGB) GB，可用约 \(haveGB) GB")
            setState(.failed(message: String(
                format: "存储空间不足：需预留约 %.1f GB，当前可用约 %.1f GB。", needGB, haveGB
            )), for: kind)
            return
        }
        startDownload(kind)
    }

    /// 失败后点「重试」：从 partial 已下字节 Range 续传。
    func retryDownload(_ kind: ResourcePackKind) {
        DiagnosticLog.shared.logPack("\(kind.displayName) 用户点重试")
        download(kind)
    }

    // MARK: - 外部文件导入（2026-12-21 恢复）

    /// 从文件导入：document picker 选中的 zip 流式复制进 App
    /// 容器暂存文件（与下载共用 partialURL），校验大小后走
    /// finalizeCompletedPartial 的 zip 校验 + 解压流程。
    /// 2 GB 大文件分块复制，不进内存；全程记 PACK 日志。
    func importPack(_ kind: ResourcePackKind, from pickedURL: URL) {
        guard !state(for: kind).isBusy, !importingKinds.contains(kind) else {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 导入被忽略：当前正忙（\(state(for: kind).statusText)）")
            return
        }
        if kind == .police, !policePackEnabled {
            setState(.failed(message: "请先开启警用库开关。"), for: kind)
            return
        }
        importingKinds.insert(kind)
        bumpGeneration(for: kind)
        let generation = currentGeneration(for: kind)
        consecutiveFailures[kind] = 0
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 开始文件导入：\(pickedURL.lastPathComponent)")
        setState(.importing(progress: 0), for: kind)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.performImport(
                kind: kind, pickedURL: pickedURL, generation: generation)
        }
    }

    /// document picker 本身失败（用户取消不算失败，不改状态）。
    func importPickerFailed(_ kind: ResourcePackKind, error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSUserCancelledError {
            DiagnosticLog.shared.logPack("\(kind.displayName) 文件导入已取消选择")
            return
        }
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 文件选择失败（\(nsError.domain) \(nsError.code)）："
            + error.localizedDescription)
        setState(.failed(message: "文件选择失败：\(error.localizedDescription)"),
                 for: kind)
    }

    // MARK: - Documents 免选择器导入（兜底通道）

    /// 不依赖系统文件选择器的导入通道：在「文件」App 里把 zip 拷进
    /// 「我的 iPad > Vice Video」（本 App 的 Documents，Info.plist 已开
    /// UIFileSharingEnabled），回到资源包页自动识别并导入。
    /// 用于真机选择器选中文件后 didPick 永不回调的兜底（iPadOS 16.6 +
    /// 巨魔安装下，open-in-place 的安全作用域授权未交还；改 asCopy=true
    /// 后仍不行时就走这条路）。只认大小与 expectedBytes 完全相等的 zip。
    func scanDocumentsForManualImport() {
        let fileManager = FileManager.default
        let docs = AppPaths.documentsDirectory
        guard let items = try? fileManager.contentsOfDirectory(
            at: docs,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return }
        for url in items where url.pathExtension.lowercased() == "zip" {
            let key = url.standardizedFileURL.path
            guard !manualImportAttempted.contains(key) else { continue }
            let size = ((try? fileManager.attributesOfItem(atPath: url.path))?[.size]
                as? NSNumber)?.int64Value ?? -1
            let kind: ResourcePackKind?
            if ResourcePackConfig.isAcceptedPackSize(size, for: .police) {
                kind = .police
            } else if ResourcePackConfig.isAcceptedPackSize(size, for: .base) {
                kind = .base
            } else {
                kind = nil
            }
            guard let kind else {
                DiagnosticLog.shared.logPack(
                    "Documents 里的 \(url.lastPathComponent)（\(size) 字节）"
                    + "与资源包预期大小不符，忽略")
                continue
            }
            if kind == .police, !policePackEnabled {
                DiagnosticLog.shared.logPack(
                    "Documents 里发现警用包 \(url.lastPathComponent)，"
                    + "但警用库开关未开启，跳过")
                continue
            }
            if state(for: kind) == .ready {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 已就绪，忽略 Documents 里的 "
                    + "\(url.lastPathComponent)（可删除该文件释放空间）")
                manualImportAttempted.insert(key)
                continue
            }
            guard !state(for: kind).isBusy else { continue }
            manualImportAttempted.insert(key)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 从 Documents 自动导入 \(url.lastPathComponent)"
                + "（免选择器兜底通道）")
            importPack(kind, from: url)
        }
    }

    /// 取消导入：代次递增让复制循环退出并清理半成品；
    /// 不动下载 partial。
    func cancelImport(_ kind: ResourcePackKind) {
        guard importingKinds.contains(kind) else { return }
        bumpGeneration(for: kind)
        importingKinds.remove(kind)
        DiagnosticLog.shared.logPack("\(kind.displayName) 用户取消文件导入")
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = nil
        }
        setState(.notDownloaded, for: kind)
    }

    private func performImport(
        kind: ResourcePackKind, pickedURL: URL, generation: Int
    ) {
        defer {
            DispatchQueue.main.async { [weak self] in
                self?.importingKinds.remove(kind)
            }
        }
        let fileManager = FileManager.default
        // asCopy=true 时系统把所选 zip 复制进了本 App 的 tmp 目录；
        // 导入结束（成功/失败/取消）后删掉这份临时副本，避免残留 2 GB。
        defer {
            // asCopy 副本落点因系统版本而异：tmp 或 Documents/Inbox，
            // 两处都清；Documents 根目录的用户文件（兜底通道）不动。
            let tmpRoot = fileManager.temporaryDirectory.standardizedFileURL.path
            let inboxRoot = AppPaths.documentsDirectory
                .appendingPathComponent("Inbox", isDirectory: true)
                .standardizedFileURL.path
            let srcPath = pickedURL.standardizedFileURL.path
            let targetPath = partialURL(for: kind).standardizedFileURL.path
            if (srcPath.hasPrefix(tmpRoot) || srcPath.hasPrefix(inboxRoot)),
               srcPath != targetPath,
               fileManager.fileExists(atPath: srcPath) {
                try? fileManager.removeItem(at: pickedURL)
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 已清理选择器临时副本 \(pickedURL.lastPathComponent)")
            }
        }
        // security-scoped 访问：open-in-place 模式的 URL 必须 start/stop 配对，
        // 复制全程持有；asCopy=true 给的是本 App tmp 内的普通 URL，
        // 返回 false 属正常，继续走（本机文件可读）。
        let scoped = pickedURL.startAccessingSecurityScopedResource()
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 导入源 security-scoped 访问：\(scoped)")
        defer {
            if scoped { pickedURL.stopAccessingSecurityScopedResource() }
        }

        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let target = partialURL(for: kind)
        do {
            // NSFileCoordinator 读协调：iCloud 文件未下载时会等它
            // 拉下来再读，本机文件直接通过。
            var coordinatorError: NSError?
            var importError: Error?
            // 选择器副本在 App 容器内（tmp/Inbox），无需读协调，
            // 且后续要 move 它，不能在协调块内移动被协调文件。
            let tmpRoot = fileManager.temporaryDirectory.standardizedFileURL.path
            let inboxRoot = AppPaths.documentsDirectory
                .appendingPathComponent("Inbox", isDirectory: true)
                .standardizedFileURL.path
            let srcPath = pickedURL.standardizedFileURL.path
            if srcPath.hasPrefix(tmpRoot) || srcPath.hasPrefix(inboxRoot) {
                try copyImportedFile(
                    kind: kind, from: pickedURL, to: target,
                    expected: expected, generation: generation)
                guard currentGeneration(for: kind) == generation else {
                    try? fileManager.removeItem(at: target)
                    DiagnosticLog.shared.logPack(
                        "\(kind.displayName) 导入完成前已被取消，文件已清理")
                    return
                }
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 文件导入复制完成，等待手动点继续解压")
                setState(.paused(progress: 1), for: kind)
                return
            }
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(
                readingItemAt: pickedURL, options: .withoutChanges,
                error: &coordinatorError
            ) { readableURL in
                do {
                    try self.copyImportedFile(
                        kind: kind, from: readableURL, to: target,
                        expected: expected, generation: generation)
                } catch {
                    importError = error
                }
            }
            if let coordinatorError { throw coordinatorError }
            if let importError { throw importError }
        } catch {
            // 取消导致的退出：状态已由 cancelImport 设置，不覆盖。
            guard currentGeneration(for: kind) == generation else {
                try? fileManager.removeItem(at: target)
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 导入已取消，半成品已清理")
                return
            }
            try? fileManager.removeItem(at: target)
            let nsError = error as NSError
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 文件导入失败（\(nsError.domain) \(nsError.code)）："
                + error.localizedDescription)
            DispatchQueue.main.async { [weak self] in
                self?.downloadInfo[kind] = nil
            }
            setState(.failed(message: "导入失败：\(error.localizedDescription)"),
                     for: kind)
            return
        }
        guard currentGeneration(for: kind) == generation else {
            try? fileManager.removeItem(at: target)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 导入完成前已被取消，文件已清理")
            return
        }
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 文件导入复制完成，等待手动点继续解压")
        setState(.paused(progress: 1), for: kind)
    }

    /// 校验大小 -> 空间预检 -> 8 MiB 分块流式复制 -> 字节数复核。
    /// 任一步失败抛带明确中文原因的错误。
    private func copyImportedFile(
        kind: ResourcePackKind, from source: URL, to target: URL,
        expected: Int64, generation: Int
    ) throws {
        let fileManager = FileManager.default
        let sourceSize = ((try? fileManager.attributesOfItem(
            atPath: source.path))?[.size] as? NSNumber)?.int64Value ?? -1
        let accepted = ResourcePackConfig.importableSizes[kind] ?? [expected]
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 导入源文件：\(source.lastPathComponent)，"
            + "\(sourceSize) 字节（预期 \(expected)，可接受 \(accepted)），"
            + "可读 \(fileManager.isReadableFile(atPath: source.path))")
        guard ResourcePackConfig.isAcceptedPackSize(sourceSize, for: kind) else {
            let acceptedText = accepted.map(String.init).joined(separator: " / ")
            throw NSError(domain: "ViceRadio", code: 10, userInfo: [
                NSLocalizedDescriptionKey:
                    "文件大小不对（\(sourceSize) 字节；可接受 \(acceptedText) 字节），"
                    + "可能选错了文件，或这个 zip 本身下载不完整。"
                    + "\(kind == .police ? "警用包应选 police_pack.zip（上游原始版或 App 打包版均可）。" : "基础包应选 base_packs.zip。")"])
        }
        // asCopy 副本（tmp/Inbox 内）可直接移动成 staging，免二次复制，
        // 空间峰值少一份 zip；Documents 根目录用户文件只复制不移动。
        let tmpRoot = fileManager.temporaryDirectory.standardizedFileURL.path
        let inboxRoot = AppPaths.documentsDirectory
            .appendingPathComponent("Inbox", isDirectory: true)
            .standardizedFileURL.path
        let srcPath = source.standardizedFileURL.path
        let canMove = srcPath.hasPrefix(tmpRoot) || srcPath.hasPrefix(inboxRoot)
        // 空间预检：staging zip + 解压后文件同时在盘（同下载口径）；
        // 可移动时源副本就是 staging，不再额外占一份。
        let extractedEstimate: Int64 = kind == .police ? 2_216_743_569 : 210_000_000
        // 0.2.2（P1）：非 move 复制路径按源文件实际大小（上游原始警用包 2,011,477,971 B）
        // 估算峰值空间，不再按自打包 expected 少算约 44 MB。
        let copyBytes = max(sourceSize, expected)
        let requiredBytes = (canMove ? 0 : copyBytes) + extractedEstimate + 100_000_000
        if let available = try? AppPaths.documentsDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage, available < requiredBytes {
            let needGB = Double(requiredBytes) / 1_000_000_000
            let haveGB = Double(available) / 1_000_000_000
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 导入被空间预检拦截：需约 \(needGB) GB，可用约 \(haveGB) GB")
            throw NSError(domain: "ViceRadio", code: 11, userInfo: [
                NSLocalizedDescriptionKey: String(
                    format: "存储空间不足：导入需预留约 %.1f GB，当前可用约 %.1f GB。",
                    needGB, haveGB)])
        }

        ensureResourcePacksDirectory(kind: kind)
        try prepareTargetDirectory(for: target, kind: kind)
        if fileManager.fileExists(atPath: target.path) {
            try fileManager.removeItem(at: target)
        }
        if canMove {
            do {
                try fileManager.moveItem(at: source, to: target)
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 选择器副本已移动为 staging，免二次复制")
                setState(.importing(progress: 1), for: kind)
                return
            } catch {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 移动副本失败，改走流式复制："
                    + error.localizedDescription)
            }
        }
        let created = fileManager.createFile(
            atPath: target.path, contents: nil,
            attributes: [.protectionKey: FileProtectionType.none])
        guard created else {
            throw NSError(domain: "ViceRadio", code: 12, userInfo: [
                NSLocalizedDescriptionKey:
                    "无法在 App 容器创建导入文件（\(target.lastPathComponent)）。"])
        }
        let reader: FileHandle
        do {
            reader = try FileHandle(forReadingFrom: source)
        } catch {
            logSaveFailure(kind: kind, step: "导入打开源文件读", error: error)
            throw NSError(domain: "ViceRadio", code: 13, userInfo: [
                NSLocalizedDescriptionKey:
                    "读不了选中的文件（\(error.localizedDescription)），"
                    + "请确认文件还在原位置后重新选择。"])
        }
        let writer: FileHandle
        do {
            writer = try FileHandle(forWritingTo: target)
        } catch {
            try? reader.close()
            logSaveFailure(kind: kind, step: "导入打开目标文件写", error: error)
            throw error
        }
        defer {
            try? reader.close()
            try? writer.close()
        }

        var copied: Int64 = 0
        let startTime = Date()
        var lastPublish = Date.distantPast
        while true {
            // 取消检查：代次变了立即停，半成品由调用方清理。
            guard currentGeneration(for: kind) == generation else {
                throw NSError(domain: "ViceRadio", code: 14, userInfo: [
                    NSLocalizedDescriptionKey: "导入已取消。"])
            }
            let chunk = try reader.read(upToCount: 8 * 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
            copied += Int64(chunk.count)
            // 进度节流约 4 次/秒，避免主队列被刷爆。
            let now = Date()
            if now.timeIntervalSince(lastPublish) >= 0.25 {
                lastPublish = now
                guard currentGeneration(for: kind) == generation else {
                    throw NSError(domain: "ViceRadio", code: 14, userInfo: [
                        NSLocalizedDescriptionKey: "导入已取消。"])
                }
                let totalForCopy = max(sourceSize, 1)
                let fraction = min(1.0, Double(copied) / Double(totalForCopy))
                let elapsed = now.timeIntervalSince(startTime)
                let info = DownloadProgress(
                    fraction: fraction, bytesWritten: copied,
                    totalBytes: sourceSize,
                    bytesPerSecond: elapsed > 0
                        ? Double(copied) / elapsed : 0)
                setState(.importing(progress: fraction), for: kind)
                DispatchQueue.main.async { [weak self] in
                    self?.downloadInfo[kind] = info
                }
            }
        }
        try writer.synchronize()
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 导入复制 \(copied)/\(sourceSize) 字节"
            + "（自打包预期 \(expected)）")
        // 0.2.2（P1）：按源文件字节数与可接受包尺寸双口径校验，上游原始警用包
        // 2,011,477,971 B 非 move 复制不再被自打包 1,967,568,815 拦下。
        guard copied == sourceSize,
              ResourcePackConfig.isAcceptedPackSize(copied, for: kind) else {
            throw NSError(domain: "ViceRadio", code: 15, userInfo: [
                NSLocalizedDescriptionKey:
                    "复制不完整（\(copied)/\(sourceSize) 字节），请重新导入。"])
        }
        guard currentGeneration(for: kind) == generation else {
            throw NSError(domain: "ViceRadio", code: 14, userInfo: [
                NSLocalizedDescriptionKey: "导入已取消。"])
        }
        setState(.importing(progress: 1), for: kind)
    }

    /// 发起数据流下载：打开 partial append 句柄，
    /// Range 从 partial 当前大小续传（0 则整包），
    /// 每次都向 github.com 原链请求新签名跳转。
    private func startDownload(_ kind: ResourcePackKind) {
        guard activeTasks[kind] == nil else { return }
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        ensureResourcePacksDirectory(kind: kind)
        let partial = partialURL(for: kind)
        if !FileManager.default.fileExists(atPath: partial.path) {
            FileManager.default.createFile(
                atPath: partial.path, contents: nil,
                attributes: [.protectionKey: FileProtectionType.none])
        }
        let existing = partialBytes(for: kind)
        guard !ResourcePackConfig.isAcceptedPackSize(existing, for: kind) else {
            finalizeCompletedPartial(kind: kind, source: "下载")
            return
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: partial)
            try handle.seekToEnd()
        } catch {
            handleDownloadFailure(
                kind: kind,
                reason: "无法打开下载文件写入：\(error.localizedDescription)")
            return
        }
        handleLock.lock()
        partialHandles[kind] = handle
        handleLock.unlock()
        receivedBytes[kind] = existing

        var request = URLRequest(
            url: ResourcePackConfig.url(for: kind),
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: 120)
        request.setValue("ViceRadio/0.1.12", forHTTPHeaderField: "User-Agent")
        // 防代理 gzip 重编码导致落盘字节数与 expectedBytes 不符。
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if existing > 0 {
            request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
        }
        let task = session.dataTask(with: request)
        task.taskDescription =
            "\(kind.rawValue)|\(currentGeneration(for: kind))"
        activeTasks[kind] = task
        initialBytes[kind] = existing
        loggedHTTPError[kind] = false
        let progress = expected > 0 ? Double(existing) / Double(expected) : 0
        lastFraction[kind] = progress
        if let sample = speedSamples[kind] {
            speedSamples[kind] = (Date(), existing, sample.ema)
        }
        let info = DownloadProgress(
            fraction: progress, bytesWritten: existing, totalBytes: expected,
            bytesPerSecond: speedSamples[kind]?.ema ?? 0)
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = info
        }
        DiagnosticLog.shared.logPack(
            existing > 0
                ? "\(kind.displayName) Range 续传：从 \(existing)/\(expected) 字节继续"
                : "\(kind.displayName) 开始数据流下载 "
                    + ResourcePackConfig.url(for: kind).absoluteString)
        setState(.downloading(progress: progress), for: kind)
        task.resume()
    }

    /// 关 partial 写句柄（暂停/取消/完成/失败统一走这里）。
    private func closePartialHandle(for kind: ResourcePackKind) {
        handleLock.lock()
        let handle = partialHandles.removeValue(forKey: kind)
        handleLock.unlock()
        if let handle {
            try? handle.synchronize()
            try? handle.close()
        }
    }

    /// 服务器从头返回整包时截断 partial 重写，否则拼接损坏。
    private func restartPartialFromScratch(
        kind: ResourcePackKind, existing: Int64, detail: String
    ) {
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) \(detail)，截断 partial \(existing) 字节从头写")
        handleLock.lock()
        if let handle = partialHandles[kind] {
            try? handle.truncate(atOffset: 0)
            try? handle.seek(toOffset: 0)
        }
        handleLock.unlock()
        receivedBytes[kind] = 0
        initialBytes[kind] = 0
        lastFraction[kind] = 0
    }

    /// 暂停：取消任务，partial 已下字节保留，继续时 Range 续传。
    func pauseDownload(_ kind: ResourcePackKind) {
        if kind == .base, let downloader = baseSubDownloader {
            bumpGeneration(for: .base)
            baseSubDownloader = nil
            baseSubQueue.removeAll()
            downloader.cancel()
            let total = baseSubTotalBytes
            let done = baseSubReadyBytes
                + (baseSubActivePack.map { min(baseSubPartialBytes(lib: $0.lib), $0.bytes) } ?? 0)
            let progress = total > 0 ? Double(min(done, total)) / Double(total) : 0
            downloadInfo[.base] = nil
            DiagnosticLog.shared.logPack(
                "基础资源包三包下载已暂停：已下 \(done)/\(total) 字节，继续时从分片断点续传")
            setState(.paused(progress: progress), for: .base)
            return
        }
        guard case .downloading = state(for: kind),
              let task = activeTasks[kind] else { return }
        bumpGeneration(for: kind)
        activeTasks[kind] = nil
        task.cancel()
        closePartialHandle(for: kind)
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let size = partialBytes(for: kind)
        let progress = expected > 0
            ? Double(min(size, expected)) / Double(expected) : 0
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 已暂停，partial 保留 \(size)/\(expected) 字节"
            + "（约 \(Int(progress * 100))%），继续时 Range 续传")
        setState(
            size > 0 ? .paused(progress: progress)
                : (isInstalledOutdated(kind) ? .needsUpdate : .notDownloaded),
            for: kind)
    }

    func cancelDownload(_ kind: ResourcePackKind) {
        bumpGeneration(for: kind)
        if kind == .base {
            baseSubDownloader?.cancel()
            baseSubDownloader = nil
            baseSubQueue.removeAll()
            baseSubActivePack = nil
            baseSubReadyBytes = 0
            baseSubTotalBytes = 0
            baseSubSpeed = 0
            baseSubProgress = [:]
            downloadInfo[.base] = nil
            for pack in ResourcePackConfig.baseSubPacks {
                try? FileManager.default.removeItem(at: baseSubPartialURL(lib: pack.lib))
                try? FileManager.default.removeItem(at: baseSubTempDirectory(lib: pack.lib))
            }
        }
        activeTasks[kind]?.cancel()
        activeTasks[kind] = nil
        closePartialHandle(for: kind)
        consecutiveFailures[kind] = 0
        clearResumeData(for: kind, reason: "取消下载")
        try? FileManager.default.removeItem(at: partialURL(for: kind))
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = nil
        }
        setConsecutiveNotReadyLaunches(0, for: kind)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 取消下载，partial 已删除")
        setState(isInstalledOutdated(kind) ? .needsUpdate : .notDownloaded, for: kind)
    }

    func deletePack(_ kind: ResourcePackKind) {
        cancelDownload(kind)
        try? FileManager.default.removeItem(at: AppPaths.packDirectory(for: kind))
        setState(.notDownloaded, for: kind)
    }

    /// 已下载资源包占用空间（字节），设置页展示用。
    func diskUsageBytes(for kind: ResourcePackKind) -> Int64 {
        let directory = AppPaths.packDirectory(for: kind)
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            total += Int64(size)
        }
        return total
    }

    // MARK: - 失败处理

    /// 签名失效类状态码：618 = GitHub jwt:expired，401/403/410 同类。
    private static let signatureExpiredStatuses: Set<Int> = [401, 403, 410, 618]

    private func httpFailureReason(status: Int) -> String {
        switch status {
        case 618:
            return "下载链接已过期（HTTP 618，GitHub 临时签名失效）"
        case 401, 403:
            return "服务器拒绝了下载请求（HTTP \(status)，临时签名可能已失效）"
        case 410:
            return "下载链接已失效（HTTP 410）"
        case 429:
            return "请求太频繁被限流（HTTP 429）"
        case 404:
            return "下载文件不存在（HTTP 404），资源包地址可能已变更"
        case 500...599:
            return "服务器临时故障（HTTP \(status)）"
        default:
            return "下载失败（HTTP \(status)）"
        }
    }

    /// 618/签名过期：只换新链，partial 已下字节保留，
    /// 向 github.com 原链重新请求拿新签名，Range 续传。
    /// 绝不清 partial 整包重下（浪费流量，PandaQ 明确反对）。
    private func handleSignatureExpired(kind: ResourcePackKind, status: Int) {
        activeTasks[kind] = nil
        closePartialHandle(for: kind)
        let failures = (consecutiveFailures[kind] ?? 0) + 1
        consecutiveFailures[kind] = failures
        let reason = httpFailureReason(status: status)
        let size = partialBytes(for: kind)
        guard failures <= Self.maxSignatureRetries else {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) \(reason)；已换新链续传 "
                + "\(Self.maxSignatureRetries) 次仍失败，partial 保留 \(size) 字节")
            setState(.failed(message:
                "\(reason)。已自动换新链续传 "
                + "\(Self.maxSignatureRetries) 次仍失败，"
                + "已下部分已保留，请检查网络或代理后点重试续传。"), for: kind)
            return
        }
        let delay = pow(2.0, Double(failures))
        let generation = currentGeneration(for: kind)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) \(reason)；partial 保留 \(size) 字节，"
            + "\(Int(delay)) 秒后换新链 Range 续传"
            + "（第 \(failures)/\(Self.maxSignatureRetries) 次）")
        pendingResumeRetry.insert(kind)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + delay
        ) { [weak self] in
            guard let self,
                  self.currentGeneration(for: kind) == generation,
                  self.activeTasks[kind] == nil
            else { return }
            self.pendingResumeRetry.remove(kind)
            self.startDownload(kind)
        }
    }

    /// 其它失败：partial 已下字节保留，点重试 Range 续传。
    private func handleDownloadFailure(
        kind: ResourcePackKind, reason: String
    ) {
        activeTasks[kind] = nil
        closePartialHandle(for: kind)
        let size = partialBytes(for: kind)
        let retained = size > 0
            ? "已下 \(size) 字节已保留，点重试从断点续传，不会整包重下。"
            : "点重试会重新下载。"
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 下载失败：\(reason)；\(retained)")
        setState(.failed(message: "\(reason)。请检查网络或代理后重试。\(retained)"),
                 for: kind)
    }

    // MARK: - 下载完成与解压

    private func logSaveFailure(kind: ResourcePackKind, step: String, error: Error) {
        let nsError = error as NSError
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 保存尝试失败[\(step)]"
            + "（\(nsError.domain) \(nsError.code)）："
            + error.localizedDescription)
    }

    /// ResourcePacks 目录：不存在则建；是文件而非目录则删掉重建；
    /// 已存在则把 fileProtection 降为 none（锁屏后台完成时
    /// complete 类保护会让写入报 513）。目录里有基础包，
    /// 可写时绝不整目录删除。
    private func ensureResourcePacksDirectory(kind: ResourcePackKind) {
        let fileManager = FileManager.default
        let directory = AppPaths.resourcePacksDirectory
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(
            atPath: directory.path, isDirectory: &isDirectory)
        if exists, !isDirectory.boolValue {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) ResourcePacks 是文件不是目录，删除重建")
            try? fileManager.removeItem(at: directory)
        }
        if !fileManager.fileExists(atPath: directory.path) {
            do {
                try fileManager.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.none])
            } catch {
                logSaveFailure(kind: kind, step: "创建 ResourcePacks", error: error)
            }
        }
        // 已有目录可能带旧保护等级，显式降为 none 并记日志。
        do {
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.none],
                ofItemAtPath: directory.path)
        } catch {
            logSaveFailure(kind: kind, step: "ResourcePacks 保护降级", error: error)
        }
        let attrs = try? fileManager.attributesOfItem(atPath: directory.path)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) ResourcePacks 目录："
            + "可写 \(fileManager.isWritableFile(atPath: directory.path))，"
            + "保护 \(String(describing: attrs?[.protectionKey]))，"
            + "权限 \(String(describing: attrs?[.posixPermissions]))，"
            + "属主 \(String(describing: attrs?[.ownerAccountName]))")
    }

    private func prepareTargetDirectory(for target: URL, kind: ResourcePackKind) throws {
        let fileManager = FileManager.default
        let directory = target.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.none])
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.none],
            ofItemAtPath: directory.path)
    }

    /// partial 已完整：校验字节数后进解压。
    private func finalizeCompletedPartial(
        kind: ResourcePackKind, source: String, stagingURL: URL? = nil
    ) {
        let stagingURL = stagingURL ?? partialURL(for: kind)
        let size = ((try? FileManager.default.attributesOfItem(
            atPath: stagingURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 文件就绪 \(size) 字节（预期 \(expected)，来源：\(source)）")
        guard ResourcePackConfig.isAcceptedPackSize(size, for: kind) else {
            setState(.failed(message: source == "文件导入"
                ? "导入文件不完整（\(size)/\(expected) 字节），请重新选择文件导入。"
                : "下载不完整（\(size)/\(expected) 字节），请重试从断点续传。"),
                for: kind)
            return
        }
        clearResumeData(for: kind, reason: "下载完成")
        consecutiveFailures[kind] = 0
        let generation = currentGeneration(for: kind)
        setState(.extracting(progress: 0), for: kind)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.extractAndVerify(
                kind: kind, stagingURL: stagingURL,
                source: source, generation: generation)
        }
    }

    /// 校验 zip 完整性 -> 解压到临时目录 -> 内容校验 -> 替换正式目录。
    /// 任一步失败都保留旧包（此前先清旧目录，损坏包会毁掉可用旧包），
    /// 损坏时给明确提示：重新下载。
    private func extractAndVerify(
        kind: ResourcePackKind, stagingURL: URL, source: String, generation: Int
    ) {
        let fileManager = FileManager.default
        ensureResourcePacksDirectory(kind: kind)
        let destination = AppPaths.packDirectory(for: kind)
        let tempDestination = AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).tmp", isDirectory: true)
        // 解压未完成标记：崩溃时留盘，下次启动据此清理并提示手动重试；
        // 正常成功/失败/取消都由 defer 删除。
        let markerURL = extractionMarkerURL(for: kind)
        defer { try? fileManager.removeItem(at: markerURL) }
        do {
            let summary = try ZipExtractor.validate(zipAt: stagingURL)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) zip 校验通过（\(source)）：\(summary.entries) 个条目，"
                + "解压约 \(summary.uncompressedBytes) 字节，开始解压")
            try? fileManager.removeItem(at: tempDestination)
            // 解压前空间预检（P0）：解压后文件 + 余量，staging zip
            // 已在盘不重复计；不足时保留完整文件，提示清空间后重试，
            // 不解压到一半写满磁盘崩溃。
            let requiredBytes = Int64(clamping: summary.uncompressedBytes)
                + 100_000_000
            if let available = try? AppPaths.documentsDirectory.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            ).volumeAvailableCapacityForImportantUsage, available < requiredBytes {
                let needGB = Double(requiredBytes) / 1_000_000_000
                let haveGB = Double(available) / 1_000_000_000
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 解压被空间预检拦截：需约 \(needGB) GB，"
                    + "可用约 \(haveGB) GB，完整文件保留")
                throw NSError(domain: "ViceRadio", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: String(
                        format: "存储空间不足：解压需预留约 %.1f GB，当前可用约 %.1f GB。"
                            + "完整文件已保留，清出空间后点重试即可解压，不用重新下载/导入。",
                        needGB, haveGB)])
            }
            if let available = try? AppPaths.documentsDirectory.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            ).volumeAvailableCapacityForImportantUsage {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 解压前可用空间约 "
                    + "\(Double(available) / 1_000_000_000) GB，开始解压")
            }
            ensureResourcePacksDirectory(kind: kind)
            try? "\(Date())\n".write(
                to: markerURL, atomically: true, encoding: .utf8)
            // 进度节流 ≤4 次/秒（P0）：解压回调按 512 KiB 分块触发，
            // 每次都刷 @Published 会塞爆主队列；检查点日志由
            // ZipExtractor 按条目/每 64 MiB 回调，不受节流影响。
            var lastExtractPublish = Date.distantPast
            try ZipExtractor.extract(
                zipAt: stagingURL, to: tempDestination,
                progress: { progress in
                    guard self.currentGeneration(for: kind) == generation else { return }
                    let now = Date()
                    guard progress >= 1
                        || now.timeIntervalSince(lastExtractPublish) >= 0.25
                    else { return }
                    lastExtractPublish = now
                    self.setState(.extracting(progress: progress), for: kind)
                },
                checkpoint: { message in
                    DiagnosticLog.shared.logPack("\(kind.displayName) \(message)")
                })
            // 解压期间用户取消/删除：代次已变，不替换正式目录、不改状态。
            guard currentGeneration(for: kind) == generation else {
                try? fileManager.removeItem(at: tempDestination)
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 解压已被取消，临时目录已清理")
                return
            }
            // 内容校验（在临时目录上做，通过才替换正式目录）。
            if kind == .police {
                let located = AppPaths.locatePacks(in: tempDestination)[.police]
                let hasTemplates = located.map {
                    fileManager.fileExists(atPath: $0.directory
                        .appendingPathComponent("dct.entries.bin").path)
                    && fileManager.fileExists(atPath: $0.directory
                        .appendingPathComponent("dct.packets.bin").path)
                } ?? false
                guard located != nil, hasTemplates else {
                    throw NSError(domain: "ViceRadio", code: 1, userInfo: [
                        NSLocalizedDescriptionKey:
                            "警用包解压后缺失 police 库或 dct 模板文件，包内容可能与预期不符。"])
                }
                // 0.2.2（P2）：带 manifest 时按上游轨数基线校一次，防止导入残缺/旧版警用包。
                if let man = ResourcePackConfig.installedManifest(at: tempDestination, lib: "police"),
                   let tracks = (man["tracks"] as? NSNumber)?.intValue {
                    guard tracks >= ResourcePackConfig.upstreamPoliceMinTracks else {
                        throw NSError(domain: "ViceRadio", code: 4, userInfo: [
                            NSLocalizedDescriptionKey:
                                "警用包 manifest tracks=\(tracks) 低于上游基线 "
                                + "\(ResourcePackConfig.upstreamPoliceMinTracks)，包版本过旧或不完整。"])
                    }
                }
            }
            if kind == .base {
                let located = AppPaths.locatePacks(in: tempDestination)
                let missing = [LibraryKind.radio, .music, .npc]
                    .filter { located[$0] == nil }
                guard missing.isEmpty else {
                    let names = missing.map(\.rawValue).joined(separator: "、")
                    throw NSError(domain: "ViceRadio", code: 2, userInfo: [
                        NSLocalizedDescriptionKey:
                            "资源包解压后缺失 \(names) 库文件（fp_index.bin/subtitles.sqlite），包内容可能与预期不符。"])
                }
            }
            // 校验全过：备份旧目录 → 移入新目录 → 成功再删备份。
            // 0.2.2（P1）：move 失败/中途被杀时旧包可从 .bak 恢复，不再先删后移丢包。
            let backup = AppPaths.resourcePacksDirectory
                .appendingPathComponent("\(kind.directoryName).bak", isDirectory: true)
            // 0.2.4：事务化替换（备份→移入→失败回滚→成功删备份），与测试共用同一实现。
            try PackDirectoryInstaller.install(staged: tempDestination, to: destination,
                                               backup: backup, fileManager: fileManager)
            try? fileManager.removeItem(at: stagingURL)
            clearResumeData(for: kind, reason: "解压完成")
            DiagnosticLog.shared.logPack("\(kind.displayName) 解压校验完成，已就绪（\(source)）")
            setConsecutiveNotReadyLaunches(0, for: kind)
            setState(.ready, for: kind)
        } catch {
            try? fileManager.removeItem(at: tempDestination)
            guard currentGeneration(for: kind) == generation else { return }
            let detail = error.localizedDescription
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 校验/解压失败（\(source)）：\(detail)")
            if let zipError = error as? ZipExtractorError,
               case .corruptedArchive = zipError {
                // 损坏包留着没用，删暂存文件；提示重新获取。
                try? fileManager.removeItem(at: stagingURL)
                setState(.failed(message: source == "文件导入"
                    ? "\(detail)。导入的 zip 已损坏，请换一份完整文件重新导入。"
                    : "\(detail)。文件已损坏，请重新下载。"),
                    for: kind)
            } else {
                // 完整文件保留，点重试会直接再试解压，不重新下载。
                setState(.failed(message: detail), for: kind)
            }
        }
    }

    // MARK: - 0.2.0(8) 基础包三包下载器

    private func baseSubPartialURL(lib: String) -> URL {
        AppPaths.resourcePacksDirectory.appendingPathComponent("base-\(lib).zip")
    }

    private func baseSubTempDirectory(lib: String) -> URL {
        AppPaths.resourcePacksDirectory.appendingPathComponent("base-\(lib).tmp", isDirectory: true)
    }

    private func baseSubPartialBytes(lib: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(
            atPath: baseSubPartialURL(lib: lib).path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 该分片对应库是否已安装且版本（tracks / music cues）达标。
    private func isBaseSubPackCurrent(
        _ pack: ResourcePackConfig.BaseSubPack,
        located: [LibraryKind: ResourcePackFiles]
    ) -> Bool {
        guard let kind = LibraryKind(rawValue: pack.lib), let files = located[kind] else {
            return false
        }
        guard let man = ResourcePackConfig.installedManifest(at: files.directory, lib: pack.lib),
              let tracks = (man["tracks"] as? NSNumber)?.intValue,
              tracks == pack.tracks else { return false }
        if pack.lib == "music" {
            let cues = (man["cues"] as? NSNumber)?.intValue ?? 0
            let revision = man["subtitle_revision"] as? String
            if cues < pack.cues && revision != "1.3.0" { return false }
        }
        return true
    }

    /// 资源包页用：该分片库是否已就绪（已装库不重下）。
    func isBaseSubPackInstalled(_ pack: ResourcePackConfig.BaseSubPack) -> Bool {
        isBaseSubPackCurrent(pack, located: AppPaths.locateBasePacks())
    }

    /// 资源包页用：该分片当前进度（0..1，已安装返回 1，未开始返回 nil）。
    func baseSubPackProgress(for lib: String) -> Double? {
        guard let pack = ResourcePackConfig.baseSubPacks.first(where: { $0.lib == lib }) else {
            return nil
        }
        if isBaseSubPackInstalled(pack) { return 1 }
        if baseSubActivePack?.lib == lib, let p = baseSubProgress[lib], p > 0 { return p }
        if let p = baseSubProgress[lib], p >= 1 { return 1 }
        let partial = baseSubPartialBytes(lib: lib)
        guard partial > 0 else { return nil }
        return min(1, Double(partial) / Double(pack.bytes))
    }

    /// 三包分片在盘上的续传进度（无分片返回 nil；含已安装库的字节）。
    private func baseSubPausedProgress() -> Double? {
        let located = AppPaths.locateBasePacks()
        var done: Int64 = 0
        var hasPartial = false
        for pack in ResourcePackConfig.baseSubPacks {
            if isBaseSubPackCurrent(pack, located: located) {
                done += pack.bytes
                continue
            }
            let partial = min(baseSubPartialBytes(lib: pack.lib), pack.bytes)
            if partial > 0 { hasPartial = true; done += partial }
        }
        guard hasPartial else { return nil }
        let total = ResourcePackConfig.baseSubPacksTotalBytes
        return total > 0 ? Double(min(done, total)) / Double(total) : 0
    }

    private static func sha256Hex(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = (try? handle.read(upToCount: 4 * 1024 * 1024)) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 启动三包下载：跳过已装/已达标库，只下缺的包。
    private func startBaseSubPackDownload(generation: Int) {
        guard baseSubDownloader == nil, baseSubActivePack == nil else { return }
        let installed = AppPaths.locateBasePacks()
        let forceAll = state(for: .base) == .ready && isReadyOnDisk(.base)
        var queue: [ResourcePackConfig.BaseSubPack] = []
        var skipped: [String] = []
        var progressMap: [String: Double] = [:]
        for pack in ResourcePackConfig.baseSubPacks {
            if !forceAll, isBaseSubPackCurrent(pack, located: installed) {
                skipped.append(pack.lib)
                progressMap[pack.lib] = 1.0
            } else {
                queue.append(pack)
                progressMap[pack.lib] = 0
            }
        }
        guard !queue.isEmpty else {
            setState(.ready, for: .base)
            refreshIncrementStateFromDisk()
            return
        }
        // 空间预检：剩余下载字节 + 解压后空间（三库解压约 180 MB，留足余量）。
        let remaining = queue.reduce(Int64(0)) { sum, pack in
            sum + max(0, pack.bytes - min(baseSubPartialBytes(lib: pack.lib), pack.bytes))
        }
        let requiredBytes = remaining + 210_000_000 + 100_000_000
        if let available = try? AppPaths.documentsDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage, available < requiredBytes {
            let needGB = Double(requiredBytes) / 1_000_000_000
            let haveGB = Double(available) / 1_000_000_000
            DiagnosticLog.shared.logPack(
                "基础资源包三包下载被空间预检拦截：需约 \(needGB) GB，可用约 \(haveGB) GB")
            setState(.failed(message: String(
                format: "存储空间不足：需预留约 %.1f GB，当前可用约 %.1f GB。", needGB, haveGB
            )), for: .base)
            return
        }
        baseSubQueue = queue
        baseSubReadyBytes = 0
        baseSubTotalBytes = queue.reduce(Int64(0)) { $0 + $1.bytes }
        baseSubProgress = progressMap
        baseSubActivePack = nil
        baseSubSpeed = 0
        DiagnosticLog.shared.logPack(
            "基础资源包三包下载器启动：待下 \(queue.map(\.lib).joined(separator: "/"))，"
            + "合计 \(baseSubTotalBytes) 字节；跳过已装 \(skipped.isEmpty ? "无" : skipped.joined(separator: "/"))"
            + "（generation=\(generation)）")
        downloadNextBaseSubPack()
    }

    private func downloadNextBaseSubPack() {
        guard baseSubActivePack == nil else { return }
        guard !baseSubQueue.isEmpty else {
            finishBaseSubPacks()
            return
        }
        let pack = baseSubQueue.removeFirst()
        baseSubActivePack = pack
        let generation = currentGeneration(for: .base)
        let partial = baseSubPartialURL(lib: pack.lib)
        let existing = baseSubPartialBytes(lib: pack.lib)
        if existing == pack.bytes {
            DiagnosticLog.shared.logPack(
                "\(pack.displayName) 分片已完整（\(existing) 字节），校验 SHA-256 后合并，不重下")
            verifyAndInstallBaseSubPack(pack, partial: partial, generation: generation)
            return
        }
        if existing > pack.bytes {
            DiagnosticLog.shared.logPack(
                "\(pack.displayName) 分片大小异常（\(existing)/\(pack.bytes)），删除重下")
            try? FileManager.default.removeItem(at: partial)
        }
        let remaining = pack.bytes - min(baseSubPartialBytes(lib: pack.lib), pack.bytes)
        let overall = baseSubTotalBytes > 0
            ? Double(baseSubReadyBytes + (pack.bytes - remaining)) / Double(baseSubTotalBytes) : 0
        baseSubProgress[pack.lib] = baseSubTotalBytes > 0
            ? Double(pack.bytes - remaining) / Double(pack.bytes) : 0
        let info = DownloadProgress(
            fraction: overall, bytesWritten: baseSubReadyBytes + (pack.bytes - remaining),
            totalBytes: baseSubTotalBytes, bytesPerSecond: 0)
        downloadInfo[.base] = info
        setState(.downloading(progress: overall), for: .base)
        let downloader = BaseSubPackDownloader(
            pack: pack,
            partialURL: partial,
            onProgress: { [weak self] received, speed in
                DispatchQueue.main.async {
                    self?.handleBaseSubProgress(
                        pack: pack, received: received, speed: speed, generation: generation)
                }
            },
            onFinish: { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.currentGeneration(for: .base) == generation,
                          self.baseSubActivePack?.lib == pack.lib else { return }
                    self.baseSubDownloader = nil
                    switch result {
                    case .success:
                        self.verifyAndInstallBaseSubPack(
                            pack, partial: partial, generation: generation)
                    case .failure(let error):
                        self.baseSubFail(pack: pack, error: error, keepPartial: true)
                    }
                }
            })
        baseSubDownloader = downloader
        DiagnosticLog.shared.logPack(
            "\(pack.displayName) 开始分片下载：\(pack.url.absoluteString)"
            + "（\(existing)/\(pack.bytes) 字节）")
        downloader.start()
    }

    private func handleBaseSubProgress(
        pack: ResourcePackConfig.BaseSubPack, received: Int64, speed: Double, generation: Int
    ) {
        guard currentGeneration(for: .base) == generation,
              baseSubActivePack?.lib == pack.lib else { return }
        let clamped = min(received, pack.bytes)
        let libFraction = pack.bytes > 0 ? Double(clamped) / Double(pack.bytes) : 0
        let overallBytes = baseSubReadyBytes + clamped
        let overall = baseSubTotalBytes > 0
            ? Double(min(overallBytes, baseSubTotalBytes)) / Double(baseSubTotalBytes) : 0
        baseSubSpeed = speed
        baseSubProgress[pack.lib] = libFraction
        var info = downloadInfo[.base] ?? DownloadProgress()
        info.fraction = overall
        info.bytesWritten = overallBytes
        info.totalBytes = baseSubTotalBytes
        info.bytesPerSecond = speed
        downloadInfo[.base] = info
        setState(.downloading(progress: overall), for: .base)
    }

    private func verifyAndInstallBaseSubPack(
        _ pack: ResourcePackConfig.BaseSubPack, partial: URL, generation: Int
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let hash = Self.sha256Hex(of: partial)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentGeneration(for: .base) == generation,
                      self.baseSubActivePack?.lib == pack.lib else { return }
                guard hash == pack.sha256 else {
                    DiagnosticLog.shared.logPack(
                        "\(pack.displayName) SHA-256 不符（\(hash)），删除分片重下")
                    try? FileManager.default.removeItem(at: partial)
                    self.baseSubFail(
                        pack: pack,
                        error: NSError(domain: "ViceRadio.PackInstall", code: 3, userInfo: [
                            NSLocalizedDescriptionKey: "分片 SHA-256 校验失败，已删除，请重试重新下载"]),
                        keepPartial: false)
                    return
                }
                DiagnosticLog.shared.logPack(
                    "\(pack.displayName) SHA-256 校验通过（\(pack.bytes) 字节），解压并合并")
                self.installBaseSubPack(pack, partial: partial, generation: generation)
            }
        }
    }

    private func installBaseSubPack(
        _ pack: ResourcePackConfig.BaseSubPack, partial: URL, generation: Int
    ) {
        let extractingBase = baseSubTotalBytes > 0
            ? Double(baseSubReadyBytes) / Double(baseSubTotalBytes) : 0
        setState(.extracting(progress: extractingBase), for: .base)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            let tmp = AppPaths.resourcePacksDirectory
                .appendingPathComponent("base-\(pack.lib).tmp", isDirectory: true)
            do {
                try? fm.removeItem(at: tmp)
                _ = try ZipExtractor.validate(zipAt: partial)
                try ZipExtractor.extract(zipAt: partial, to: tmp, progress: nil, checkpoint: nil)
                guard let libKind = LibraryKind(rawValue: pack.lib),
                      let slice = AppPaths.locatePacks(in: tmp)[libKind] else {
                    throw NSError(domain: "ViceRadio.PackInstall", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "\(pack.displayName) 解压后缺少 \(pack.lib) 库文件（fp_index.bin/subtitles.sqlite）"])
                }
                if let man = ResourcePackConfig.installedManifest(at: tmp, lib: pack.lib),
                   let tracks = (man["tracks"] as? NSNumber)?.intValue, tracks != pack.tracks {
                    throw NSError(domain: "ViceRadio.PackInstall", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "\(pack.displayName) manifest tracks=\(tracks) 与预期 \(pack.tracks) 不符"])
                }
                let baseDir = AppPaths.packDirectory(for: .base)
                try fm.createDirectory(
                    at: baseDir, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.none])
                let target = baseDir.appendingPathComponent(pack.lib, isDirectory: true)
                let backup = baseDir.appendingPathComponent("\(pack.lib).bak", isDirectory: true)
                // 0.2.4：事务化替换（失败自动回滚旧库），与测试共用同一实现。
                try PackDirectoryInstaller.install(staged: slice.directory, to: target,
                                                   backup: backup, fileManager: fm)
                try? fm.removeItem(at: tmp)
                try? fm.removeItem(at: partial)
                DispatchQueue.main.async {
                    guard let self, self.currentGeneration(for: .base) == generation,
                          self.baseSubActivePack?.lib == pack.lib else { return }
                    self.baseSubReadyBytes += pack.bytes
                    self.baseSubProgress[pack.lib] = 1.0
                    self.baseSubActivePack = nil
                    DiagnosticLog.shared.logPack(
                        "\(pack.displayName) 已合并入基础包目录（\(target.path)）")
                    self.downloadNextBaseSubPack()
                }
            } catch {
                try? fm.removeItem(at: tmp)
                DispatchQueue.main.async {
                    guard let self, self.currentGeneration(for: .base) == generation,
                          self.baseSubActivePack?.lib == pack.lib else { return }
                    self.baseSubFail(pack: pack, error: error, keepPartial: true)
                }
            }
        }
    }

    private func baseSubFail(
        pack: ResourcePackConfig.BaseSubPack, error: Error, keepPartial: Bool
    ) {
        baseSubDownloader = nil
        baseSubActivePack = nil
        baseSubQueue.removeAll()
        if !keepPartial {
            try? FileManager.default.removeItem(at: baseSubPartialURL(lib: pack.lib))
        }
        downloadInfo[.base] = nil
        let detail = error.localizedDescription
        DiagnosticLog.shared.logPack("\(pack.displayName) 下载/安装失败：\(detail)")
        setState(.failed(message: "\(pack.displayName)：\(detail)"), for: .base)
    }

    private func finishBaseSubPacks() {
        baseSubDownloader = nil
        baseSubActivePack = nil
        downloadInfo[.base] = nil
        let missing = AppPaths.missingBaseLibraries
        let matches = ResourcePackConfig.installedVersionMatches(
            at: AppPaths.packDirectory(for: .base), kind: .base)
        if missing.isEmpty && matches {
            baseSubProgress = Dictionary(
                uniqueKeysWithValues: ResourcePackConfig.baseSubPacks.map { ($0.lib, 1.0) })
            DiagnosticLog.shared.logPack("基础资源包三包（music/radio/npc）全部就绪")
            clearResumeData(for: .base, reason: "三包安装完成")
            setState(.ready, for: .base)
            refreshIncrementStateFromDisk()
        } else {
            let names = missing.map(\.rawValue).joined(separator: "、")
            setState(.failed(message: "三包安装后仍缺少 \(names.isEmpty ? "版本匹配的库" : names)"),
                     for: .base)
        }
    }

    // MARK: - 内部

    private func setState(_ state: ResourcePackState, for kind: ResourcePackKind) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch kind {
            case .base: self.basePackState = state
            case .police: self.policePackState = state
            }
        }
    }

    private func kind(for task: URLSessionTask) -> ResourcePackKind? {
        task.taskDescription?
            .split(separator: "|").first
            .flatMap { ResourcePackKind(rawValue: String($0)) }
    }

    /// taskDescription 格式 kind|generation；旧版分段任务
    /// （四段）返回 nil，回调按当前代次接受、完成时走失败重试。
    private func generation(for task: URLSessionTask) -> Int? {
        let parts = (task.taskDescription ?? "").split(separator: "|")
        guard parts.count == 2 else { return nil }
        return Int(parts[1])
    }

    private func isCurrent(_ task: URLSessionTask, kind: ResourcePackKind) -> Bool {
        guard let generation = generation(for: task) else { return true }
        return generation == currentGeneration(for: kind)
    }
}

// MARK: - 0.1.25 字幕增量 v1.3.0（纯字幕，不重下 1.83 GiB 警用包）

extension ResourcePackManager {
    /// 从盘上 base/music/manifest.json 判断增量是否已装（不覆盖进行中状态）。
    func refreshIncrementStateFromDisk() {
        switch incrementState {
        case .downloading, .installing: return
        default: break
        }
        guard isReadyOnDisk(.base) else {
            if incrementState == .installed { incrementState = .idle }
            return
        }
        let manifestURL = AppPaths.packDirectory(for: .base)
            .appendingPathComponent("music/manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let cues = (obj["cues"] as? NSNumber)?.intValue ?? 0
        let revision = obj["subtitle_revision"] as? String
        if cues >= ResourcePackConfig.musicIncrementCues || revision == "1.3.0" {
            incrementState = .installed
        } else if incrementState == .installed {
            incrementState = .idle
        }
    }

    /// 下载并安装 v1.3.0 字幕增量（约 1.7 MB）：校验字节数 + SHA-256 →
    /// 解压到临时目录 → 校验 music/subtitles.sqlite 与 manifest → 原子替换
    /// base/music/subtitles.sqlite。失败保留旧库不动，可重试。
    func installMusicIncrement() {
        guard !incrementState.isBusy else { return }
        guard isReadyOnDisk(.base) else {
            incrementState = .failed("基础资源包未就绪，请先下载基础资源包再安装字幕增量。")
            return
        }
        incrementState = .downloading
        DiagnosticLog.shared.logPack(
            "字幕增量 v1.3.0 开始下载（纯字幕，约 1.7 MB；不重下警用包）")
        URLSession.shared.dataTask(with: ResourcePackConfig.musicIncrementURL) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async {
                    self.incrementState = .failed("下载失败：\(error.localizedDescription)")
                }
                DiagnosticLog.shared.logPack("字幕增量 v1.3.0 下载失败：\(error.localizedDescription)")
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data else {
                DispatchQueue.main.async {
                    self.incrementState = .failed("下载失败：HTTP \(status)")
                }
                DiagnosticLog.shared.logPack("字幕增量 v1.3.0 下载失败：HTTP \(status)")
                return
            }
            guard Int64(data.count) == ResourcePackConfig.musicIncrementBytes else {
                let detail = "增量包大小不符：收到 \(data.count) 字节，期望 \(ResourcePackConfig.musicIncrementBytes) 字节"
                DispatchQueue.main.async { self.incrementState = .failed(detail) }
                DiagnosticLog.shared.logPack("字幕增量 v1.3.0 \(detail)")
                return
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == ResourcePackConfig.musicIncrementSHA256 else {
                let detail = "增量包 SHA-256 校验失败（文件可能损坏），请重试"
                DispatchQueue.main.async { self.incrementState = .failed(detail) }
                DiagnosticLog.shared.logPack("字幕增量 v1.3.0 \(detail)：\(digest)")
                return
            }
            DispatchQueue.main.async { self.incrementState = .installing }
            DispatchQueue.global(qos: .userInitiated).async {
                self.performIncrementInstall(data: data)
            }
        }.resume()
    }

    private func performIncrementInstall(data: Data) {
        let fm = FileManager.default
        let baseDir = AppPaths.packDirectory(for: .base)
        let musicDir = baseDir.appendingPathComponent("music", isDirectory: true)
        let musicDB = musicDir.appendingPathComponent("subtitles.sqlite")
        let workDir = AppPaths.resourcePacksDirectory
            .appendingPathComponent("increment.tmp", isDirectory: true)
        do {
            guard fm.fileExists(atPath: musicDB.path) else {
                throw NSError(domain: "ViceRadio", code: 21, userInfo: [
                    NSLocalizedDescriptionKey: "未找到 base/music/subtitles.sqlite，请先下载基础资源包。"])
            }
            try? fm.removeItem(at: workDir)
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: workDir) }

            let zipURL = workDir.appendingPathComponent("increment-v1.3.0.zip")
            try data.write(to: zipURL, options: .atomic)
            let summary = try ZipExtractor.validate(zipAt: zipURL)
            DiagnosticLog.shared.logPack(
                "字幕增量 zip 校验通过：\(summary.entries) 个条目，解压约 \(summary.uncompressedBytes) 字节")
            try ZipExtractor.extract(zipAt: zipURL, to: workDir)
            let extractedDir = workDir.appendingPathComponent("increment-v1.3.0", isDirectory: true)
            let extractedDB = extractedDir
                .appendingPathComponent("music/subtitles.sqlite")
            let extractedManifest = extractedDir
                .appendingPathComponent("music/manifest.json")
            guard fm.fileExists(atPath: extractedDB.path),
                  let manifestData = try? Data(contentsOf: extractedManifest),
                  let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any] else {
                throw NSError(domain: "ViceRadio", code: 22, userInfo: [
                    NSLocalizedDescriptionKey: "增量包结构不符：缺少 increment-v1.3.0/music/subtitles.sqlite。"])
            }
            let tracks = (manifest["tracks"] as? NSNumber)?.intValue ?? 0
            let cues = (manifest["cues"] as? NSNumber)?.intValue ?? 0
            let kind = manifest["kind"] as? String ?? ""
            guard tracks == ResourcePackConfig.musicIncrementTracks,
                  cues == ResourcePackConfig.musicIncrementCues,
                  kind == "subtitle-only" else {
                throw NSError(domain: "ViceRadio", code: 23, userInfo: [
                    NSLocalizedDescriptionKey:
                        "增量包内容校验失败（tracks=\(tracks) cues=\(cues) kind=\(kind)），旧字幕库保持不变。"])
            }
            let newDB = try Data(contentsOf: extractedDB)
            guard newDB.count > 3_000_000 else {
                throw NSError(domain: "ViceRadio", code: 24, userInfo: [
                    NSLocalizedDescriptionKey: "解压出的 subtitles.sqlite 过小，疑似损坏，旧字幕库保持不变。"])
            }
            // 原子整文件替换：.atomic 先写同目录临时文件再 rename，
            // 中途失败旧 music/subtitles.sqlite 不受影响；fp_index 与其余库不动。
            try newDB.write(to: musicDB, options: .atomic)
            try? manifestData.write(to: musicDir.appendingPathComponent("manifest.json"),
                                    options: .atomic)
            let detail = "tracks=\(tracks) cues=\(cues)"
            DiagnosticLog.shared.logPack(
                "字幕增量 v1.3.0 安装完成：已原子替换 base/music/subtitles.sqlite（\(detail)）；"
                + "fp_index / 警用包未改动，下次开始识别生效")
            DispatchQueue.main.async {
                self.incrementState = .installed
                self.subtitleRevision += 1
            }
        } catch {
            let detail = error.localizedDescription
            DiagnosticLog.shared.logPack("字幕增量 v1.3.0 安装失败：\(detail)")
            DispatchQueue.main.async {
                self.incrementState = .failed(detail)
            }
        }
    }
}

// MARK: - URLSessionDataDelegate（数据流直写 partial）

extension ResourcePackManager: URLSessionDataDelegate {
    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let kind = kind(for: dataTask),
              isCurrent(dataTask, kind: kind)
        else {
            completionHandler(.cancel)
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let existing = receivedBytes[kind] ?? partialBytes(for: kind)

        if Self.signatureExpiredStatuses.contains(status) {
            // 618：取消本次，换新链 Range 续传，partial 不清。
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 收到 HTTP \(status)，换新链续传"
                + "（partial 保留 \(existing) 字节）")
            completionHandler(.cancel)
            handleSignatureExpired(kind: kind, status: status)
            return
        }
        if status == 416 {
            // Range 不可满足：partial 已完整则直接解压，
            // 否则 partial 与服务器不一致，删掉从 0 下（日志明记）。
            completionHandler(.cancel)
            activeTasks[kind] = nil
            closePartialHandle(for: kind)
            if existing >= expected {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) HTTP 416 且 partial 已完整，直接校验解压")
                finalizeCompletedPartial(kind: kind, source: "下载")
            } else {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) HTTP 416，partial \(existing)/\(expected) "
                    + "与服务器不一致，删除 partial 从 0 重下")
                try? FileManager.default.removeItem(at: partialURL(for: kind))
                handleDownloadFailure(
                    kind: kind, reason: "断点与服务器不一致（HTTP 416）")
            }
            return
        }
        guard status == 200 || status == 206 else {
            completionHandler(.cancel)
            handleDownloadFailure(
                kind: kind, reason: httpFailureReason(status: status))
            return
        }
        // 响应头强校验（采纳 Kimi 修复包，2026-12-21）：把下到
        // 最后才暴露的拼接/大小错误提前到响应头拦下，不白下 2 GB。
        // 先校验后截断，校验失败时 partial 原样保留。
        let http = response as? HTTPURLResponse
        let contentRange = http?.value(forHTTPHeaderField: "Content-Range")
        // Content-Range: bytes <start>-<end>/<total>（total 可为 *）
        var rangeStart: Int64?
        var serverTotal: Int64 = -1
        if let contentRange {
            let parts = contentRange
                .replacingOccurrences(of: "bytes", with: "")
                .trimmingCharacters(in: .whitespaces)
                .split(separator: "/")
            if let rangePart = parts.first,
               let startText = rangePart.split(separator: "-").first {
                rangeStart = Int64(startText.trimmingCharacters(in: .whitespaces))
            }
            if parts.count > 1 {
                serverTotal = Int64(
                    parts[1].trimmingCharacters(in: .whitespaces)) ?? -1
            }
        }
        if status == 200, let http, http.expectedContentLength > 0 {
            serverTotal = http.expectedContentLength
        }
        // 1) 服务器文件总大小与内置 expectedBytes 不一致：立刻中止。
        if serverTotal > 0, serverTotal != expected {
            completionHandler(.cancel)
            let message = "服务器上的资源包是 \(serverTotal) 字节，"
                + "与 App 内置的 \(expected) 字节不一致"
                + "（上游可能重新打包过）。请更新 App 或让开发者同步"
                + "ResourcePackConfig.expectedBytes 后再下载，已中止以免白下。"
            DiagnosticLog.shared.logPack("\(kind.displayName) \(message)")
            handleDownloadFailure(kind: kind, reason: message)
            return
        }
        // 2) 206 起点必须等于本地已下字节（含本地为 0 时起点须为 0，
        //    补 Kimi 版缺口）；缺头部/偏移不符继续 append 文件必坏。
        if status == 206 {
            guard let rangeStart else {
                completionHandler(.cancel)
                handleDownloadFailure(
                    kind: kind,
                    reason: "续传响应缺少或无法解析 Content-Range"
                        + "（\(contentRange ?? "无")），无法确认写入偏移，"
                        + "已中止以免写坏已下部分")
                return
            }
            if rangeStart == 0, existing > 0 {
                // 服务器从头返回：等同忽略 Range，截断重写。
                restartPartialFromScratch(
                    kind: kind, existing: existing,
                    detail: "续传响应从 0 开始（\(contentRange ?? "")）")
            } else if rangeStart != existing {
                completionHandler(.cancel)
                handleDownloadFailure(
                    kind: kind,
                    reason: "续传偏移不一致：本地已下 \(existing) 字节，"
                        + "服务器却返回 \(contentRange ?? "")。"
                        + "已中止且未写入任何字节，请取消后重新下载")
                return
            } else {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) Range 续传确认：\(contentRange ?? "")")
            }
        }
        if existing > 0, status == 200 {
            // 服务器忽略 Range 返回整包：截断 partial 从头写，
            // 否则文件拼接损坏（正常 GitHub/S3 支持 Range）。
            restartPartialFromScratch(
                kind: kind, existing: existing,
                detail: "服务器忽略 Range 返回 200")
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard let kind = kind(for: dataTask),
              isCurrent(dataTask, kind: kind)
        else { return }
        // 超量拦截：累计接收超过预期（配置过期/代理改写/偏移错乱）
        // 立即中止，不写出超长坏文件。
        let expectedBytes = ResourcePackConfig.expectedBytes(for: kind)
        let alreadyReceived = receivedBytes[kind] ?? 0
        if alreadyReceived + Int64(data.count) > expectedBytes {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 接收数据超过预期："
                + "\(alreadyReceived + Int64(data.count))/\(expectedBytes) 字节，已中止")
            dataTask.cancel()
            handleDownloadFailure(
                kind: kind,
                reason: "接收数据超过预期大小（\(expectedBytes) 字节），"
                    + "响应与资源包配置不符")
            return
        }
        handleLock.lock()
        let handle = partialHandles[kind]
        var writeError: Error?
        if let handle {
            do { try handle.write(contentsOf: data) }
            catch { writeError = error }
        }
        handleLock.unlock()
        guard handle != nil else { return }
        if let writeError {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) partial 写入失败："
                + writeError.localizedDescription)
            dataTask.cancel()
            handleDownloadFailure(
                kind: kind,
                reason: "写入下载文件失败：\(writeError.localizedDescription)")
            return
        }
        let expected = expectedBytes
        let written = alreadyReceived + Int64(data.count)
        receivedBytes[kind] = written
        let now = Date()
        if let last = lastProgressPublish[kind],
           now.timeIntervalSince(last) < 0.25,
           written < expected {
            return
        }
        lastProgressPublish[kind] = now
        var ema = speedSamples[kind]?.ema ?? 0
        if let sample = speedSamples[kind] {
            let dt = now.timeIntervalSince(sample.time)
            if dt > 0.05, written >= sample.bytes {
                let instant = Double(written - sample.bytes) / dt
                ema = ema > 0 ? ema * 0.7 + instant * 0.3 : instant
            }
        }
        speedSamples[kind] = (now, written, ema)
        let progress = expected > 0 ? Double(written) / Double(expected) : 0
        lastFraction[kind] = progress
        let info = DownloadProgress(
            fraction: progress, bytesWritten: written,
            totalBytes: expected, bytesPerSecond: ema)
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = info
        }
        setState(.downloading(progress: progress), for: kind)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let kind = kind(for: task),
              isCurrent(task, kind: kind)
        else { return }
        if let error {
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled {
                // 暂停/取消/618 换链主动取消，状态已由对应逻辑设置。
                return
            }
            let reason: String
            switch nsError.code {
            case NSURLErrorTimedOut:
                reason = "下载超时（网络太慢或代理无响应）"
            case NSURLErrorNotConnectedToInternet:
                reason = "当前没有网络连接"
            case NSURLErrorNetworkConnectionLost:
                reason = "网络连接中断"
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost,
                 NSURLErrorDNSLookupFailed:
                reason = "无法连接下载服务器（请检查网络或代理）"
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorServerCertificateHasUnknownRoot:
                reason = "安全连接失败（请检查代理或系统时间）"
            default:
                reason = "下载中断：\(error.localizedDescription)（代码 \(nsError.code)）"
            }
            handleDownloadFailure(kind: kind, reason: reason)
            return
        }
        // 无错误完成：校验 partial 大小，完整才解压；
        // 不完整保留 partial，点重试 Range 续传。
        activeTasks[kind] = nil
        closePartialHandle(for: kind)
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let size = partialBytes(for: kind)
        guard ResourcePackConfig.isAcceptedPackSize(size, for: kind) else {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 下载结束但不完整：\(size)/\(expected) 字节，"
                + "partial 保留可续传")
            handleDownloadFailure(
                kind: kind,
                reason: "下载不完整（\(size)/\(expected) 字节）")
            return
        }
        consecutiveFailures[kind] = 0
        clearResumeData(for: kind, reason: "下载完成")
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 数据流下载完成 \(size) 字节，开始校验解压")
        finalizeCompletedPartial(kind: kind, source: "下载")
    }
}

// MARK: - 0.2.0(8) 基础包分片下载器

/// 单包分片下载：直写 partial 文件，支持 Range 续传（服务器忽略 Range 返回 200 时
/// 自动截断重写，不拼接坏文件）、进度节流回调与取消保留 partial。
/// 校验（SHA-256）与解压合并由 ResourcePackManager 负责。
final class BaseSubPackDownloader: NSObject, URLSessionDataDelegate {
    let pack: ResourcePackConfig.BaseSubPack
    let partialURL: URL
    private let onProgress: (Int64, Double) -> Void
    private let onFinish: (Result<Int64, Error>) -> Void

    private let lock = NSLock()
    private var cancelled = false
    private var completed = false
    /// 0.2.4：熄屏/切后台主动挂起（非失败），保留盘上分片，回前台自动续传。
    private var suspended = false
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var received: Int64 = 0
    /// 0.2.1：服务器忽略 Range 返回 200 时，丢弃流开头已有的字节，保留 partial 续传。
    private var skipBytes: Int64 = 0
    /// 0.2.4：动态选档（GitHub Range → 丢前缀 → 从 0；Gitee 直接丢前缀/从 0），失败步进；
    /// 任何一次尝试只要收到新字节就把失败步进清零，避免一次熄屏耗尽全部重试。
    private var failureStep = 0
    private var attemptStartBytes: Int64 = 0
    private var retryWorkItem: DispatchWorkItem?
    private var resumeWorkItem: DispatchWorkItem?
    private var backgroundObservers: [NSObjectProtocol] = []
    /// 0.2.2（P3）：主源失败时切到镜像源重试一次（GitHub ↔ Gitee）。
    private var fallbackURL: URL?
    private var triedFallback = false
    private var switchingSource = false
    private var startedAt = Date()
    private var lastPublish = Date.distantPast

    /// 单次激活期最多自动步进 2 档（最多 3 次请求）；收到新字节即重置。
    private static let maxFailureSteps = 2

    init(pack: ResourcePackConfig.BaseSubPack,
         partialURL: URL,
         onProgress: @escaping (Int64, Double) -> Void,
         onFinish: @escaping (Result<Int64, Error>) -> Void) {
        self.pack = pack
        self.partialURL = partialURL
        self.onProgress = onProgress
        self.onFinish = onFinish
        self.fallbackURL = ResourcePackConfig.mirrorURL(for: pack.url)
        super.init()
    }

    deinit {
        backgroundObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private var isSuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return suspended
    }

    /// 仅 GitHub 下载支持 Range 续传；Gitee 附件下载恒返回 200 全量流。
    private func supportsRange(_ url: URL) -> Bool {
        (url.host ?? "").lowercased().contains("github")
    }

    private func policy() -> DownloadResumePolicy {
        DownloadResumePolicy(supportsRange: supportsRange(pack.url))
    }

    private func currentOnDiskBytes() -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: partialURL.path))?[.size]
            as? NSNumber)?.int64Value ?? 0
    }

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.resourcePacksDirectory,
                                withIntermediateDirectories: true,
                                attributes: [.protectionKey: FileProtectionType.none])
        if !fm.fileExists(atPath: partialURL.path) {
            fm.createFile(atPath: partialURL.path, contents: nil,
                          attributes: [.protectionKey: FileProtectionType.none])
        }
        var existing = currentOnDiskBytes()
        if existing > pack.bytes {
            try? fm.removeItem(at: partialURL)
            fm.createFile(atPath: partialURL.path, contents: nil,
                          attributes: [.protectionKey: FileProtectionType.none])
            existing = 0
        }
        received = existing
        skipBytes = 0
        failureStep = 0
        startedAt = Date()
        lastPublish = Date.distantPast
        installLifecycleObservers()
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 24 * 3600
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let s = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        session = s
        runNextAttempt()
        onProgress(max(0, received), 0)
    }

    private func installLifecycleObservers() {
        backgroundObservers.forEach { NotificationCenter.default.removeObserver($0) }
        backgroundObservers.removeAll()
        let center = NotificationCenter.default
        backgroundObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.suspendForBackground()
        })
        backgroundObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.resumeFromBackground()
        })
    }

    /// 0.2.4：熄屏/切后台主动挂起——保留盘上分片，不计失败、不报错，回前台自动续传。
    private func suspendForBackground() {
        lock.lock()
        if completed || cancelled || suspended {
            lock.unlock()
            return
        }
        suspended = true
        lock.unlock()
        retryWorkItem?.cancel()
        retryWorkItem = nil
        resumeWorkItem?.cancel()
        resumeWorkItem = nil
        closeHandle()
        task?.cancel()
        // 断开旧任务引用：回前台建新请求前，旧任务的取消回调一律忽略（不算失败）。
        task = nil
        let onDisk = currentOnDiskBytes()
        DiagnosticLog.shared.logPack(
            "\(pack.displayName) App 进入后台/熄屏，下载已挂起（已下 "
            + "\(max(received, onDisk))/\(pack.bytes) 字节保留，回前台自动续传）")
    }

    private func resumeFromBackground() {
        lock.lock()
        let wasSuspended = suspended
        let shouldResume = wasSuspended && DownloadResumePolicy.shouldAutoResumeOnForeground(
            cancelled: cancelled, completed: completed)
        if shouldResume { suspended = false }
        lock.unlock()
        guard shouldResume else { return }
        DiagnosticLog.shared.logPack(
            "\(pack.displayName) 回到前台，自动从断点续传（盘上 "
            + "\(currentOnDiskBytes())/\(pack.bytes) 字节）")
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.runNextAttempt()
        }
        resumeWorkItem?.cancel()
        resumeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    /// 按盘上字节与失败步数选档发起一次尝试（range / plainSkip / plainZero）。
    private func runNextAttempt() {
        guard !isCancelled, !completed, !isSuspended, let session else { return }
        let fm = FileManager.default
        var onDisk = currentOnDiskBytes()
        // 先处理超出预期的异常分片（删除重下），再判断「盘上已完整」。
        if onDisk > pack.bytes {
            try? fm.removeItem(at: partialURL)
            fm.createFile(atPath: partialURL.path, contents: nil,
                          attributes: [.protectionKey: FileProtectionType.none])
            onDisk = 0
        } else if onDisk >= pack.bytes, pack.bytes > 0 {
            closeHandle()
            received = pack.bytes
            finish(.success(pack.bytes))
            return
        }
        let mode = policy().mode(stage: failureStep, existing: onDisk)
        closeHandle()
        if mode == .plainZero {
            if let h = try? FileHandle(forWritingTo: partialURL) {
                try? h.truncate(atOffset: 0)
                try? h.close()
            }
            received = 0
        } else {
            received = onDisk
        }
        do {
            let h = try FileHandle(forWritingTo: partialURL)
            try h.seekToEnd()
            handle = h
        } catch {
            finish(.failure(error))
            return
        }
        skipBytes = 0
        startedAt = Date()
        lastPublish = Date.distantPast
        attemptStartBytes = received
        switchingSource = false
        beginRequest(url: pack.url, on: session, allowRange: mode == .range)
    }

    private func beginRequest(url: URL, on session: URLSession, allowRange: Bool = false) {
        var request = URLRequest(url: url,
                                 cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: 120)
        request.setValue("ViceRadio/0.2.4", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if allowRange, received > 0 {
            request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range")
        }
        let t = session.dataTask(with: request)
        task = t
        t.resume()
    }

    /// 暂停/取消：取消任务并保留已写 partial；此路径不再回调 onFinish。
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        backgroundObservers.forEach { NotificationCenter.default.removeObserver($0) }
        backgroundObservers.removeAll()
        retryWorkItem?.cancel()
        retryWorkItem = nil
        resumeWorkItem?.cancel()
        resumeWorkItem = nil
        task?.cancel()
    }

    private func closeHandle() {
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
    }

    private func finish(_ result: Result<Int64, Error>) {
        guard !completed else { return }
        completed = true
        backgroundObservers.forEach { NotificationCenter.default.removeObserver($0) }
        backgroundObservers.removeAll()
        retryWorkItem?.cancel()
        retryWorkItem = nil
        resumeWorkItem?.cancel()
        resumeWorkItem = nil
        closeHandle()
        session?.finishTasksAndInvalidate()
        session = nil
        task = nil
        onFinish(result)
    }

    /// 0.2.4：判断 App 是否仍在前台；后台/未激活时回调只挂起，不消耗重试步进。
    private static func isAppActive() -> Bool {
        if Thread.isMainThread {
            return UIApplication.shared.applicationState == .active
        }
        var active = true
        DispatchQueue.main.sync { active = UIApplication.shared.applicationState == .active }
        return active
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === task else {
            completionHandler(.cancel)
            return
        }
        if isCancelled || isSuspended {
            completionHandler(.cancel)
            return
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 200 {
            // 0.2.2（P2）：先校服务器文件总长与配置一致，再决定是否丢前缀续写。
            let total = http?.expectedContentLength ?? -1
            guard DownloadResumePolicy.validateTotalLength(total, expectedBytes: pack.bytes) else {
                completionHandler(.cancel)
                finish(.failure(NSError(
                    domain: "ViceRadio.PackDownload", code: 200, userInfo: [
                        NSLocalizedDescriptionKey:
                            "\(pack.displayName) 服务器文件大小 \(total) 与预期 \(pack.bytes) 不一致，已中止"])))
                return
            }
            if received > 0 {
                // 0.2.1：服务器忽略 Range 从头返回（Gitee 常见）：丢弃流开头已有的字节，
                // 不截断已有分片，切后台中断后续传不再整包重下。
                skipBytes = received
            } else {
                try? handle?.truncate(atOffset: 0)
                try? handle?.seek(toOffset: 0)
                received = 0
                skipBytes = 0
            }
            completionHandler(.allow)
        } else if status == 206 {
            // 0.2.2（P2）+0.2.4：Content-Range 起点须等于本地已下字节、总长须等于预期，
            // 不符立刻中止保留分片，避免写坏分片到结尾才 SHA 失败。
            let cr = http?.value(forHTTPHeaderField: "Content-Range")
            guard DownloadResumePolicy.validateContentRange(
                cr, received: received, expectedBytes: pack.bytes) else {
                completionHandler(.cancel)
                finish(.failure(NSError(
                    domain: "ViceRadio.PackDownload", code: 206, userInfo: [
                        NSLocalizedDescriptionKey:
                            "\(pack.displayName) 续传响应区间不符（Content-Range=\(cr ?? "无")，"
                            + "本地已下 \(received)/\(pack.bytes)），已中止并保留分片"])))
                return
            }
            skipBytes = 0
            completionHandler(.allow)
        } else {
            completionHandler(.cancel)
            // 0.2.2（P3）：主源 HTTP 失败时切镜像源续传重试一次。
            if let fb = fallbackURL, !triedFallback, let s = self.session {
                triedFallback = true
                switchingSource = true
                DiagnosticLog.shared.logPack(
                    "\(pack.displayName) 主源 HTTP \(status)，切换镜像源重试")
                beginRequest(url: fb, on: s, allowRange: false)
                return
            }
            finish(.failure(NSError(
                domain: "ViceRadio.PackDownload", code: status, userInfo: [
                    NSLocalizedDescriptionKey: "\(pack.displayName) 下载失败（HTTP \(status)）"])))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task else { return }
        if isCancelled || isSuspended { return }
        guard let handle else { return }
        var chunk = data
        if skipBytes > 0 {
            if Int64(chunk.count) <= skipBytes {
                skipBytes -= Int64(chunk.count)
                return
            }
            chunk = chunk.subdata(in: chunk.startIndex.advanced(by: Int(skipBytes))..<chunk.endIndex)
            skipBytes = 0
        }
        guard !chunk.isEmpty else { return }
        do {
            try handle.write(contentsOf: chunk)
        } catch {
            task?.cancel()
            finish(.failure(error))
            return
        }
        received += Int64(chunk.count)
        // 0.2.4：有实际新字节说明链路可用，失败步进归零（长下载不会被累计失败误判耗尽）。
        // 0.2.5：步进归零规则收口到 DownloadResumePolicy，与自动化测试共用。
        if failureStep > 0, received > attemptStartBytes {
            failureStep = DownloadResumePolicy.nextFailureStep(
                current: failureStep, madeProgress: true,
                maxFailureSteps: Self.maxFailureSteps)
        }
        if received > pack.bytes {
            task?.cancel()
            finish(.failure(NSError(
                domain: "ViceRadio.PackDownload", code: 2, userInfo: [
                    NSLocalizedDescriptionKey:
                        "\(pack.displayName) 下载大小超出预期（\(received)/\(pack.bytes) 字节）"])))
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastPublish) >= 0.25 || received >= pack.bytes {
            lastPublish = now
            let elapsed = max(0.001, now.timeIntervalSince(startedAt))
            onProgress(received, Double(received) / elapsed)
        }
    }

    /// 0.2.4：延迟 0.8s 后按盘上字节与失败步进再试（关句柄，下一轮按盘上字节重新选档）。
    private func scheduleRetry() {
        closeHandle()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isCancelled, !self.isSuspended, !self.completed else { return }
            self.runNextAttempt()
        }
        retryWorkItem?.cancel()
        retryWorkItem = item
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        if switchingSource {
            // 主源任务被主动取消以切换镜像源，不算失败。
            switchingSource = false
            return
        }
        if isCancelled {
            // 暂停/取消：关句柄保留 partial（已写字节落盘），不回调上层。
            closeHandle()
            self.session?.finishTasksAndInvalidate()
            self.session = nil
            return
        }
        if isSuspended {
            // 0.2.4：主动挂起导致的取消，不是失败；等回前台 resumeFromBackground 续传。
            closeHandle()
            return
        }
        if let error {
            // 0.2.4：若回调到达时 App 已不在前台（熄屏/切后台），改为挂起而不是报错/耗重试。
            if DownloadResumePolicy.shouldSuspendOnInterruption(appActive: Self.isAppActive()) {
                suspendForBackground()
                return
            }
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled,
               currentOnDiskBytes() >= pack.bytes {
                closeHandle()
                received = currentOnDiskBytes()
                finish(.success(received))
                return
            }
            if DownloadResumePolicy.shouldRetryOnFailure(
                failureStep: failureStep, maxFailureSteps: Self.maxFailureSteps) {
                failureStep = DownloadResumePolicy.nextFailureStep(
                    current: failureStep, madeProgress: false,
                    maxFailureSteps: Self.maxFailureSteps)
                DiagnosticLog.shared.logPack(
                    "\(pack.displayName) 下载中断（\(ns.code) \(error.localizedDescription)），"
                    + "已下 \(max(received, currentOnDiskBytes()))/\(pack.bytes) 字节，"
                    + "0.8 秒后自动降级续传（第 \(failureStep)/\(Self.maxFailureSteps) 次）")
                scheduleRetry()
                return
            }
            let detail = DownloadErrorText.describe(error)
            finish(.failure(NSError(
                domain: "ViceRadio.PackDownload", code: ns.code, userInfo: [
                    NSLocalizedDescriptionKey:
                        "\(pack.displayName) \(detail)；已下 "
                        + "\(max(received, currentOnDiskBytes()))/\(pack.bytes) 字节已保留，点重试从断点续传"])))
            return
        }
        if received == pack.bytes {
            finish(.success(received))
        } else {
            finish(.failure(NSError(
                domain: "ViceRadio.PackDownload", code: 1, userInfo: [
                    NSLocalizedDescriptionKey:
                        "\(pack.displayName) 下载不完整（\(received)/\(pack.bytes) 字节），点重试从断点续传"])))
        }
    }
}
