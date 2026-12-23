import Foundation

/// xHome 主机（来自 gssv `/v6/servers/home`）。
struct XboxConsole: Identifiable, Hashable, Codable {
    let id: String          // serverId
    let name: String
    let consoleType: String
    let powerState: String

    var isOn: Bool { powerState == "On" }

    var powerLabel: String {
        switch powerState {
        case "On": return "开机"
        case "ConnectedStandby": return "待机（可远程唤醒）"
        case "Off": return "已关机"
        case "Unknown": return "状态未知"
        default: return powerState
        }
    }

    var typeLabel: String {
        switch consoleType {
        case "XboxSeriesX": return "Xbox Series X"
        case "XboxSeriesS": return "Xbox Series S"
        case "XboxOne": return "Xbox One"
        case "XboxOneS": return "Xbox One S"
        case "XboxOneX": return "Xbox One X"
        default: return consoleType
        }
    }
}

/// 主机列表接口（移植自 iGreenLight（MIT）Sources/API/ConsoleAPI.swift）。
enum XboxConsoleAPI {
    /// GET {xhome base}/v6/servers/home
    static func homeServers(baseURL: String, gsToken: String) async throws -> [XboxConsole] {
        let r = try await XboxHTTP.request("GET", baseURL + "/v6/servers/home?mr=50", headers: [
            "Authorization": "Bearer " + gsToken,
            "Accept": "application/json",
            "X-Gssv-Client": "XboxComBrowser",
        ])
        guard let obj = r.object as? [String: Any], let results = obj["results"] as? [[String: Any]] else { return [] }
        let consoles: [XboxConsole] = results.compactMap { d in
            guard let id = d["serverId"] as? String else { return nil }
            return XboxConsole(id: id,
                               name: d["deviceName"] as? String ?? id,
                               consoleType: d["consoleType"] as? String ?? "Xbox",
                               powerState: d["powerState"] as? String ?? "Unknown")
        }
        let summary = consoles.map { "\($0.name)(\($0.typeLabel), \($0.powerLabel))" }.joined(separator: "；")
        DiagnosticLog.shared.log("XBOX-CONSOLE", "主机列表 \(consoles.count) 台：\(summary.isEmpty ? "无" : summary)")
        return consoles
    }
}
