import Foundation

/// gssv 主机串流会话接口（xHome）：/v5/sessions/home/play、/state、/connect、/configuration、/sdp、/ice、/keepalive。
/// 移植自 iGreenLight（MIT）Sources/API/SessionAPI.swift（其又源自 Greenlight desktop），只保留 xHome 所需部分，
/// 去掉探测钩子与日志里的敏感响应体（configuration 含 SRTP key，不落日志）。
final class XboxSessionAPI {
    let baseURL: String
    let gsToken: String
    private let deviceInfo: String
    private(set) var sessionPath: String = ""   // "v5/sessions/home/<id>"

    init(baseURL: String, gsToken: String, deviceInfo: String) {
        self.baseURL = baseURL
        self.gsToken = gsToken
        self.deviceInfo = deviceInfo
    }

    var sessionId: String { sessionPath.split(separator: "/").last.map(String.init) ?? "" }

    private var headers: [String: String] {
        ["Accept": "application/json", "Content-Type": "application/json",
         "X-Gssv-Client": "XboxComBrowser", "X-MS-Device-Info": deviceInfo,
         "Authorization": "Bearer " + gsToken]
    }

    private func url(_ suffix: String) -> String { baseURL + "/" + sessionPath + suffix }

    /// POST /v5/sessions/home/play，拿到 sessionPath。
    @discardableResult
    func play(target: String, locale: String, osName: String) async throws -> String {
        let tz = TimeZone.current.secondsFromGMT() / 60
        let body: [String: Any] = [
            "clientSessionId": "",
            "titleId": "",
            "systemUpdateGroup": "",
            "settings": ["nanoVersion": "V3;WebrtcTransport.dll", "enableOptionalDataCollection": false,
                         "enableTextToSpeech": false, "highContrast": 0, "locale": locale,
                         "useIceConnection": false, "timezoneOffsetMinutes": tz, "sdkType": "web", "osName": osName],
            "serverId": target,
            "fallbackRegionNames": [],
        ]
        let r = try await XboxHTTP.request("POST", baseURL + "/v5/sessions/home/play",
                                            headers: headers, body: XboxHTTP.jsonBody(body))
        guard let obj = r.object as? [String: Any], let path = obj["sessionPath"] as? String else {
            throw XboxHTTPError(status: r.status, url: "play", body: "play 响应缺少 sessionPath")
        }
        sessionPath = path
        return path
    }

    func state() async throws -> [String: Any] {
        let r = try await XboxHTTP.request("GET", url("/state"), headers: headers)
        return r.object as? [String: Any] ?? [:]
    }

    /// 轮询 /state 直到 Provisioned；出现 ReadyToConnect 时提交一次主机转移 token（/connect）。
    func waitForProvisioned(pollNanoseconds: UInt64 = 1_000_000_000, maxPolls: Int = 120,
                            transferToken: () async throws -> String,
                            onState: (String) async -> Void = { _ in }) async throws {
        var sentConnect = false
        for _ in 0..<maxPolls {
            try Task.checkCancellation()
            let s = try await state()
            let state = s["state"] as? String ?? "?"
            switch state {
            case "Provisioned":
                return
            case "Failed":
                let details = s["errorDetails"] as? [String: Any]
                throw XboxHTTPError(status: 0, url: "state",
                                    body: (details?["message"] as? String) ?? (details?["code"] as? String) ?? "会话失败")
            case "ReadyToConnect":
                if !sentConnect {
                    sentConnect = true
                    await onState(state)
                    try await connect(userToken: try await transferToken())
                    DiagnosticLog.shared.log("XBOX-SESSION", "已提交 /connect 转移 token")
                }
            default:
                await onState(state)
            }
            try await Task.sleep(nanoseconds: pollNanoseconds)
        }
        throw XboxHTTPError(status: 0, url: "state", body: "等待主机就绪超时")
    }

    func connect(userToken: String) async throws {
        try await XboxHTTP.request("POST", url("/connect"), headers: headers,
                                    body: XboxHTTP.jsonBody(["userToken": userToken]))
    }

