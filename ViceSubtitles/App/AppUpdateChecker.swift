import Foundation
import Combine

/// 0.2.4：App 启动时查仓库最新版；有新版弹窗提示，点「前往下载」跳 Gitee 直链下载 IPA 覆盖安装。
/// 不强制更新、不热更新、不后台自动下载；检查失败或离线静默，不打断使用。
final class AppUpdateChecker: ObservableObject {
    /// 有可展示的新版本时置为非 nil，ContentView 以 `.alert(item:)` 弹出；关闭即置 nil。
    @Published var prompt: AppUpdateInfo?

    private var started = false
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// 每次进程只查一次（onAppear 可能多次触发）。
    func checkIfNeeded() {
        guard !started else { return }
        started = true
        let current = Self.currentVersion
        // 先查 Gitee（国内直连更稳）；Gitee 不可用再查 GitHub，均失败静默。
        fetch(AppUpdateFeed.giteeReleasesAPI) { [weak self] data in
            if let data, let info = AppUpdateFeed.latest(fromReleasesData: data,
                                                         currentVersion: current) {
                DispatchQueue.main.async { self?.prompt = info }
                return
            }
            if data != nil { return }  // Gitee 正常返回且已是最新，无需再查 GitHub
            self?.fetch(AppUpdateFeed.githubReleasesAPI) { data in
                guard let data,
                      let info = AppUpdateFeed.latest(fromReleasesData: data,
                                                      currentVersion: current) else { return }
                DispatchQueue.main.async { self?.prompt = info }
            }
        }
    }

    /// 返回 nil 表示网络/解析失败；返回 Data 表示拿到了合法 Release 列表（无论是否有新版）。
    private func fetch(_ url: URL, completion: @escaping (Data?) -> Void) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("ViceRadio/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  json.first != nil else {
                completion(nil)
                return
            }
            completion(data)
        }.resume()
    }
}
