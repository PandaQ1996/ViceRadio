import Foundation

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
    /// 已暂停，可断点续传（已下载字节保留在本机 partial 文件，杀进程不丢）。
    case paused(progress: Double)
    case extracting(progress: Double)
    case ready
    case failed(message: String)

    var isBusy: Bool {
        switch self {
        case .downloading, .extracting: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .notDownloaded: return "未下载"
        case .downloading(let progress): return "下载中 \(Int(progress * 100))%"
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
/// 下载用后台 URLSessionDownloadTask 分段 Range 手动断点
/// （不用 resumeData，见 ResourcePackManager 内注释）；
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

    /// 手动断点下载（2026-12-21 HTTP 618 修复）：
    ///
    /// GitHub Release 直链会 302 到带 JWT 签名的临时链接，签名几分钟
    /// 就过期（过期返回 HTTP 618 / jwt:expired）。旧版用系统
    /// resumeData 续传，resumeData 里存的是旧签名 URL，暂停久了或
    /// 慢速下载中途过期，续传必 618，且旧代码 HTTP 非 2xx 只报错
    /// 不重试，用户点「重试」还是拿同一份旧 resumeData，死循环。
    ///
    /// 新方案完全不用 resumeData：
    /// - 已下载字节保留在本机 partial 文件（ResourcePacks/<包>.zip）；
    /// - 每次请求都向原始 github.com 直链发 Range: bytes=<已下>-<段尾>，
    ///   302 拿到的永远是新鲜签名链接；校验 206 + Content-Range 后
    ///   把该段追加写入 partial；服务器回 200（忽略 Range）则按整包
    ///   文件处理，大小对上就直接用，对不上丢弃重试；
    /// - 分段下载（按实测速度动态定段长，目标约 60 秒一段，
    ///   2 MiB…64 MiB）：段内签名过期/断网只丢这一段，已提交的
    ///   partial 不受影响；618/403/416 等自动清旧断点信息、
    ///   换新鲜链接重试，连续失败上限 5 次防死循环。
    ///
    /// 后台/锁屏取舍：仍用 background URLSession，每个分段是一个
    /// 后台 downloadTask，锁屏/切后台/被杀进程时当前段由系统继续下；
    /// 段完成时系统唤醒 App（sessionSendsLaunchEvents），App 追加
    /// partial 并立刻发下一段。代价是每段完成都要唤醒一次 App
    /// （段长已按约 60 秒控制唤醒频率），且暂停时当前未下完的
    /// 一段会被丢弃（最多一段的量），已提交的 partial 保留。
    /// 自动重试的短暂等待若恰逢 App 被挂起，会等下次唤醒/打开 App
    /// 后由用户点「继续下载」接上，partial 不丢。
    static let backgroundSessionIdentifier = "com.pandaq.vicesubtitles.resourcepacks"
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(
            withIdentifier: Self.backgroundSessionIdentifier)
        // 非 discretionary：不让系统为了省电把大文件下载无限期推迟。
        config.isDiscretionary = false
        // 下载完成/失败时系统在后台唤醒 App 交付事件。
        config.sessionSendsLaunchEvents = true
        // 网络抖动/代理断开时等待恢复而不是直接失败；
        // 大文件走系统流式写盘（downloadTask 本身不占内存）。
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    /// 一个分段任务的上下文。taskDescription 里同步编码一份
    /// （kind|offset|end|generation），App 被杀后重连后台任务时可恢复。
    private struct ChunkContext {
        let kind: ResourcePackKind
        /// 本段在完整文件中的起始字节（= 请求时的 partial 大小）。
        let offset: Int64
        /// 本段期望的结束字节（含）。
        let end: Int64
        let generation: Int
        /// 服务器忽略 Range 回 200 整包时置 true，进度按整包算。
        var isFullFileResponse = false
        var loggedHTTPError = false
    }

    /// 连续失败自动重试上限（618 换新鲜链接、断网重连等共用计数，
    /// 任一分段成功即清零；手动点下载/重试也清零）。
    private static let maxAutoRetries = 5

    private var activeTasks: [ResourcePackKind: URLSessionDownloadTask] = [:]
    private var activeContexts: [ResourcePackKind: ChunkContext] = [:]
    private var consecutiveFailures: [ResourcePackKind: Int] = [:]
    /// 代次：暂停/取消/手动重启时递增，旧任务回调与待执行的
    /// 自动重试凭代次不符被忽略，避免误触发。
    private var generations: [ResourcePackKind: Int] = [:]
    /// 速度采样（EMA 平滑）+ 进度节流：didWriteData 回调极频繁，
    /// 每次都刷 @Published 会把主队列塞爆（V3 大文件下载闪退主因）。
    private var speedSamples: [ResourcePackKind: (time: Date, bytes: Int64, ema: Double)] = [:]
    private var lastProgressPublish: [ResourcePackKind: Date] = [:]
    /// delegate 队列上的最近进度（失败日志用，避免跨线程读 @Published）。
    private var lastFraction: [ResourcePackKind: Double] = [:]

    /// partial 文件：已提交的下载字节，下载完成后即完整 zip，
    /// 直接进校验+解压。断点 = 这个文件的大小，不依赖任何签名 URL。
    private func partialURL(for kind: ResourcePackKind) -> URL {
        AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).zip")
    }

    private func partialBytes(for kind: ResourcePackKind) -> Int64 {
        let size = (try? partialURL(for: kind).resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return Int64(size)
    }

    /// 旧版 resumeData 文件位置。只用于清理：里面是已过期的签名 URL，
    /// 绝不能再拿来续传（HTTP 618 元凶）。
    private func legacyResumeDataURL(for kind: ResourcePackKind) -> URL {
        AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).resume")
    }

    private func clearLegacyResumeData(for kind: ResourcePackKind, reason: String) {
        let url = legacyResumeDataURL(for: kind)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 已清除旧版 resumeData（\(reason)），"
                + "旧签名链接已失效，不再用它续传")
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
        // 立即创建后台 session 并重连锁屏/杀进程期间未完成的任务，
        // 恢复进度显示；完成事件也会经 delegate 交付。
        reconnectBackgroundTasks()
        // 上次下载已完成但解压中途被杀：partial 已完整则续解压。
        resumePendingExtraction()
    }

    private func reconnectBackgroundTasks() {
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            for case let task as URLSessionDownloadTask in tasks
            where task.state == .running || task.state == .suspended {
                guard let context = self.parsedContext(for: task) else { continue }
                let kind = context.kind
                self.activeTasks[kind] = task
                self.activeContexts[kind] = context
                let expected = ResourcePackConfig.expectedBytes(for: kind)
                let received = min(task.countOfBytesReceived,
                                   context.end - context.offset + 1)
                let written = min(context.offset + max(received, 0), expected)
                let progress = expected > 0 ? Double(written) / Double(expected) : 0
                self.lastFraction[kind] = progress
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 重连后台分段任务 bytes=\(context.offset)-\(context.end)"
                    + "（约 \(Int(progress * 100))%）；若签名已过期将自动换新鲜链接续传")
                self.setState(.downloading(progress: progress), for: kind)
                if task.state == .suspended { task.resume() }
            }
        }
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
            clearLegacyResumeData(for: kind, reason: "状态刷新")
            // 下载/解压中或刚失败的状态不被磁盘状态覆盖
            // （失败信息要留给用户看，点重试时再走手动断点）。
            if state(for: kind).isBusy { continue }
            if case .failed = state(for: kind) { continue }
            if isReadyOnDisk(kind) {
                setState(.ready, for: kind)
            } else {
                let partial = partialBytes(for: kind)
                let expected = ResourcePackConfig.expectedBytes(for: kind)
                if partial > 0, partial < expected {
                    setState(.paused(
                        progress: Double(partial) / Double(expected)), for: kind)
                } else if partial >= expected {
                    // 完整文件在盘但还没解压（杀进程等）：显示已暂停，
                    // 点继续会直接进解压，不重新下载。
                    setState(.paused(progress: 1), for: kind)
                } else {
                    setState(.notDownloaded, for: kind)
                }
            }
        }
    }

    /// 手动下载/继续下载：保留本机 partial，从断点向原始直链
    /// 发 Range 请求（新鲜签名），绝不使用旧 resumeData。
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
        clearLegacyResumeData(for: kind, reason: "手动下载/重试")
        consecutiveFailures[kind] = 0
        bumpGeneration(for: kind)

        let expected = ResourcePackConfig.expectedBytes(for: kind)
        var partial = partialBytes(for: kind)
        if partial > expected {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 本机断点文件异常（\(partial) > 预期 \(expected) 字节），已清除从头下载")
            try? truncatePartial(for: kind, to: 0)
            partial = 0
        }
        if partial == expected {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 下载文件已完整（\(partial) 字节），直接校验解压，不重新下载")
            finalizeCompletedPartial(kind: kind, source: "手动继续")
            return
        }
        // 空间预检：剩余下载字节 + 解压后文件同时在盘。
        let extractedEstimate: Int64 = kind == .police ? 2_205_160_160 : 210_000_000
        let requiredBytes = (expected - partial) + extractedEstimate + 100_000_000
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
        DiagnosticLog.shared.logPack(
            partial > 0
                ? "\(kind.displayName) 从本机断点续传：已保留 \(partial)/\(expected) 字节"
                : "\(kind.displayName) 开始下载 \(ResourcePackConfig.url(for: kind).absoluteString)")
        startNextChunk(kind)
    }

    /// 失败后点「重试」：清旧 resumeData、清自动重试计数，
    /// 保留本机 partial，从断点换新鲜链接续传。
    func retryDownload(_ kind: ResourcePackKind) {
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 用户点重试：清除旧断点信息，保留本机已下载部分")
        download(kind)
    }

    /// 分段长度：按实测速度目标约 60 秒一段（签名有效期内下完），
    /// 连续失败时逐次减半（过期/慢速时更容易下完一段），
    /// 夹在 2 MiB…64 MiB 之间；无速度样本时 16 MiB。
    private func chunkBytes(for kind: ResourcePackKind) -> Int64 {
        var bytes: Int64 = 16 * 1024 * 1024
        if let ema = speedSamples[kind]?.ema, ema > 0 {
            bytes = Int64(ema * 60)
        }
        bytes >>= min(consecutiveFailures[kind] ?? 0, 3)
        let mib: Int64 = 1024 * 1024
        bytes = max(2 * mib, min(64 * mib, bytes))
        return max(mib, bytes / mib * mib)
    }

    /// 发下一个分段请求：原始 GitHub 直链 + Range 头。
    /// 每次都重新走 302，拿到的签名链接都是新鲜的。
    private func startNextChunk(_ kind: ResourcePackKind) {
        guard activeTasks[kind] == nil else { return }
        clearLegacyResumeData(for: kind, reason: "分段请求前")
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        var offset = partialBytes(for: kind)
        if offset > expected {
            try? truncatePartial(for: kind, to: 0)
            offset = 0
        }
        if offset == expected {
            finalizeCompletedPartial(kind: kind, source: "下载")
            return
        }
        let end = min(offset + chunkBytes(for: kind) - 1, expected - 1)
        var request = URLRequest(
            url: ResourcePackConfig.url(for: kind),
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: 120)
        request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        // Range 必须对应文件原始字节，禁止传输层压缩改写。
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("ViceRadio/0.1.5", forHTTPHeaderField: "User-Agent")

        let generation = currentGeneration(for: kind)
        let context = ChunkContext(
            kind: kind, offset: offset, end: end, generation: generation)
        let task = session.downloadTask(with: request)
        task.taskDescription = "\(kind.rawValue)|\(offset)|\(end)|\(generation)"
        activeTasks[kind] = task
        activeContexts[kind] = context
        if let sample = speedSamples[kind] {
            speedSamples[kind] = (Date(), offset, sample.ema)
        }
        let progress = Double(offset) / Double(expected)
        lastFraction[kind] = progress
        let info = DownloadProgress(
            fraction: progress, bytesWritten: offset, totalBytes: expected,
            bytesPerSecond: speedSamples[kind]?.ema ?? 0)
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = info
        }
        setState(.downloading(progress: progress), for: kind)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 请求分段 bytes=\(offset)-\(end)"
            + "（已保留 \(offset)/\(expected) 字节，"
            + "连续失败 \(consecutiveFailures[kind] ?? 0)/\(Self.maxAutoRetries)），"
            + "向原始直链发 Range 请求获取新鲜签名链接")
        task.resume()
    }

    /// 暂停：取消当前分段任务（不用 resumeData），已提交的
    /// partial 保留；当前段未下完的部分丢弃（最多一段）。
    func pauseDownload(_ kind: ResourcePackKind) {
        guard case .downloading = state(for: kind) else { return }
        bumpGeneration(for: kind)
        activeTasks[kind]?.cancel()
        activeTasks[kind] = nil
        activeContexts[kind] = nil
        clearLegacyResumeData(for: kind, reason: "暂停")
        let partial = partialBytes(for: kind)
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let progress = expected > 0 ? Double(partial) / Double(expected) : 0
        lastFraction[kind] = progress
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 已暂停：本机保留 \(partial)/\(expected) 字节"
            + "（\(Int(progress * 100))%），当前未下完的一段已丢弃，"
            + "继续时换新鲜链接从断点续传")
        setState(partial > 0 ? .paused(progress: progress) : .notDownloaded,
                 for: kind)
    }

    func cancelDownload(_ kind: ResourcePackKind) {
        bumpGeneration(for: kind)
        activeTasks[kind]?.cancel()
        activeTasks[kind] = nil
        activeContexts[kind] = nil
        consecutiveFailures[kind] = 0
        clearLegacyResumeData(for: kind, reason: "取消下载")
        // partial 一并删，避免下次启动被误判为断点/待解压。
        try? FileManager.default.removeItem(at: partialURL(for: kind))
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = nil
        }
        DiagnosticLog.shared.logPack("\(kind.displayName) 取消下载，本机断点已清除")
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

    // MARK: - 失败处理与自动重试

    /// 可自动换新鲜链接重试的 HTTP 状态码。
    /// 618 = GitHub 签名链接 jwt:expired；403/401/410 同属签名失效类；
    /// 416 = 断点位置不被服务器接受（清 partial 从头）；
    /// 408/425/429/5xx = 临时性服务端/限流问题。
    private static let retryableHTTPStatuses: Set<Int> = [
        401, 403, 408, 410, 416, 425, 429, 500, 502, 503, 504, 618,
    ]

    private func httpFailureReason(status: Int) -> String {
        switch status {
        case 618:
            return "下载链接已过期（HTTP 618，GitHub 临时签名失效）"
        case 401, 403:
            return "服务器拒绝了下载请求（HTTP \(status)，临时签名可能已失效）"
        case 410:
            return "下载链接已失效（HTTP 410）"
        case 416:
            return "断点位置不被服务器接受（HTTP 416）"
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

    /// 统一失败出口：记日志（含状态码/重试次数）、清旧 resumeData，
    /// 可重试且未超上限则短暂等待后换新鲜链接自动重试；
    /// 否则落失败状态，文案说明原因与已保留的断点。
    private func handleDownloadFailure(
        kind: ResourcePackKind,
        reason: String,
        retryable: Bool,
        truncatePartialFirst: Bool = false
    ) {
        activeTasks[kind] = nil
        activeContexts[kind] = nil
        clearLegacyResumeData(for: kind, reason: "下载失败")
        if truncatePartialFirst {
            try? truncatePartial(for: kind, to: 0)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 断点已清除，将从头下载")
        }
        let failures = (consecutiveFailures[kind] ?? 0) + 1
        consecutiveFailures[kind] = failures
        let partial = partialBytes(for: kind)
        let expected = ResourcePackConfig.expectedBytes(for: kind)

        if retryable, failures <= Self.maxAutoRetries {
            let delay = min(15.0, pow(2.0, Double(failures - 1)))
            let generation = currentGeneration(for: kind)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) \(reason)；已保留 \(partial)/\(expected) 字节，"
                + "\(Int(delay)) 秒后自动换新鲜链接重试"
                + "（第 \(failures)/\(Self.maxAutoRetries) 次）")
            setState(.downloading(
                progress: expected > 0 ? Double(partial) / Double(expected) : 0),
                for: kind)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + delay
            ) { [weak self] in
                guard let self,
                      self.currentGeneration(for: kind) == generation,
                      self.activeTasks[kind] == nil,
                      case .downloading = self.state(for: kind)
                else { return }
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 自动重试第 \(failures)/\(Self.maxAutoRetries) 次："
                    + "向原始直链重新请求")
                self.startNextChunk(kind)
            }
            return
        }

        let exhausted = retryable
            ? "已自动刷新链接重试 \(Self.maxAutoRetries) 次仍失败，"
            : ""
        let retained = partial > 0
            ? "已下载的 \(partial)/\(expected) 字节已保留，点重试会从断点续传。"
            : "点重试会重新下载。"
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 下载失败（连续失败 \(failures) 次）：\(reason)；"
            + "保留 \(partial)/\(expected) 字节")
        setState(.failed(message: "\(reason)。\(exhausted)"
            + "请检查网络或代理后重试。\(retained)"), for: kind)
    }

    // MARK: - partial 文件操作

    private func truncatePartial(for kind: ResourcePackKind, to size: Int64) throws {
        let url = partialURL(for: kind)
        if size == 0 {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(size))
    }

    /// 把下完的一段临时文件追加到 partial 尾部（先截到段起始位置，
    /// 保证 partial 恰好是 [0, offset) 再追加，不留空洞/重叠）。
    private func appendSegment(
        kind: ResourcePackKind, temporaryURL: URL, offset: Int64
    ) throws -> Int64 {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: AppPaths.resourcePacksDirectory, withIntermediateDirectories: true)
        let partial = partialURL(for: kind)
        if !fileManager.fileExists(atPath: partial.path) {
            fileManager.createFile(atPath: partial.path, contents: nil)
        }
        // partial 比段起始还短说明断点已损坏，截断补零只会拼出坏包。
        guard partialBytes(for: kind) >= offset else {
            throw NSError(domain: "ViceRadio", code: 3, userInfo: [
                NSLocalizedDescriptionKey:
                    "本机断点文件大小异常（\(partialBytes(for: kind)) < \(offset) 字节）"])
        }
        try truncatePartial(for: kind, to: offset)
        if offset == 0, !fileManager.fileExists(atPath: partial.path) {
            fileManager.createFile(atPath: partial.path, contents: nil)
        }
        let source = try FileHandle(forReadingFrom: temporaryURL)
        defer { try? source.close() }
        let destination = try FileHandle(forWritingTo: partial)
        defer { try? destination.close() }
        _ = try destination.seekToEnd()
        while let chunk = try source.read(upToCount: 1024 * 1024),
              !chunk.isEmpty {
            try destination.write(contentsOf: chunk)
        }
        return partialBytes(for: kind)
    }

    /// partial 已完整：校验字节数后进解压。
    private func finalizeCompletedPartial(kind: ResourcePackKind, source: String) {
        let size = partialBytes(for: kind)
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 下载完成 \(size) 字节（预期 \(expected)，来源：\(source)）")
        guard size == expected else {
            setState(.failed(message:
                "下载不完整（\(size)/\(expected) 字节），请重试从断点续传。"),
                for: kind)
            return
        }
        clearLegacyResumeData(for: kind, reason: "下载完成")
        consecutiveFailures[kind] = 0
        let generation = currentGeneration(for: kind)
        let stagingURL = partialURL(for: kind)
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
            clearLegacyResumeData(for: kind, reason: "解压完成")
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
                // 损坏包留着没用，删下载文件；提示重新下载。
                try? fileManager.removeItem(at: stagingURL)
                setState(.failed(message:
                    "\(detail)。文件已损坏，请重新下载。"),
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

    /// 从 taskDescription 恢复分段上下文（旧版任务只有 kind，
    /// 按当前 partial 大小到文件尾兜底；失败后会自动换新鲜链接重试）。
    private func parsedContext(for task: URLSessionTask) -> ChunkContext? {
        guard let kind = kind(for: task) else { return nil }
        let parts = (task.taskDescription ?? "").split(separator: "|")
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        if parts.count == 4,
           let offset = Int64(parts[1]),
           let end = Int64(parts[2]),
           let generation = Int(parts[3]) {
            return ChunkContext(
                kind: kind, offset: offset, end: end, generation: generation)
        }
        return ChunkContext(
            kind: kind, offset: partialBytes(for: kind), end: expected - 1,
            generation: currentGeneration(for: kind))
    }

    /// 解析 Content-Range: bytes <start>-<end>/<total|*>。
    private func parseContentRange(
        _ header: String?
    ) -> (start: Int64, end: Int64, total: Int64?)? {
        guard let header, header.hasPrefix("bytes ") else { return nil }
        let rangeAndTotal = header.dropFirst("bytes ".count)
            .split(separator: "/", maxSplits: 1)
        guard rangeAndTotal.count == 2 else { return nil }
        let bounds = rangeAndTotal[0].split(separator: "-", maxSplits: 1)
        guard bounds.count == 2,
              let start = Int64(bounds[0]),
              let end = Int64(bounds[1]) else { return nil }
        let total = rangeAndTotal[1] == "*" ? nil : Int64(rangeAndTotal[1])
        if rangeAndTotal[1] != "*", total == nil { return nil }
        return (start, end, total)
    }
}

// MARK: - URLSessionDownloadDelegate

extension ResourcePackManager: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let kind = kind(for: downloadTask),
              var context = activeContexts[kind]
                ?? parsedContext(for: downloadTask),
              context.generation == currentGeneration(for: kind)
        else { return }
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode

        // HTTP 错误页也会写数据：不刷进度，等完成回调统一处理/重试。
        if let status, !(200...299).contains(status) {
            if !context.loggedHTTPError {
                context.loggedHTTPError = true
                activeContexts[kind] = context
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 分段 bytes=\(context.offset)-\(context.end) "
                    + "收到 HTTP \(status)，等待完成回调处理")
            }
            return
        }

        // 服务器忽略 Range 回 200：这是一次整包下载，进度按整包算，
        // 完成时大小对上就直接用（partial 仍保留，失败可回断点）。
        let globalWritten: Int64
        if status == 200,
           !(context.offset == 0 && context.end == expected - 1) {
            if !context.isFullFileResponse {
                context.isFullFileResponse = true
                activeContexts[kind] = context
                speedSamples[kind] = nil
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 服务器忽略 Range 返回 HTTP 200 整包，"
                    + "本次按整包下载处理（本机断点仍保留）")
            }
            globalWritten = totalBytesWritten
        } else {
            globalWritten = context.offset + totalBytesWritten
        }
        let clampedWritten = min(max(globalWritten, 0), expected)

        // 节流：最多 4 次/秒刷 UI，避免主队列被进度回调塞爆闪退。
        let now = Date()
        if let last = lastProgressPublish[kind],
           now.timeIntervalSince(last) < 0.25,
           clampedWritten < expected {
            return
        }
        lastProgressPublish[kind] = now
        // 速度 EMA 平滑（采样间隔内的瞬时速度）。
        var ema = speedSamples[kind]?.ema ?? 0
        if let sample = speedSamples[kind] {
            let dt = now.timeIntervalSince(sample.time)
            if dt > 0.05, clampedWritten >= sample.bytes {
                let instant = Double(clampedWritten - sample.bytes) / dt
                ema = ema > 0 ? ema * 0.7 + instant * 0.3 : instant
            }
        }
        speedSamples[kind] = (now, clampedWritten, ema)
        let progress = expected > 0 ? Double(clampedWritten) / Double(expected) : 0
        lastFraction[kind] = progress
        let info = DownloadProgress(
            fraction: progress, bytesWritten: clampedWritten,
            totalBytes: expected, bytesPerSecond: ema)
        DispatchQueue.main.async { [weak self] in
            self?.downloadInfo[kind] = info
        }
        setState(.downloading(progress: progress), for: kind)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let kind = kind(for: downloadTask),
              let context = activeContexts[kind]
                ?? parsedContext(for: downloadTask),
              context.generation == currentGeneration(for: kind)
        else { return }
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let tempSize = Int64((try? location.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0)

        switch status {
        case 206:
            // 校验 Content-Range 与请求段一致才追加，防错位拼接。
            let header = (downloadTask.response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Range")
            guard let range = parseContentRange(header) else {
                handleDownloadFailure(
                    kind: kind,
                    reason: "服务器分段响应缺少有效的 Content-Range（HTTP 206）",
                    retryable: true)
                return
            }
            if let total = range.total, total != expected {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) Content-Range 总大小 \(total) 与预期 "
                    + "\(expected) 不符，上游文件可能已变更")
                handleDownloadFailure(
                    kind: kind,
                    reason: "资源包文件大小与预期不符（服务器 \(total) 字节，"
                        + "预期 \(expected) 字节），上游可能已更新，需更新 App",
                    retryable: false)
                return
            }
            guard range.start == context.offset,
                  range.end >= range.start,
                  range.end <= context.end,
                  tempSize == range.end - range.start + 1
            else {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 分段校验不符：请求 bytes="
                    + "\(context.offset)-\(context.end)，Content-Range "
                    + "\(header ?? "无")，实际收到 \(tempSize) 字节，丢弃本段重试")
                handleDownloadFailure(
                    kind: kind,
                    reason: "服务器返回的分段范围与请求不一致",
                    retryable: true)
                return
            }
            do {
                let newOffset = try appendSegment(
                    kind: kind, temporaryURL: location, offset: context.offset)
                activeTasks[kind] = nil
                activeContexts[kind] = nil
                consecutiveFailures[kind] = 0
                let progress = Double(newOffset) / Double(expected)
                lastFraction[kind] = progress
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 分段完成 bytes=\(range.start)-\(range.end)，"
                    + "已保留 \(newOffset)/\(expected) 字节（\(Int(progress * 100))%）")
                if newOffset == expected {
                    finalizeCompletedPartial(kind: kind, source: "下载")
                } else {
                    startNextChunk(kind)
                }
            } catch {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 追加分段到本机断点文件失败："
                    + error.localizedDescription)
                handleDownloadFailure(
                    kind: kind,
                    reason: "保存下载数据失败：\(error.localizedDescription)",
                    retryable: true)
            }

        case 200:
            // 整包响应：大小对上才用，对不上（错误页/截断）丢弃，
            // 保留 partial，换新鲜链接按断点重试。
            guard tempSize == expected else {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) HTTP 200 但收到 \(tempSize) 字节，"
                    + "与预期 \(expected) 不符，丢弃并按断点重试")
                handleDownloadFailure(
                    kind: kind,
                    reason: "服务器返回的文件不完整（\(tempSize)/\(expected) 字节）",
                    retryable: true)
                return
            }
            do {
                let fileManager = FileManager.default
                try fileManager.createDirectory(
                    at: AppPaths.resourcePacksDirectory,
                    withIntermediateDirectories: true)
                try? fileManager.removeItem(at: partialURL(for: kind))
                try fileManager.moveItem(at: location, to: partialURL(for: kind))
                activeTasks[kind] = nil
                activeContexts[kind] = nil
                consecutiveFailures[kind] = 0
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 整包下载完成 \(tempSize) 字节")
                finalizeCompletedPartial(kind: kind, source: "下载")
            } catch {
                handleDownloadFailure(
                    kind: kind,
                    reason: "保存下载文件失败：\(error.localizedDescription)",
                    retryable: true)
            }

        case 416 where partialBytes(for: kind) == expected:
            // 断点已是完整文件，服务器拒绝越界 Range 属预期，直接解压。
            activeTasks[kind] = nil
            activeContexts[kind] = nil
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) HTTP 416 且本机文件已完整，直接校验解压")
            finalizeCompletedPartial(kind: kind, source: "下载")

        default:
            // 618/403/416 等：丢弃错误页，清旧 resumeData，
            // 保留 partial，自动向原始直链换新鲜签名重试（有限次）。
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 分段 bytes=\(context.offset)-\(context.end) "
                + "下载失败：HTTP \(status)，错误页 \(tempSize) 字节已丢弃")
            handleDownloadFailure(
                kind: kind,
                reason: httpFailureReason(status: status),
                retryable: Self.retryableHTTPStatuses.contains(status),
                truncatePartialFirst: status == 416)
        }
    }

    /// 后台事件全部交付完：调用系统给的 completion handler，
    /// 否则系统会认为 App 处理超时，后续后台唤醒被降权。
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let kind = kind(for: task),
              let context = activeContexts[kind] ?? parsedContext(for: task),
              context.generation == currentGeneration(for: kind)
        else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled {
            // 暂停/取消主动取消的任务，状态已由 pause/cancel 设置。
            return
        }
        // 系统可能附带 resumeData：里面是旧签名 URL，明确丢弃不用，
        // 断点以本机 partial 文件大小为准，换新鲜链接 Range 续传。
        if nsError.userInfo[NSURLSessionDownloadTaskResumeData] != nil {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 系统附带的 resumeData 已丢弃"
                + "（含旧签名链接），改用本机断点续传")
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
        let retryable = ![
            NSURLErrorBadURL, NSURLErrorUnsupportedURL,
        ].contains(nsError.code)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 分段 bytes=\(context.offset)-\(context.end) "
            + "失败：\(reason)（code \(nsError.code)），"
            + "已保留 \(partialBytes(for: kind)) 字节")
        handleDownloadFailure(kind: kind, reason: reason, retryable: retryable)
    }
}
