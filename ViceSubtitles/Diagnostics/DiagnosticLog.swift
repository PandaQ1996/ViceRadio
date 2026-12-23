import Foundation
import SwiftUI
import UIKit

/// 一次引擎 step 的诊断快照（真引擎每 420ms 一次，Mock 每 2s 一次）。
/// 供诊断页实时展示 + 写入诊断日志做真机调参依据。
struct RecognitionDiagnostic: Equatable {
    /// 引擎状态文案：SEARCHING / SWITCHING / LOCKED / LOST / MOCK。
    let stateText: String
    let isLocked: Bool
    let library: LibraryKind?
    let trackN: Int?
    let positionSeconds: Double
    /// 引擎 confidence 原值（不保证归一化）。
    let confidence: Double
    let votes: Int?
    /// 引擎侧输入电平 dB（真引擎 out[5]；Mock 为 nil）。
    let levelDb: Double?
    /// 本步匹配耗时 ms（真引擎 out[6]；Mock 为 nil）。
    let matchMs: Double?
    /// 匹配级联阶段（真引擎 out[10]；Mock 为 nil）。
    let matchStage: Int?
    let timestamp: Date

    // 0.1.25 候选投票诊断：引擎每步提名票数前二（警用对讲最需要看候选差）。
    /// 本轮候选数；0 表示无候选信息。
    var candidateCount: Int = 0
    var candidateTopTrackN: Int? = nil
    var candidateTopVotes: Int = 0
    var candidateRunnerTrackN: Int? = nil
    var candidateRunnerVotes: Int = 0
    /// 候选名（SubtitleViewModel 按轨号查警用库后填充；日志/诊断页展示）。
    var candidateTopName: String? = nil
    var candidateRunnerName: String? = nil

    /// 领先幅度 = 首选票数 / 次选票数（无次选时按 1 票兜底）。
    var candidateLeadRatio: Double? {
        guard candidateCount > 0, candidateTopVotes > 0 else { return nil }
        return Double(candidateTopVotes) / Double(max(1, candidateRunnerVotes))
    }

    /// 展示用归一化分数 0...1（confidence 钳制；仅供电平条）。
    var normalizedScore: Double { min(max(confidence, 0), 1) }
}

/// 诊断日志：内存环形缓冲 + 落盘到 Documents/Diagnostics/，
/// 用户在诊断页点「导出诊断日志」经系统分享发给开发者调参。
///
/// 记录内容：
/// - 会话启停、引擎种类、资源包就绪情况、错误；
/// - 每秒一条麦克风电平（UI 电平 0...1 + 引擎 dB）；
/// - 每次引擎 step 的状态/票数/置信度/位置/耗时/阶段；
/// - 认出的电台/库/轨号变化与时间点。
/// 不记录音频本身，不上传任何数据；导出完全由用户手动分享。
final class DiagnosticLog: ObservableObject {
    /// 全局共享实例：识别（SubtitleViewModel）与资源包下载/导入
    /// （ResourcePackManager）写同一份日志，导出/反馈时一并带上。
    static let shared = DiagnosticLog()

