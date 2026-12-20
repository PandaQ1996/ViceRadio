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

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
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

    override init() {
        policePackEnabled = UserDefaults.standard.bool(forKey: Self.policeEnabledKey)
        super.init()
        refreshStatesFromDisk()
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
        } else {
            task = session.downloadTask(with: ResourcePackConfig.url(for: kind))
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
                self.setState(.paused(progress: progress), for: kind)
            } else {
                // 服务器不支持断点时退回未下载（下次全新下载）。
                self.setState(.notDownloaded, for: kind)
            }
        })
    }

    func cancelDownload(_ kind: ResourcePackKind) {
        activeTasks[kind]?.cancel()
        activeTasks[kind] = nil
        try? FileManager.default.removeItem(at: resumeDataURL(for: kind))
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

    /// 下载完成：先把临时文件挪到稳定位置（回调返回后系统会删临时文件），
    /// 再在后台队列解压导入。
    private func importDownloadedPack(kind: ResourcePackKind, temporaryURL: URL) {
        try? FileManager.default.removeItem(at: resumeDataURL(for: kind))
        UserDefaults.standard.removeObject(forKey: resumeProgressKey(for: kind))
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
            setState(.failed(message: "保存下载文件失败：\(error.localizedDescription)"), for: kind)
            return
        }

        setState(.extracting(progress: 0), for: kind)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let destination = AppPaths.packDirectory(for: kind)
            do {
                // 先清旧目录再解压，避免新旧文件混杂。
                try? fileManager.removeItem(at: destination)
                try ZipExtractor.extract(zipAt: stagingURL, to: destination) { progress in
                    self.setState(.extracting(progress: progress), for: kind)
                }
                try? fileManager.removeItem(at: stagingURL)
                // 解压后校验：基础包须三库齐全（递归定位，层级容错），
                // 缺库明确报错而不是假装就绪（zip 层级/内容与预期不符时）。
                if kind == .police {
                    // 警用包校验：police 库定位 + DCT 模板齐全才算就绪。
                    let located = AppPaths.locatePacks(
                        in: AppPaths.packDirectory(for: .police))[.police]
                    let fm = FileManager.default
                    let hasTemplates = located.map {
                        fm.fileExists(atPath: $0.directory
                            .appendingPathComponent("dct.entries.bin").path)
                        && fm.fileExists(atPath: $0.directory
                            .appendingPathComponent("dct.packets.bin").path)
                    } ?? false
                    guard located != nil, hasTemplates else {
                        self.setState(
                            .failed(message: "警用包解压后缺失 police 库或 dct 模板文件，包内容可能与预期不符。"),
                            for: kind
                        )
                        return
                    }
                }
                if kind == .base {
                    let missing = AppPaths.missingBaseLibraries
                    guard missing.isEmpty else {
                        let names = missing.map(\.rawValue).joined(separator: "、")
                        self.setState(
                            .failed(message: "资源包解压后缺失 \(names) 库文件（fp_index.bin/subtitles.sqlite），包内容可能与预期不符。"),
                            for: kind
                        )
                        return
                    }
                }
                self.setState(.ready, for: kind)
            } catch {
                self.setState(.failed(message: error.localizedDescription), for: kind)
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
        importDownloadedPack(kind: kind, temporaryURL: location)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let kind = kind(for: task) else { return }
        activeTasks[kind] = nil
        if (error as NSError).code == NSURLErrorCancelled {
            return
        }
        // 网络中断等失败：保存系统给的 resumeData，可断点续传不重下。
        let nsError = error as NSError
        if let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
           !resumeData.isEmpty {
            try? FileManager.default.createDirectory(
                at: AppPaths.resourcePacksDirectory,
                withIntermediateDirectories: true)
            try? resumeData.write(to: resumeDataURL(for: kind), options: .atomic)
            let progress = lastFraction[kind] ?? savedResumeProgress(for: kind)
            UserDefaults.standard.set(
                progress, forKey: resumeProgressKey(for: kind))
            setState(.paused(progress: progress), for: kind)
            return
        }
        setState(.failed(message: "下载失败：\(error.localizedDescription)"), for: kind)
    }
}
