import Foundation

/// Teredo 解码与 ICE 候选格式转换（移植自 iGreenLight（MIT）Sources/Streaming/ICE.swift）。
enum XboxICE {
    /// Teredo 地址 2001:0:SSSS:SSSS:FLAG:PORT:CLIENT:CLIENT → 解混淆后的客户端 IPv4 + 端口。
    static func teredo(_ address: String) -> (ip: String, port: Int)? {
        let parts = expandIPv6(address)
        guard parts.count == 8, parts[0] == "2001", Int(parts[1], radix: 16) == 0 else { return nil }
        guard let p = UInt16(parts[5], radix: 16),
              let hi = UInt16(parts[6], radix: 16),
              let lo = UInt16(parts[7], radix: 16) else { return nil }
        let ip = [~UInt8(hi >> 8), ~UInt8(hi & 0xff), ~UInt8(lo >> 8), ~UInt8(lo & 0xff)]
            .map(String.init).joined(separator: ".")
        return (ip, Int(~p))
    }

    static func expandIPv6(_ s: String) -> [String] {
        let halves = s.components(separatedBy: "::")
        let head = halves[0].isEmpty ? [] : halves[0].split(separator: ":").map(String.init)
        let tail = halves.count > 1 && !halves[1].isEmpty ? halves[1].split(separator: ":").map(String.init) : []
        let fill = halves.count > 1 ? Array(repeating: "0", count: max(0, 8 - head.count - tail.count)) : []
        return (head + fill + tail).map { $0.lowercased() }
    }

    static func hostCandidate(foundation: Int, ip: String, port: Int) -> String {
        "candidate:\(foundation) 1 UDP 1 \(ip) \(port) typ host "
    }

    /// gssv 服务返回的候选带 "a=" 前缀，libwebrtc 要 "candidate:..."。
    static func stripPrefix(_ c: String) -> String { c.hasPrefix("a=") ? String(c.dropFirst(2)) : c }

    /// gssv `/ice` 应答里的一条候选；end-of-candidates 与格式不完整返回 nil。
    static func remoteCandidate(_ c: [String: Any]) -> (sdp: String, mid: String, index: Int32)? {
        guard let raw = c["candidate"] as? String, !raw.contains("end-of-candidates") else { return nil }
        let mid = (c["sdpMid"] as? String) ?? (c["sdpMid"] as? Int).map(String.init) ?? "0"
        let index = Int32((c["sdpMLineIndex"] as? Int) ?? Int((c["sdpMLineIndex"] as? String) ?? "0") ?? 0)
        return (stripPrefix(raw), mid, index)
    }

    /// 本端候选按 `/ice` 接口要的浏览器 RTCIceCandidate 形状（无 "a=" 前缀，带 ufrag）。
    static func localCandidate(sdp: String, mid: String?, index: Int32) -> [String: Any] {
        var c: [String: Any] = ["candidate": stripPrefix(sdp), "sdpMid": mid ?? "0", "sdpMLineIndex": index]
        let parts = sdp.split(separator: " ")
        if let i = parts.firstIndex(of: "ufrag"), i + 1 < parts.count { c["usernameFragment"] = String(parts[i + 1]) }
        return c
    }

    /// 会话配置 `serverDetails.stunServerAddresses` 里的 STUN 服务器。
    static func stunServers(_ serverDetails: [String: Any]) -> [String] {
        ((serverDetails["stunServerAddresses"] as? [Any]) ?? []).compactMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.lowercased().hasPrefix("stun:") && $0.count > 5 }
    }

    /// 是否处于对称 NAT：同一本地 socket 对两个 STUN 服务器映射出了不同的公网地址/端口。
    static func isSymmetricNAT(_ candidates: [String]) -> Bool {
        var mapped: [String: Set<String>] = [:]
        for c in candidates {
            let p = c.split(separator: " ").map(String.init)
            guard p.count > 5, let t = p.firstIndex(of: "typ"), t + 1 < p.count, p[t + 1] == "srflx",
                  let a = p.firstIndex(of: "raddr"), a + 1 < p.count,
                  let r = p.firstIndex(of: "rport"), r + 1 < p.count else { continue }
            mapped["\(p[a + 1]):\(p[r + 1])", default: []].insert("\(p[4]):\(p[5])")
        }
        return mapped.values.contains { $0.count > 1 }
    }

    static func isIPv4(_ s: String) -> Bool {
        let p = s.split(separator: ".")
        return p.count == 4 && p.allSatisfy { UInt8($0) != nil }
    }
}
