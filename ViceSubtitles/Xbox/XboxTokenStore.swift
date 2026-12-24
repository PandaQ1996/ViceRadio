import Foundation
import Security

/// 微软账号 token 的本机存储。
/// 优先系统 Keychain；TrollStore 未签名包如果 Keychain 不可用（errSecMissingEntitlement 等），
/// 自动降级为 Application Support 下带文件保护的本机文件。
/// 只存本机、退出登录即删除；token 不写入任何日志。
enum XboxTokenStore {
    private static let service = "com.pandaq.vicesubtitles.xbox"
    private static let account = "msa.userToken"
    private static let lock = NSLock()
    private static var fileFallback = false

    private static var fileURL: URL {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Xbox", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // 0.2.2（P2）：令牌目录排除出 iCloud/iTunes 备份，避免明文 token 进备份。
        try? (dir as NSURL).setResourceValue(
            true, forKey: .isExcludedFromBackupKey)
        return dir.appendingPathComponent("msa-token.json")
    }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func save(_ token: MicrosoftAuth.UserToken) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        lock.lock()
        defer { lock.unlock() }
        if !fileFallback {
            let update = SecItemUpdate(keychainQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if update == errSecSuccess { return }
            var add = keychainQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecSuccess { return }
            DiagnosticLog.shared.log("XBOX-AUTH", "Keychain 不可用（\(status)），token 改存本机受保护文件")
            fileFallback = true
        }
        do {
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            DiagnosticLog.shared.log("XBOX-AUTH", "token 落盘失败：\(error.localizedDescription)")
        }
    }

    static func load() -> MicrosoftAuth.UserToken? {
        lock.lock()
        defer { lock.unlock() }
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
           let token = try? JSONDecoder().decode(MicrosoftAuth.UserToken.self, from: data) {
            return token
        }
        if let data = try? Data(contentsOf: fileURL),
           let token = try? JSONDecoder().decode(MicrosoftAuth.UserToken.self, from: data) {
            return token
        }
        return nil
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        SecItemDelete(keychainQuery as CFDictionary)
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - 待完成的设备码登录（不含 token）

    private static var pendingLoginURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("pending-login.json")
    }

    /// 写入待完成登录（设备码 + 验证码 + 有效期起点）。仅本机、受文件保护，退出/取消/完成即删除。
    static func savePendingLogin(_ pending: MicrosoftAuth.PendingLogin) {
        guard let data = try? JSONEncoder().encode(pending) else { return }
        lock.lock()
        defer { lock.unlock() }
        do {
            try data.write(to: pendingLoginURL,
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            DiagnosticLog.shared.log("XBOX-AUTH", "待完成设备码落盘失败：\(error.localizedDescription)")
        }
    }

    static func loadPendingLogin() -> MicrosoftAuth.PendingLogin? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: pendingLoginURL),
              let pending = try? JSONDecoder().decode(MicrosoftAuth.PendingLogin.self, from: data) else {
            return nil
        }
        return pending
    }

    static func clearPendingLogin() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: pendingLoginURL)
    }
}