    /// GET /configuration：返回 serverDetails（含主机地址、STUN）等；含敏感字段，调用方不可整体落日志。
    func configuration() async throws -> [String: Any] {
        let r = try await XboxHTTP.request("GET", url("/configuration"), headers: headers)
        return r.object as? [String: Any] ?? [:]
    }

    /// 提交 SDP offer，轮询拿到 answer SDP。
    func exchangeSDP(offer: String, requestId: String = "1") async throws -> String {
        let config: [String: Any] = [
            "chatConfiguration": ["bytesPerSample": 2, "expectedClipDurationMs": 20,
                                  "format": ["codec": "opus", "container": "webm"],
                                  "numChannels": 1, "sampleFrequencyHz": 24000],
            "chat": ["minVersion": 1, "maxVersion": 1],
            "control": ["minVersion": 1, "maxVersion": 3],
            "input": ["minVersion": 1, "maxVersion": 8],
            "message": ["minVersion": 1, "maxVersion": 1],
        ]
        try await XboxHTTP.request("POST", url("/sdp"), headers: headers,
                                    body: XboxHTTP.jsonBody(["messageType": "offer", "sdp": offer,
                                                             "requestId": requestId, "configuration": config]))
        let obj = try await pollExchange("/sdp")
        var answer: [String: Any] = [:]
        if let exchange = obj["exchangeResponse"] as? String,
           let a = (try? JSONSerialization.jsonObject(with: Data(exchange.utf8))) as? [String: Any] {
            answer = a
        }
        if let status = answer["status"] as? String, status != "success" {
            DiagnosticLog.shared.log("XBOX-SESSION", "SDP answer status=\(status)")
        }
        guard let sdp = answer["sdp"] as? String, !sdp.isEmpty else {
            throw XboxHTTPError(status: 0, url: "sdp", body: "offer 没有拿到 SDP answer")
        }
        return sdp
    }

    /// 提交本端 ICE 候选，轮询拿到主机候选。
    func exchangeICE(_ candidates: [[String: Any]]) async throws -> [[String: Any]] {
        try await XboxHTTP.request("POST", url("/ice"), headers: headers,
                                    body: XboxHTTP.jsonBody(["messageType": "iceCandidate", "candidate": candidates]),
                                    retryDropped: true)
        let obj = try await pollExchange("/ice")
        guard let exchange = obj["exchangeResponse"] as? String,
              let list = (try? JSONSerialization.jsonObject(with: Data(exchange.utf8))) as? [[String: Any]] else {
            throw XboxHTTPError(status: 0, url: "ice", body: "没有拿到主机 ICE 候选")
        }
        return list
    }

    private func pollExchange(_ suffix: String) async throws -> [String: Any] {
        for _ in 0..<60 {
            try Task.checkCancellation()
            let r = try await XboxHTTP.request("GET", url(suffix), headers: headers)
            if r.status == 200, let obj = r.object as? [String: Any] {
                if let err = obj["errorDetails"] as? [String: Any],
                   let msg = err["message"] as? String, !msg.isEmpty {
                    DiagnosticLog.shared.log("XBOX-SESSION", "\(suffix) errorDetails: \(msg.prefix(120))")
                }
                return obj
            }
            try await Task.sleep(nanoseconds: 750_000_000)
        }
        throw XboxHTTPError(status: 204, url: suffix, body: "等待 exchange 超时")
    }

    /// 30 秒一次保活（同时保持主机侧会话存活）。
    func keepalive() async throws {
        try await XboxHTTP.request("POST", url("/keepalive"), headers: headers,
                                    body: XboxHTTP.jsonBody([String: String]()))
    }

    /// 结束时 DELETE 会话，避免主机继续占着串流会话。
    func stop() async {
        guard !sessionPath.isEmpty else { return }
        _ = try? await XboxHTTP.request("DELETE", url(""), headers: headers)
        DiagnosticLog.shared.log("XBOX-SESSION", "已 DELETE 会话 \(sessionId)")
    }
}
