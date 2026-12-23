import Foundation

/// Xbox 串流（xHome）REST 错误。
struct XboxHTTPError: LocalizedError {
    let status: Int
    let url: String
    let body: String
    var errorDescription: String? { "HTTP \(status)（\(url)）：\(body.prefix(300))" }
}

/// Xbox 串流（xHome）REST 请求的最小封装。
/// 移植自 iGreenLight（MIT）的 Sources/API/HTTP.swift，删去其诊断录像依赖；
/// 日志只记录方法、路径、状态码与耗时，不记录 Authorization、token 与响应体。
enum XboxHTTP {
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.httpCookieStorage = nil
        return URLSession(configuration: cfg)
    }()

    struct Response {
        let status: Int
        let data: Data
        func json<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(T.self, from: data) }
        var object: Any? { try? JSONSerialization.jsonObject(with: data) }
        var text: String { String(data: data, encoding: .utf8) ?? "" }
    }

    /// 保活连接被网络丢弃（切网/空闲超时）时的错误：GET 与幂等 POST 可重试一次。
    static func isDroppedConnection(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        if e.code == .networkConnectionLost { return true }
        guard e.code == .secureConnectionFailed else { return false }
        let stream = (e.userInfo["_kCFStreamErrorCodeKey"] as? NSNumber)?.intValue
        return stream == -9806 || stream == -9816
    }

    @discardableResult
    static func request(_ method: String, _ url: String, headers: [String: String] = [:], body: Data? = nil,
                        allowedStatus: ClosedRange<Int> = 200...299, retryDropped: Bool? = nil) async throws -> Response {
        do {
            return try await send(method, url, headers: headers, body: body, allowedStatus: allowedStatus)
        } catch where (retryDropped ?? (method == "GET")) && isDroppedConnection(error) && !Task.isCancelled {
            let path = URL(string: url)?.path ?? url
            DiagnosticLog.shared.log("XBOX-HTTP", "\(method) \(path) 连接丢失，重试一次")
            return try await send(method, url, headers: headers, body: body, allowedStatus: allowedStatus)
        }
    }

    private static func send(_ method: String, _ url: String, headers: [String: String], body: Data?,
                             allowedStatus: ClosedRange<Int>) async throws -> Response {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var req = URLRequest(url: u)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body
        let t0 = Date()
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            DiagnosticLog.shared.log("XBOX-HTTP", "\(method) \(u.path) 网络错误 \(ms)ms：\(error.localizedDescription)")
            throw error
        }
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        DiagnosticLog.shared.log("XBOX-HTTP", "\(method) \(u.path) -> \(status) \(data.count)B \(ms)ms")
        guard allowedStatus.contains(status) else {
            throw XboxHTTPError(status: status, url: url, body: String(data: data, encoding: .utf8) ?? "")
        }
        return Response(status: status, data: data)
    }

    static func form(_ dict: [String: String]) -> Data {
        var comps = URLComponents()
        comps.queryItems = dict.map { URLQueryItem(name: $0.key, value: $0.value) }
        let q = comps.percentEncodedQuery ?? ""
        return q.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8) ?? Data()
    }

    static func jsonBody(_ obj: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }
}
