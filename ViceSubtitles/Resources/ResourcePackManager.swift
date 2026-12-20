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
final class ResourcePackManager: NSObject, ObservableObject {
    @Published private(set) var basePackState: ResourcePackState = .notDownloaded
    @Published private(set) var policePackState: ResourcePackState = .notDownloaded

    /// 警用库可选下载开关（二期），默认关，持久化。
    @Published var policePackEnabled: Bool {
        didSet { UserDefaults.standard.set(policePackEnabled, forKey: Self.policeEnabledKey) }
    }

    private static let policeEnabledKey = "resourcePacks.policeEnabled"

    private lazy var session: URLSession = URLSession(
        configuration: .default,
        delegate: self,
        delegateQueue: nil
    )
    private var activeTasks: [ResourcePackKind: URLSessionDownloadTask] = [:]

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
            basePackState = .notDownloaded
        }
        // 警用库（二期）：定位到 police 库文件即视为就绪。
        if AppPaths.locatePacks(in: AppPaths.packDirectory(for: .police))[.police] != nil {
            policePackState = .ready
        } else if !policePackState.isBusy {
            policePackState = .notDownloaded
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
        let task = session.downloadTask(with: ResourcePackConfig.url(for: kind))
        task.taskDescription = kind.rawValue
        activeTasks[kind] = task
        setState(.downloading(progress: 0), for: kind)
        task.resume()
    }

    func cancelDownload(_ kind: ResourcePackKind) {
        activeTasks[kind]?.cancel()
        activeTasks[kind] = nil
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
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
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
        setState(.failed(message: "下载失败：\(error.localizedDescription)"), for: kind)
    }
}
