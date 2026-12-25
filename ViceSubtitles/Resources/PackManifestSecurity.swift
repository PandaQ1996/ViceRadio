import Foundation
import CryptoKit

/// 0.2.4：资源包组件 manifest 的安全判定纯逻辑（Foundation + CryptoKit）。
/// 线上 PackComponentUpdater 与关键路径自动化测试共用同一份实现：
/// - Ed25519 验签（签 manifest.json 原始字节，十六进制签名文件）
/// - 语义版本比较
/// - 防降级：组件版本低于已装最高版本（versionFloor）视为降级重放，拒绝
/// - min_app_version：组件要求的 App 最低版本高于当前版本则跳过
enum PackManifestSecurity {

    /// Ed25519 manifest 验签公钥（raw 32 字节，base64）。
    /// 公钥指纹（SHA-256(raw public key)）= 2ede506d41a49af47e6238b8bbc1af378fe67e752532c4c655dcdaf1554f9390
    static let manifestPublicKeyBase64 = "2BglUtgYk6tMJQ58lFpNylNFIpkNbfNZ1T76olThBPw="

    /// 十六进制字符串转 Data（允许大小写；奇数长度/非法字符返回 nil）。
    static func hexDecoded(_ string: String) -> Data? {
        let chars = Array(string)
        guard chars.count % 2 == 0, !chars.isEmpty else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let hi = hexValue(chars[index]),
                  let lo = hexValue(chars[index + 1]) else { return nil }
            bytes.append((hi << 4) | lo)
            index += 2
        }
        return Data(bytes)
    }

    private static func hexValue(_ c: Character) -> UInt8? {
        guard let scalar = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return nil }
        switch scalar {
        case "0"..."9": return UInt8(scalar.value - 48)
        case "a"..."f": return UInt8(scalar.value - 87)
        case "A"..."F": return UInt8(scalar.value - 55)
        default: return nil
        }
    }

    /// Ed25519 验签：签 manifest.json 原始字节；签名文件内容为十六进制（允许首尾空白/换行）。
    /// 错误码与文案沿用 0.2.0(6) 约定（9 格式无效 / 10 公钥无效 / 11 验签失败）。
    static func verifySignature(manifestData: Data, signatureData: Data,
                                publicKeyBase64: String = manifestPublicKeyBase64) throws {
        let text = (String(data: signatureData, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = hexDecoded(text), signature.count == 64 else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "manifest 签名格式无效，已拒绝更新"])
        }
        guard let rawKey = Data(base64Encoded: publicKeyBase64),
              rawKey.count == 32,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "内置验签公钥无效"])
        }
        guard publicKey.isValidSignature(signature, for: manifestData) else {
            throw NSError(domain: "ViceRadio.PackManifest", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "manifest 验签失败，已拒绝更新"])
        }
    }

    /// 简易语义版本比较（主.次.修订，仅数字；缺失段按 0）。
    static func compareVersion(_ a: String, _ b: String) -> Int {
        let lhs = a.split(separator: ".").map { Int($0) ?? 0 }
        let rhs = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(lhs.count, rhs.count) {
            let x = i < lhs.count ? lhs[i] : 0
            let y = i < rhs.count ? rhs[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// 防降级：候选组件版本低于已装最高版本（floor）则拒绝。
    /// floor 为空/缺失时不构成降级。
    static func isDowngrade(candidate: String, floor: String?) -> Bool {
        guard let floor, !floor.isEmpty else { return false }
        return compareVersion(candidate, floor) < 0
    }

    /// 组件要求的 App 最低版本是否满足；未声明 min_app_version 视为不限制。
    static func meetsMinimumAppVersion(appVersion: String, minAppVersion: String?) -> Bool {
        guard let minAppVersion, !minAppVersion.isEmpty else { return true }
        return compareVersion(appVersion, minAppVersion) >= 0
    }
}