    /// 设备型号标识（如 iPad14,1）+ 系统 + App 版本，反馈邮件附带。
    static var deviceDescription: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafeBytes(of: &systemInfo.machine) { buffer in
            String(cString: buffer.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "设备=\(UIDevice.current.model) (\(machine)) "
            + "系统=\(UIDevice.current.systemName) \(UIDevice.current.systemVersion) "
            + "Vice Video \(version) (\(build))"
    }
    /// 最近日志行（诊断页预览，最新在最后）。
    @Published private(set) var recentLines: [String] = []
    /// 本次会话日志文件（导出用；首次记录时创建）。
    @Published private(set) var currentFileURL: URL?

    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var lineCount = 0
    private let maxRecentLines = 300
    private let sessionStart = Date()

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static let fileNameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    init() {
        log("SESSION", "诊断日志开始 \(Self.deviceDescription)")
    }

    /// 资源包下载/导入/解压事件（V5：此前下载失败日志里什么都没有）。
    func logPack(_ message: String) {
        log("PACK", message)
    }

    /// 「发送给Rio」反馈邮件正文：设备/系统/版本 + 用户填写的症状。
    func feedbackMailBody(symptom: String) -> String {
        """
        Rio 你好，我在使用 Vice Video 时遇到了问题。

        【问题症状】
        \(symptom.isEmpty ? "（未填写）" : symptom)

        【设备信息】
        \(Self.deviceDescription)

        诊断日志见附件。
        """
    }

    deinit {
        lock.lock()
        try? fileHandle?.close()
        lock.unlock()
    }

    // MARK: - 记录

    /// 通用事件行：[时间 +已运行秒数] [类别] 内容
    func log(_ category: String, _ message: String) {
        let now = Date()
        let elapsed = now.timeIntervalSince(sessionStart)
        let line = "[\(Self.timestampFormatter.string(from: now)) +\(String(format: "%.1f", elapsed))s] [\(category)] \(message)"
        append(line)
    }

    func logInputLevel(uiLevel: Float, engineLevelDb: Double?) {
        let dbText = engineLevelDb.map { String(format: "%.1f dB", $0) } ?? "n/a"
        log("LEVEL", "麦克风电平 UI=\(String(format: "%.3f", uiLevel)) 引擎=\(dbText)")
    }

    func logDiagnostic(_ diagnostic: RecognitionDiagnostic) {
        let library = diagnostic.library?.rawValue ?? "-"
        let track = diagnostic.trackN.map(String.init) ?? "-"
        let votes = diagnostic.votes.map(String.init) ?? "-"
        let level = diagnostic.levelDb.map { String(format: "%.1f", $0) } ?? "-"
        let matchMs = diagnostic.matchMs.map { String(format: "%.1f", $0) } ?? "-"
        let stage = diagnostic.matchStage.map(String.init) ?? "-"
        // 0.1.25 候选投票：候选名[票数] + 次选 + 领先幅度，日志与诊断页共用同一份快照。
        var candidateText = ""
        if diagnostic.candidateCount > 0 {
            let topName = diagnostic.candidateTopName
                ?? diagnostic.candidateTopTrackN.map { "轨\($0)" } ?? "-"
            let runnerName = diagnostic.candidateRunnerName
                ?? diagnostic.candidateRunnerTrackN.map { "轨\($0)" } ?? "-"
            let lead: String
            if diagnostic.candidateRunnerVotes > 0 {
                lead = String(format: "%.2fx",
                              Double(diagnostic.candidateTopVotes)
                                  / Double(diagnostic.candidateRunnerVotes))
            } else {
                lead = "无次候选"
            }
            candidateText = " 候选=\(topName)[\(diagnostic.candidateTopVotes)票]"
                + " 次=\(runnerName)[\(diagnostic.candidateRunnerVotes)票]"
                + " 领先=\(lead) 候选数=\(diagnostic.candidateCount)"
        }
        log(
            "STEP",
            "状态=\(diagnostic.stateText) 库=\(library) 轨=\(track) "
                + "位置=\(String(format: "%.2f", diagnostic.positionSeconds))s "
                + "票数=\(votes) 置信度=\(String(format: "%.4f", diagnostic.confidence)) "
                + "电平dB=\(level) 匹配ms=\(matchMs) 阶段=\(stage)"
                + candidateText
        )
    }

    func logStationChange(stationName: String?, library: LibraryKind?, trackN: Int?, title: String?) {
        log(
            "MATCH",
            "认出 电台=\(stationName ?? "未知") 库=\(library?.displayName ?? "-") "
                + "轨=\(trackN.map(String.init) ?? "-") 内容=\(title ?? "-")"
        )
    }

    // MARK: - 导出 / 清空

    /// 生成可分享的日志文件快照（复制当前文件，避免分享时仍在写入）。
    /// 无日志文件时返回 nil。
    func exportFileURL() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard let currentFileURL else { return nil }
        try? fileHandle?.synchronize()
        let exportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ViceVideo-诊断日志-\(Self.fileNameFormatter.string(from: Date())).log")
        try? FileManager.default.removeItem(at: exportURL)
        do {
            try FileManager.default.copyItem(at: currentFileURL, to: exportURL)
            return exportURL
        } catch {
            return currentFileURL
        }
    }

    /// 清空内存预览并开始新会话文件（旧文件保留在 Documents/Diagnostics）。
    func clear() {
        lock.lock()
        try? fileHandle?.close()
        fileHandle = nil
        lineCount = 0
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.recentLines = []
            self?.currentFileURL = nil
        }
        log("SESSION", "日志已清空，开始新会话")
    }

    var totalLineCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return lineCount
    }

    // MARK: - 内部

    private func append(_ line: String) {
        lock.lock()
        ensureFileLocked()
        if let data = (line + "\n").data(using: .utf8) {
            try? fileHandle?.write(contentsOf: data)
        }
        lineCount += 1
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.recentLines.append(line)
            if self.recentLines.count > self.maxRecentLines {
                self.recentLines.removeFirst(self.recentLines.count - self.maxRecentLines)
            }
        }
    }

    /// 懒创建会话日志文件：Documents/Diagnostics/session-<时间>.log
    private func ensureFileLocked() {
        guard fileHandle == nil else { return }
        let directory = AppPaths.documentsDirectory
            .appendingPathComponent("Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(
            "session-\(Self.fileNameFormatter.string(from: sessionStart)).log"
        )
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        fileHandle = try? FileHandle(forWritingTo: url)
        _ = try? fileHandle?.seekToEnd()
        DispatchQueue.main.async { [weak self] in
            self?.currentFileURL = url
        }
    }
}

/// 系统分享面板（iPadOS 16.6 可用；ShareLink 分享文件亦可，
/// 这里用 UIActivityViewController 以便导出前生成快照文件）。
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
