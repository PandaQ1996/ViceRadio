import Foundation
import Darwin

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
            let conversationsURL = directory.appendingPathComponent("conversations.bin")
            located[library] = ResourcePackFiles(
                library: library,
                directory: directory,
                fingerprintIndexURL: indexURL,
                subtitleDatabaseURL: subtitleURL,
                conversationsURL: fileManager.fileExists(atPath: conversationsURL.path)
                    ? conversationsURL
                    : nil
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
            return "电台 / 歌曲 / NPC 指纹库与双语字幕库，识别功能必需。下载约 141 MiB，解压约 203 MB。"
        case .police:
            return "警察对讲指纹与字幕，下载约 1.87 GiB，解压约 2.1 GB，请预留约 4.5 GB 空间并用 Wi-Fi 下载。"
        }
    }
}

/// 资源包下载地址配置。
///
/// 基础包来自上游 GitHub Releases packs-v1.0.0（2026-12-06）：
/// 发布页 https://github.com/cuicui-V5/gtavi-radio-zh-android/releases/tag/packs-v1.0.0
/// base_packs.zip 为 141.1 MiB（147,961,270 B），解压约 202 MB，
/// 含 radio/music/npc 三包（每包 fp_index.bin + subtitles.sqlite +
/// manifest.json，不含 conversations.bin）。
///
/// 直链已于 2026-12-20 实测下载成功（非 404）。校验和（SHA256）
/// 上游未公布，下载后靠 locateBasePacks 三库齐全 + 引擎打开索引校验兜底。
enum ResourcePackConfig {
    /// 基础包下载已配置（警用包二期，未配置，见 isConfigured(for:)）。
    static let isConfigured = true
    static let basePackURL = URL(
        string: "https://github.com/cuicui-V5/gtavi-radio-zh-android/releases/download/packs-v1.0.0/base_packs.zip"
    )!
    /// 警用包：上游同 tag police_pack.zip（1.87 GiB，2,011,477,971 B，
    /// 2026-12-20 HEAD 验证直链存在）。默认关，开启开关后才可下载。
    static let policePackURL = URL(
        string: "https://github.com/cuicui-V5/gtavi-radio-zh-android/releases/download/packs-v1.0.0/police_pack.zip"
    )!

    static func isConfigured(for kind: ResourcePackKind) -> Bool {
        switch kind {
        case .base: return isConfigured
        case .police: return true
        }
    }

    /// 上游公布的 zip 字节数（下载完成校验完整性用）。
    static func expectedBytes(for kind: ResourcePackKind) -> Int64 {
        switch kind {
        case .base: return 147_961_270
        case .police: return 2_011_477_971
        }
    }

