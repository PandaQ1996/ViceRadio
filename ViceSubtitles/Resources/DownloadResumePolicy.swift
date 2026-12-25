import Foundation

/// 0.2.4：断点续传选档与 Content-Range 校验的纯逻辑（无网络/无 UIKit），
/// 供 BaseSubPackDownloader 与实际下载流程共用，并由单元测试覆盖。
struct DownloadResumePolicy: Equatable {
    enum Mode: Equatable {
        /// 带 Range 从本地已有字节续传（仅 GitHub 支持）。
        case range
        /// 服务器忽略 Range 恒返回 200 全量流：丢弃流开头已有字节后续写（Gitee 走此档）。
        case plainSkip
        /// 从 0 重下（兜底，保证一定能恢复）。
        case plainZero
    }

    let supportsRange: Bool

    /// 按本地已有字节给出尝试档位序列（越靠后越保守）。
    func modeSequence(existing: Int64) -> [Mode] {
        guard existing > 0 else { return [.plainZero] }
        return supportsRange ? [.range, .plainSkip, .plainZero] : [.plainSkip, .plainZero]
    }

    /// 第 stage 次失败后的档位（超过序列长度时取最后一档，绝不越界）。
    func mode(stage: Int, existing: Int64) -> Mode {
        let seq = modeSequence(existing: existing)
        let index = min(max(stage, 0), seq.count - 1)
        return seq[index]
    }

    /// 校验 206 响应的 Content-Range：起点须等于本地已下字节；给出总长时须等于预期总字节。
    static func validateContentRange(
        _ contentRange: String?, received: Int64, expectedBytes: Int64
    ) -> Bool {
        guard let contentRange else { return false }
        let parts = contentRange
            .replacingOccurrences(of: "bytes", with: "")
            .trimmingCharacters(in: .whitespaces)
            .split(separator: "/")
        guard let rangePart = parts.first,
              let startText = rangePart.split(separator: "-").first,
              let start = Int64(startText.trimmingCharacters(in: .whitespaces)) else {
            return false
        }
        if parts.count > 1 {
            let totalText = parts[1].trimmingCharacters(in: .whitespaces)
            if totalText != "*" {
                guard let total = Int64(totalText), total == expectedBytes else { return false }
            }
        }
        return start == received
    }

    /// 校验 200 响应声明的总长（-1 表示未知，放行）。
    static func validateTotalLength(_ total: Int64, expectedBytes: Int64) -> Bool {
        total <= 0 || total == expectedBytes
    }
}

/// 0.2.4：下载中断/网络错误的统一中文说明（避免界面直接露出英文系统文案）。
enum DownloadErrorText {
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else {
            return "下载失败：\(error.localizedDescription)"
        }
        switch ns.code {
        case NSURLErrorNetworkConnectionLost:
            return "网络连接中断（锁屏/切后台或网络切换导致）"
        case NSURLErrorNotConnectedToInternet:
            return "当前没有网络连接"
        case NSURLErrorTimedOut:
            return "下载超时（网络太慢或代理无响应）"
        case NSURLErrorCancelled:
            return "下载被系统中断"
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed:
            return "无法连接下载服务器（请检查网络或代理）"
        default:
            return "下载中断：\(error.localizedDescription)（代码 \(ns.code)）"
        }
    }
}
