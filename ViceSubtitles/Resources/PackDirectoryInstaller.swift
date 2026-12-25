import Foundation

/// 0.2.4：资源包目录替换 / 回滚 / 启动恢复的纯文件事务（Foundation-only）。
///
/// 规则（警用包导入、基础包分片合并共用）：
/// 1. 旧包先改名为 `.bak`，不先删除；
/// 2. 新目录移入正式位置；移入失败立即把 `.bak` 移回原位并抛出错误；
/// 3. 新目录就位后才删除 `.bak`；
/// 4. 启动时若正式目录缺失而 `.bak` 仍在，自动从 `.bak` 恢复。
/// 任一步骤失败都不会出现「正式目录不存在且无备份」的丢包状态。
enum PackDirectoryInstaller {

    enum InstallError: LocalizedError, Equatable {
        case stagedMissing

        var errorDescription: String? {
            switch self {
            case .stagedMissing:
                return "待安装的解压目录不存在，已保留旧包"
            }
        }
    }

    /// 把 `staged` 安装到 `destination`；`destination` 已存在时先备份到 `backup`。
    /// 失败时抛出错误，并保证旧目录（若原本存在）仍在 `destination`。
    static func install(staged: URL, to destination: URL, backup: URL,
                        fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: staged.path) else {
            throw InstallError.stagedMissing
        }
        let hadOld = fileManager.fileExists(atPath: destination.path)
        // 上一次残留备份先清掉（正式目录此时仍完整，清备份不丢数据）。
        try? fileManager.removeItem(at: backup)
        if hadOld {
            // 移旧包失败时直接抛出：正式目录与 staged 都原样保留。
            try fileManager.moveItem(at: destination, to: backup)
        }
        do {
            try fileManager.moveItem(at: staged, to: destination)
        } catch {
            // 新包移入失败：立即回滚旧包，绝不留下空目录。
            if hadOld, fileManager.fileExists(atPath: backup.path) {
                try? fileManager.moveItem(at: backup, to: destination)
            }
            throw error
        }
        // 新包已就位，旧备份可删。
        try? fileManager.removeItem(at: backup)
    }

    /// 启动恢复：正式目录缺失且 `.bak` 存在时移回；正式目录已存在则清理残留 `.bak`。
    /// - Returns: 是否发生了「从备份恢复」（供调用方写诊断日志）。
    @discardableResult
    static func recoverIfNeeded(destination: URL, backup: URL,
                                fileManager: FileManager = .default) -> Bool {
        guard fileManager.fileExists(atPath: backup.path) else { return false }
        if fileManager.fileExists(atPath: destination.path) {
            try? fileManager.removeItem(at: backup)
            return false
        }
        do {
            try fileManager.moveItem(at: backup, to: destination)
            return true
        } catch {
            return false
        }
    }
}
