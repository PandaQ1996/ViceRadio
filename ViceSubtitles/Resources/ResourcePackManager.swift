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
    /// 已暂停，可断点续传（resumeData 已持久化，杀进程不丢）。
    case paused(progress: Double)
    case extracting(progress: Double)
    /// 外部导入复制中（大文件分块复制带进度，避免选完文件界面无反应）。
    case importing(progress: Double)
    case ready
    case failed(message: String)

    var isBusy: Bool {
        switch self {
        case .downloading, .extracting, .importing: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .notDownloaded: return "未下载"
        case .downloading(let progress): return "下载中 \(Int(progress * 100))%"
        case .paused(let progress): return "已暂停 \(Int(progress * 100))%，可继续下载"
        case .extracting(let progress): return "解压中 \(Int(progress * 100))%"
        case .importing(let progress): return "导入中 \(Int(progress * 100))%，请勿关闭 App"
        case .ready: return "已就绪"
        case .failed(let message): return "失败：\(message)"
        }
    }
}

/// 资源包管理：首次启动下载 base_packs.zip -> 解压 -> 导入完成；
/// 警用库为可选开关（二期，默认关），开启后才允许下载。
///
/// 下载用 URLSessionDownloadTask 带进度回调；解压用 ZipExtractor
/// （系统 Compression 框架，零第三方依赖）。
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

    /// 后台 URLSession：锁屏/切后台/被系统杀进程后下载由系统接管继续，
    /// 完成时唤醒 App 走解压流程（此前 .default 配置一锁屏就暂停）。
    /// identifier 全 App 唯一，重启后用同一 identifier 重连未完成任务。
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
    private var activeTasks: [ResourcePackKind: URLSessionDownloadTask] = [:]
    /// 速度采样（EMA 平滑）+ 进度节流：didWriteData 回调极频繁，
    /// 每次都刷 @Published 会把主队列塞爆（V3 大文件下载闪退主因）。
    private var speedSamples: [ResourcePackKind: (time: Date, bytes: Int64, ema: Double)] = [:]
    private var lastProgressPublish: [ResourcePackKind: Date] = [:]
    /// delegate 队列上的最近进度（失败保存断点时读，避免跨线程读 @Published）。
    private var lastFraction: [ResourcePackKind: Double] = [:]

    /// resumeData 持久化位置（暂停/失败/杀进程后继续下载）。
    private func resumeDataURL(for kind: ResourcePackKind) -> URL {
        AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).resume")
    }
    private func resumeProgressKey(for kind: ResourcePackKind) -> String {
        "resourcePacks.resumeProgress.\(kind.rawValue)"
    }
    private func savedResumeProgress(for kind: ResourcePackKind) -> Double {
        UserDefaults.standard.double(forKey: resumeProgressKey(for: kind))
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
        // 上次下载/导入已完成但解压中途被杀：暂存 zip 完整则续解压。
        resumePendingExtraction()
    }

    private func reconnectBackgroundTasks() {
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            for case let task as URLSessionDownloadTask in tasks
            where task.state == .running || task.state == .suspended {
                guard let kind = self.kind(for: task) else { continue }
                self.activeTasks[kind] = task
                let progress = self.savedResumeProgress(for: kind)
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 重连后台下载任务（约 \(Int(progress * 100))%）")
                self.setState(.downloading(progress: progress), for: kind)
                if task.state == .suspended { task.resume() }
            }
        }
    }

    private func resumePendingExtraction() {
        for kind in ResourcePackKind.allCases where state(for: kind) != .ready {
            let stagingURL = AppPaths.resourcePacksDirectory
                .appendingPathComponent("\(kind.directoryName).zip")
            let size = (try? stagingURL.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard Int64(size) == ResourcePackConfig.expectedBytes(for: kind)
            else { continue }
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 发现完整暂存包，续上次未完成的解压")
            setState(.extracting(progress: 0), for: kind)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.extractAndVerify(kind: kind, stagingURL: stagingURL, source: "续解压")
            }
        }
    }

    func state(for kind: ResourcePackKind) -> ResourcePackState {
        switch kind {
        case .base: return basePackState
        case .police: return policePackState
        }
    }

    /// 基础包是否已导入（字幕库文件存在即视为就绪）。
    var isBasePackReady: Bool {
        basePackState == .ready
    }

    func refreshStatesFromDisk() {
        // 基础包就绪 = radio/music/npc 三库文件齐全（递归定位，层级容错）。
        if AppPaths.missingBaseLibraries.isEmpty {
            basePackState = .ready
        } else if !basePackState.isBusy {
            basePackState = FileManager.default.fileExists(
                atPath: resumeDataURL(for: .base).path)
                ? .paused(progress: savedResumeProgress(for: .base))
                : .notDownloaded
        }
        // 警用库（二期）：定位到 police 库文件即视为就绪。
        if AppPaths.locatePacks(in: AppPaths.packDirectory(for: .police))[.police] != nil {
            policePackState = .ready
        } else if !policePackState.isBusy {
            policePackState = FileManager.default.fileExists(
                atPath: resumeDataURL(for: .police).path)
                ? .paused(progress: savedResumeProgress(for: .police))
                : .notDownloaded
        }
    }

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
        // 空间预检：下载 zip + 解压后文件同时在盘，警用包需约 4.5 GB。
        let requiredBytes: Int64 = kind == .police ? 4_500_000_000 : 500_000_000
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
        // 有断点数据则续传（暂停/失败/杀进程后），否则全新下载。
        let task: URLSessionDownloadTask
        if let resumeData = try? Data(contentsOf: resumeDataURL(for: kind)),
           !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 续传下载 已完成约 \(Int(savedResumeProgress(for: kind) * 100))%")
        } else {
            task = session.downloadTask(with: ResourcePackConfig.url(for: kind))
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 开始下载 \(ResourcePackConfig.url(for: kind).absoluteString)")
        }
        task.taskDescription = kind.rawValue
        activeTasks[kind] = task
        speedSamples[kind] = nil
        setState(.downloading(progress: savedResumeProgress(for: kind)), for: kind)
        task.resume()
    }

    /// 暂停下载：生成 resumeData 并持久化，之后可断点续传。
    func pauseDownload(_ kind: ResourcePackKind) {
        guard let task = activeTasks[kind] else { return }
        activeTasks[kind] = nil
        let progress: Double
        if case .downloading(let value) = state(for: kind) {
            progress = value
        } else {
            progress = savedResumeProgress(for: kind)
        }
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self else { return }
            if let data, !data.isEmpty {
                try? FileManager.default.createDirectory(
                    at: AppPaths.resourcePacksDirectory,
                    withIntermediateDirectories: true)
                try? data.write(to: self.resumeDataURL(for: kind), options: .atomic)
                UserDefaults.standard.set(
                    progress, forKey: self.resumeProgressKey(for: kind))
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 已暂停 \(Int(progress * 100))%，断点已保存")
                self.setState(.paused(progress: progress), for: kind)
            } else {
                // 服务器不支持断点时退回未下载（下次全新下载）。
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 暂停但服务器未给断点数据，下次将重新下载")
                self.setState(.notDownloaded, for: kind)
            }
        })
    }

    func cancelDownload(_ kind: ResourcePackKind) {
        DiagnosticLog.shared.logPack("\(kind.displayName) 取消下载/导入，断点已清除")
        activeTasks[kind]?.cancel()
        activeTasks[kind] = nil
        try? FileManager.default.removeItem(at: resumeDataURL(for: kind))
        // 暂存 zip 一并删，避免下次启动被误判为待续解压。
        try? FileManager.default.removeItem(at: AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).zip"))
        UserDefaults.standard.removeObject(forKey: resumeProgressKey(for: kind))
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
        task.taskDescription.flatMap { ResourcePackKind(rawValue: $0) }
    }

    /// 外部导入（V5）：用户在文件选择器选已下载好的 zip，
    /// 复制到暂存位置后走与下载相同的校验+解压流程。
    /// 适合大包用电脑/浏览器/代理工具先下好再导入，避免 App 内下载中断。
    func importPack(_ kind: ResourcePackKind, from sourceURL: URL) {
        // 入口先记日志：任何 guard 拦截都不能静默（选文件无反应排查靠它）。
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 导入入口 文件=\(sourceURL.lastPathComponent) 当前状态=\(state(for: kind).statusText)")
        switch state(for: kind) {
        case .importing, .extracting:
            DiagnosticLog.shared.logPack("\(kind.displayName) 已在导入/解压，忽略本次选择")
            return
        case .downloading, .paused:
            // 后台下载重连可能在选文件期间把状态改成下载中：
            // 导入优先，取消下载再导入，不能静默吞掉用户选择。
            DiagnosticLog.shared.logPack("\(kind.displayName) 导入优先，取消进行中的下载")
            cancelDownload(kind)
        default:
            break
        }
        if kind == .police, !policePackEnabled {
            DiagnosticLog.shared.logPack("\(kind.displayName) 导入被拦截：警用库开关未开")
            setState(.failed(message: "请先开启警用库开关。"), for: kind)
            return
        }
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 开始外部导入 文件=\(sourceURL.lastPathComponent)")
        // 立即显示导入中（文件名可带空格/数字如 police_pack 2.zip，不做名称限制）。
        setState(.importing(progress: 0), for: kind)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let fileManager = FileManager.default
            // 文件选择器给的是安全作用域 URL，访问期间须 start/stop。
            let scoped = sourceURL.startAccessingSecurityScopedResource()
            defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
            let stagingURL = AppPaths.resourcePacksDirectory
                .appendingPathComponent("\(kind.directoryName).zip")
            do {
                guard sourceURL.pathExtension.lowercased() == "zip" else {
                    throw NSError(domain: "ViceRadio.Import", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "所选文件不是 zip 压缩包"])
                }
                try fileManager.createDirectory(
                    at: AppPaths.resourcePacksDirectory,
                    withIntermediateDirectories: true)
                try? fileManager.removeItem(at: stagingURL)
                // 分块复制（8MB/块）带进度：copyItem 复制 2GB 全程无反馈，
                // 界面看起来像没反应；分块写盘不占内存、不卡主线程。
                let total = Int64((try? sourceURL.resourceValues(
                    forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                guard total > 0 else {
                    throw NSError(domain: "ViceRadio.Import", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "所选文件为空或无法读取大小"])
                }
                fileManager.createFile(atPath: stagingURL.path, contents: nil)
                let reader = try FileHandle(forReadingFrom: sourceURL)
                let writer = try FileHandle(forWritingTo: stagingURL)
                var copied: Int64 = 0
                var lastPublish = Date.distantPast
                while true {
                    let chunk = try autoreleasepool { try reader.read(upToCount: 8 << 20) }
                    guard let chunk, !chunk.isEmpty else { break }
                    try writer.write(contentsOf: chunk)
                    copied += Int64(chunk.count)
                    if Date().timeIntervalSince(lastPublish) > 0.25 {
                        lastPublish = Date()
                        self.setState(.importing(
                            progress: min(1, Double(copied) / Double(total))), for: kind)
                    }
                }
                try writer.synchronize()
                try writer.close()
                try reader.close()
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 导入复制完成 \(copied) 字节，开始校验")
            } catch {
                DiagnosticLog.shared.logPack(
                    "\(kind.displayName) 导入复制失败：\(error.localizedDescription)")
                self.setState(
                    .failed(message: "导入失败，无法读取所选文件：\(error.localizedDescription)"),
                    for: kind)
                return
            }
            self.extractAndVerify(kind: kind, stagingURL: stagingURL, source: "外部导入")
        }
    }

    /// 下载完成：先把临时文件挪到稳定位置（回调返回后系统会删临时文件），
    /// 再在后台队列校验+解压导入。
    private func importDownloadedPack(kind: ResourcePackKind, temporaryURL: URL) {
        let fileManager = FileManager.default
        let stagingURL = AppPaths.resourcePacksDirectory
            .appendingPathComponent("\(kind.directoryName).zip")
        do {
            try fileManager.createDirectory(
                at: AppPaths.resourcePacksDirectory,
                withIntermediateDirectories: true
            )
            try? fileManager.removeItem(at: stagingURL)
            try fileManager.moveItem(at: temporaryURL, to: stagingURL)
        } catch {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 保存下载文件失败：\(error.localizedDescription)")
            setState(.failed(message: "保存下载文件失败：\(error.localizedDescription)"), for: kind)
            return
        }
        // 完整性：字节数与上游公布值不符 = 下载不完整/被代理截断，
        // 明确提示重下或外部导入，不进解压（此前只报 zip 损坏看不懂）。
        let size = (try? stagingURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let expected = ResourcePackConfig.expectedBytes(for: kind)
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 下载完成 \(size) 字节（预期 \(expected)）")
        guard Int64(size) == expected else {
            try? fileManager.removeItem(at: stagingURL)
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 下载不完整：\(size)/\(expected) 字节，已丢弃")
            setState(.failed(message:
                "下载不完整（\(size)/\(expected) 字节），文件已损坏。请重新下载，或在电脑上下载后用「导入」。"),
                for: kind)
            return
        }
        try? fileManager.removeItem(at: resumeDataURL(for: kind))
        UserDefaults.standard.removeObject(forKey: resumeProgressKey(for: kind))
        setState(.extracting(progress: 0), for: kind)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.extractAndVerify(kind: kind, stagingURL: stagingURL, source: "下载")
        }
    }

    /// 校验 zip 完整性 -> 解压到临时目录 -> 内容校验 -> 替换正式目录。
    /// 任一步失败都保留旧包（此前先清旧目录，损坏包会毁掉可用旧包），
    /// 损坏时给明确提示：可重新下载或外部导入。
    private func extractAndVerify(kind: ResourcePackKind, stagingURL: URL, source: String) {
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
                self.setState(.extracting(progress: progress), for: kind)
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
            // 校验全过：替换正式目录，删暂存 zip 与断点。
            try? fileManager.removeItem(at: destination)
            try fileManager.moveItem(at: tempDestination, to: destination)
            try? fileManager.removeItem(at: stagingURL)
            try? fileManager.removeItem(at: resumeDataURL(for: kind))
            UserDefaults.standard.removeObject(forKey: resumeProgressKey(for: kind))
            DiagnosticLog.shared.logPack("\(kind.displayName) 解压校验完成，已就绪（\(source)）")
            setState(.ready, for: kind)
        } catch {
            try? fileManager.removeItem(at: tempDestination)
            let detail = error.localizedDescription
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 校验/解压失败（\(source)）：\(detail)")
            if let zipError = error as? ZipExtractorError,
               case .corruptedArchive = zipError {
                // 损坏包留着没用，删暂存 zip；提示重下或外部导入。
                try? fileManager.removeItem(at: stagingURL)
                setState(.failed(message:
                    "\(detail)。文件已损坏，请重新下载，或在电脑上下载后用「导入」。"),
                    for: kind)
            } else {
                setState(.failed(message: detail), for: kind)
            }
        }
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
        guard let kind = kind(for: downloadTask), totalBytesExpectedToWrite > 0 else { return }
        // 节流：最多 4 次/秒刷 UI，避免主队列被进度回调塞爆闪退。
        let now = Date()
        if let last = lastProgressPublish[kind],
           now.timeIntervalSince(last) < 0.25,
           totalBytesWritten < totalBytesExpectedToWrite {
            return
        }
        lastProgressPublish[kind] = now
        // 速度 EMA 平滑（采样间隔内的瞬时速度）。
        var ema = speedSamples[kind]?.ema ?? 0
        if let sample = speedSamples[kind] {
            let dt = now.timeIntervalSince(sample.time)
            if dt > 0.05 {
                let instant = Double(totalBytesWritten - sample.bytes) / dt
                ema = ema > 0 ? ema * 0.7 + instant * 0.3 : instant
            }
        }
        speedSamples[kind] = (now, totalBytesWritten, ema)
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        lastFraction[kind] = progress
        let info = DownloadProgress(
            fraction: progress, bytesWritten: totalBytesWritten,
            totalBytes: totalBytesExpectedToWrite, bytesPerSecond: ema)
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
        guard let kind = kind(for: downloadTask) else { return }
        activeTasks[kind] = nil
        // HTTP 错误页也会"下载完成"，先查状态码，别把错误页当 zip 解压。
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 下载失败：HTTP \(http.statusCode)")
            setState(.failed(message:
                "下载失败（HTTP \(http.statusCode)），请重试或用「导入」。"), for: kind)
            return
        }
        importDownloadedPack(kind: kind, temporaryURL: location)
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
        guard let error, let kind = kind(for: task) else { return }
        activeTasks[kind] = nil
        if (error as NSError).code == NSURLErrorCancelled {
            return
        }
        // 网络中断等失败：保存系统给的 resumeData，可断点续传不重下（V5）。
        let nsError = error as NSError
        let progress = lastFraction[kind] ?? savedResumeProgress(for: kind)
        if let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
           !resumeData.isEmpty {
            try? FileManager.default.createDirectory(
                at: AppPaths.resourcePacksDirectory,
                withIntermediateDirectories: true)
            try? resumeData.write(to: resumeDataURL(for: kind), options: .atomic)
            UserDefaults.standard.set(
                progress, forKey: resumeProgressKey(for: kind))
            DiagnosticLog.shared.logPack(
                "\(kind.displayName) 下载中断 \(Int(progress * 100))%："
                + "\(error.localizedDescription)（code \(nsError.code)），断点已保存可续传")
            setState(.paused(progress: progress), for: kind)
            return
        }
        DiagnosticLog.shared.logPack(
            "\(kind.displayName) 下载失败 \(Int(progress * 100))%："
            + "\(error.localizedDescription)（code \(nsError.code)），无断点数据")
        setState(.failed(message:
            "下载失败：\(error.localizedDescription)。可重试，或在电脑上下载后用「导入」。"),
            for: kind)
    }
}