    static func url(for kind: ResourcePackKind) -> URL {
        switch kind {
        case .base: return basePackURL
        case .police: return policePackURL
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
        case .paused(let progress): return "已暂停 \(Int(progress * 100))%，可继续下载"
        case .extracting(let progress): return "解压中 \(Int(progress * 100))%"
        case .ready: return "已就绪"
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

    /// 警用库可选下载开关（二期），默认关，持久化。
    @Published var policePackEnabled: Bool {
        didSet { UserDefaults.standard.set(policePackEnabled, forKey: Self.policeEnabledKey) }
    }

    private static let policeEnabledKey = "resourcePacks.policeEnabled"

    /// 后台下载完成时系统唤醒 App 的回调（AppDelegate 转交，
    /// urlSessionDidFinishEvents 里调用，告诉系统事件处理完毕）。
    var backgroundCompletionHandler: (() -> Void)?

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
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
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
        refreshStatesFromDisk()
        // 旧版系统 resumeData 已作废（指向可能已被删的临时文件，
        // 2026-12-21 真机实证），清掉，续传只认 partial 文件大小。
        for kind in ResourcePackKind.allCases {
            clearResumeData(for: kind, reason: "改数据流直写，旧断点作废")
        }
        // 上次下载已完成但解压中途被杀：partial 已完整则续解压。
        resumePendingExtraction()
    }

    private func resumePendingExtraction() {
        for kind in ResourcePackKind.allCases
        where !state(for: kind).isBusy && state(for: kind) != .ready {
            guard partialBytes(for: kind)
                    == ResourcePackConfig.expectedBytes(for: kind)
            else { continue }
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 发现完整下载文件，续上次未完成的解压")
            finalizeCompletedPartial(kind: kind, source: "续解压")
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
        case .police:
            return AppPaths.locatePacks(
                in: AppPaths.packDirectory(for: .police))[.police] != nil
        }
    }

    func refreshStatesFromDisk() {
        for kind in ResourcePackKind.allCases {
            // 下载/解压中或刚失败的状态不被磁盘状态覆盖。
            if state(for: kind).isBusy { continue }
            if case .failed = state(for: kind) { continue }
            if isReadyOnDisk(kind) {
                setState(.ready, for: kind)
            } else if partialBytes(for: kind)
                        == ResourcePackConfig.expectedBytes(for: kind) {
                // 完整文件在盘但还没解压：点继续直接进解压。
                setState(.paused(progress: 1), for: kind)
            } else if partialBytes(for: kind) > 0 {
                let expected = ResourcePackConfig.expectedBytes(for: kind)
                let progress = expected > 0
                    ? Double(min(partialBytes(for: kind), expected))
                        / Double(expected) : 0
                setState(.paused(progress: progress), for: kind)
            } else {
                setState(.notDownloaded, for: kind)
            }
        }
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
        consecutiveFailures[kind] = 0
        bumpGeneration(for: kind)

        let expected = ResourcePackConfig.expectedBytes(for: kind)
        if partialBytes(for: kind) == expected {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 下载文件已完整，直接校验解压，不重新下载")
            finalizeCompletedPartial(kind: kind, source: "手动继续")
            return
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
        let extractedEstimate: Int64 = kind == .police ? 2_205_160_160 : 210_000_000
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
        // security-scoped 访问：picker 给的 URL 必须 start/stop 配对，
        // 复制全程持有；返回 false 时也继续尝试（本机文件可能仍可读，
        // 真不可读会在打开源文件时明确报错）。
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
            "\(kind.displayName) 文件导入复制完成，开始校验解压")
        finalizeCompletedPartial(
            kind: kind, source: "文件导入", stagingURL: target)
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
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 导入源文件：\(source.lastPathComponent)，"
            + "\(sourceSize) 字节（预期 \(expected)），"
            + "可读 \(fileManager.isReadableFile(atPath: source.path))")
        guard sourceSize == expected else {
            throw NSError(domain: "ViceRadio", code: 10, userInfo: [
                NSLocalizedDescriptionKey:
                    "文件大小不对（\(sourceSize)/\(expected) 字节），"
                    + "可能选错了文件，或这个 zip 本身下载不完整。"
                    + "\(kind == .police ? "警用包应选 police_pack.zip。" : "基础包应选 base_packs.zip。")"])
        }
        // 空间预检：复制一份 + 解压后文件同时在盘（同下载口径）。
        let extractedEstimate: Int64 = kind == .police ? 2_205_160_160 : 210_000_000
        let requiredBytes = expected + extractedEstimate + 100_000_000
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
                let fraction = expected > 0
                    ? Double(copied) / Double(expected) : 0
                let elapsed = now.timeIntervalSince(startTime)
                let info = DownloadProgress(
                    fraction: fraction, bytesWritten: copied,
                    totalBytes: expected,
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
            "\(kind.displayName) 导入复制 \(copied)/\(expected) 字节")
        guard copied == expected else {
            throw NSError(domain: "ViceRadio", code: 15, userInfo: [
                NSLocalizedDescriptionKey:
                    "复制不完整（\(copied)/\(expected) 字节），请重新导入。"])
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
        guard existing < expected else {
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
        request.setValue("ViceRadio/0.1.5", forHTTPHeaderField: "User-Agent")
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

    /// 暂停：取消任务，partial 已下字节保留，继续时 Range 续传。
    func pauseDownload(_ kind: ResourcePackKind) {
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
            size > 0 ? .paused(progress: progress) : .notDownloaded,
            for: kind)
    }

    func cancelDownload(_ kind: ResourcePackKind) {
        bumpGeneration(for: kind)
        activeTasks[kind]?.cancel()
        activeTasks[kind] = nil
        closePartialHandle(for: kind)
        consecutiveFailures[kind] = 0
        clearResumeData(for: kind, reason: "取消下载")
        try? FileManager.default.removeItem(at: partialURL(for: kind))
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = nil
        }
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 取消下载，partial 已删除")
        setState(.notDownloaded, for: kind)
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

    /// 把下载临时文件同步落盘到暂存位置（必须在
    /// didFinishDownloadingTo 回调返回前完成，返回后系统删临时文件）。
    ///
    /// 真机实证（2026-12-21 两次）：moveItem 报 NSCocoaErrorDomain
    /// 513 permission access ResourcePacks；FileHandle 分块 copy
    /// 兜底也报 513 couldn't be saved。源文件在
    /// /var/mobile/Library/Caches/com.apple.nsurlsessiond/Downloads/
    /// （后台 session 临时文件，TrollStore 容器下权限与普通沙盒不同），
    /// 目标目录 isWritableFile=true、旧目标不存在仍失败，疑似目录
    /// fileProtection（锁屏完成时 complete 类保护拒绝写入）或
    /// Cocoa 层权限检查误报。
    ///
    /// 策略：候选位置依次 tmp -> ResourcePacks -> ResourcePacks
    /// 唯一名 -> Documents；每个候选依次试 moveItem、FileHandle
    /// 流式 copy、POSIX open/read/write（绕 Cocoa 权限检查）；
    /// 落盘后校验字节数与源一致才算成功。每步错误码全记日志。
    private func moveDownloadedFile(
        from location: URL, kind: ResourcePackKind
    ) throws -> URL {
        let fileManager = FileManager.default
        let sourceSize = ((try? fileManager.attributesOfItem(
            atPath: location.path))?[.size] as? NSNumber)?.int64Value ?? -1
        let sourceAttrs = try? fileManager.attributesOfItem(atPath: location.path)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 保存下载文件：源 \(location.path)，"
            + "源大小 \(sourceSize)，"
            + "源可读 \(fileManager.isReadableFile(atPath: location.path))，"
            + "源保护 \(String(describing: sourceAttrs?[.protectionKey]))，"
            + "源权限 \(String(describing: sourceAttrs?[.posixPermissions]))，"
            + "源属主 \(String(describing: sourceAttrs?[.ownerAccountName]))")
        ensureResourcePacksDirectory(kind: kind)
        let stamp = Int(Date().timeIntervalSince1970)
        let candidates: [URL] = [
            URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("\(kind.directoryName).zip"),
            partialURL(for: kind),
            AppPaths.resourcePacksDirectory.appendingPathComponent(
                "\(kind.directoryName)-\(stamp).zip"),
            AppPaths.documentsDirectory
                .appendingPathComponent("\(kind.directoryName).zip"),
        ]
        var lastError: Error = NSError(domain: "ViceRadio", code: 513, userInfo: [
            NSLocalizedDescriptionKey: "所有候选位置保存均失败"])
        for target in candidates {
            // 源已被前一候选的 move 消费则不会走到这里（成功即 return）。
            guard fileManager.fileExists(atPath: location.path) else { break }
            do {
                try prepareTargetDirectory(for: target, kind: kind)
                if fileManager.fileExists(atPath: target.path) {
                    try fileManager.removeItem(at: target)
                }
            } catch {
                lastError = error
                logSaveFailure(kind: kind, step: "准备目标 \(target.path)", error: error)
                continue
            }
            // 1) moveItem
            do {
                try fileManager.moveItem(at: location, to: target)
                if verifySaved(target, sourceSize: sourceSize, kind: kind, via: "move") {
                    return target
                }
            } catch {
                lastError = error
                logSaveFailure(kind: kind, step: "move -> \(target.path)", error: error)
            }
            guard fileManager.fileExists(atPath: location.path) else { break }
            // 2) FileHandle 流式 copy（读源写目标，不经 copyItem）
            do {
                try streamCopy(from: location, to: target, kind: kind)
                if verifySaved(target, sourceSize: sourceSize, kind: kind, via: "FileHandle copy") {
                    try? fileManager.removeItem(at: location)
                    return target
                }
            } catch {
                lastError = error
                logSaveFailure(kind: kind, step: "FileHandle copy -> \(target.path)", error: error)
                try? fileManager.removeItem(at: target)
            }
            // 3) POSIX 直读写（绕 NSCocoa 513 权限检查）
            do {
                try posixCopy(from: location, to: target, kind: kind)
                if verifySaved(target, sourceSize: sourceSize, kind: kind, via: "POSIX copy") {
                    try? fileManager.removeItem(at: location)
                    return target
                }
            } catch {
                lastError = error
                logSaveFailure(kind: kind, step: "POSIX copy -> \(target.path)", error: error)
                try? fileManager.removeItem(at: target)
            }
        }
        throw lastError
    }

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

    private func verifySaved(
        _ target: URL, sourceSize: Int64, kind: ResourcePackKind, via: String
    ) -> Bool {
        let size = ((try? FileManager.default.attributesOfItem(
            atPath: target.path))?[.size] as? NSNumber)?.int64Value ?? -1
        let ok = sourceSize > 0 && size == sourceSize
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 保存校验[\(via)] \(target.path)："
            + "\(size)/\(sourceSize) 字节，\(ok ? "通过" : "不通过")")
        if !ok { try? FileManager.default.removeItem(at: target) }
        return ok
    }

    /// FileHandle 流式 copy：createFile 带 protection none，
    /// 读/写分别开句柄，失败能分清是源不可读还是目标不可写。
    private func streamCopy(from location: URL, to target: URL, kind: ResourcePackKind) throws {
        let fileManager = FileManager.default
        let created = fileManager.createFile(
            atPath: target.path, contents: nil,
            attributes: [.protectionKey: FileProtectionType.none])
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) createFile \(target.path)：\(created)")
        let reader: FileHandle
        do {
            reader = try FileHandle(forReadingFrom: location)
        } catch {
            logSaveFailure(kind: kind, step: "打开源文件读", error: error)
            throw error
        }
        let writer: FileHandle
        do {
            writer = try FileHandle(forWritingTo: target)
        } catch {
            try? reader.close()
            logSaveFailure(kind: kind, step: "打开目标文件写", error: error)
            throw error
        }
        defer {
            try? reader.close()
            try? writer.close()
        }
        while true {
            let chunk = try reader.read(upToCount: 8 * 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
        }
        try writer.synchronize()
    }

    /// POSIX 直读写兜底：open/read/write 不经 NSCocoa 权限检查，
    /// errno 全记日志。2 GB 分块，不占内存。
    private func posixCopy(from location: URL, to target: URL, kind: ResourcePackKind) throws {
        let srcFD = Darwin.open(location.path, O_RDONLY)
        guard srcFD >= 0 else {
            let code = errno
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) POSIX open 源失败 errno \(code)："
                + String(cString: strerror(code)))
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: "POSIX 打开源文件失败（errno \(code)）"])
        }
        defer { Darwin.close(srcFD) }
        let dstFD = Darwin.open(
            target.path, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o644))
        guard dstFD >= 0 else {
            let code = errno
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) POSIX open 目标失败 errno \(code)："
                + String(cString: strerror(code)))
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: "POSIX 打开目标文件失败（errno \(code)）"])
        }
        defer { Darwin.close(dstFD) }
        var buffer = [UInt8](repeating: 0, count: 8 * 1024 * 1024)
        while true {
            let readCount = Darwin.read(srcFD, &buffer, buffer.count)
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                let code = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                    NSLocalizedDescriptionKey: "POSIX 读源文件失败（errno \(code)）"])
            }
            var written = 0
            while written < readCount {
                let n = buffer.withUnsafeBufferPointer { ptr in
                    Darwin.write(dstFD, ptr.baseAddress! + written, readCount - written)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                        NSLocalizedDescriptionKey: "POSIX 写目标文件失败（errno \(code)）"])
                }
                written += n
            }
        }
        Darwin.fsync(dstFD)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) POSIX copy 完成：\(target.path)")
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
        guard size == expected else {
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
        do {
            let summary = try ZipExtractor.validate(zipAt: stagingURL)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) zip 校验通过（\(source)）：\(summary.entries) 个条目，"
                + "解压约 \(summary.uncompressedBytes) 字节，开始解压")
            try? fileManager.removeItem(at: tempDestination)
            try ZipExtractor.extract(zipAt: stagingURL, to: tempDestination) { progress in
                guard self.currentGeneration(for: kind) == generation else { return }
                self.setState(.extracting(progress: progress), for: kind)
            }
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
            // 校验全过：替换正式目录，删下载文件与旧断点信息。
            try? fileManager.removeItem(at: destination)
            try fileManager.moveItem(at: tempDestination, to: destination)
            try? fileManager.removeItem(at: stagingURL)
            clearResumeData(for: kind, reason: "解压完成")
            DiagnosticLog.shared.logPack("\(kind.displayName) 解压校验完成，已就绪（\(source)）")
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
        if existing > 0, status == 200 {
            // 服务器忽略 Range 返回整包：只能截断 partial 从头写，
            // 否则文件拼接损坏。日志明记（正常 GitHub/S3 支持 Range）。
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 服务器忽略 Range 返回 200，"
                + "截断 partial \(existing) 字节从头写")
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
        if status == 206, let http = response as? HTTPURLResponse,
           let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) Range 续传确认：\(contentRange)")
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
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let written = min((receivedBytes[kind] ?? 0) + Int64(data.count), expected)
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

    /// 后台事件回调保留（旧版后台 session 兼容，AppDelegate 转交）。
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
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
        guard size == expected else {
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
