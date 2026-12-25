import Foundation
import Combine

/// 0.2.4：App 启动时查仓库最新版；有新版弹窗提示，点「前往下载」跳 Gitee 直链下载 IPA 覆盖安装。
/// 0.2.5：设置页增加手动「检查更新」（显示检查中 / 已是最新 / 网络失败），启动静默检测保留。
/// 不强制更新、不热更新、不后台自动下载；检查失败或离线静默，不打断使用。
final class AppUpdateChecker: ObservableObject {
    /// 有可展示的新版本时置为非 nil，ContentView / SettingsView 以 `.alert(item:)` 弹出；关闭即置 nil。
    @Published var prompt: AppUpdateInfo?
    /// 手动检查进行中（按钮显示菊花并禁用）。
    @Published var isChecking = false
    /// 手动检查的结果文案（已是最新 / 网络失败 / 发现新版）；启动静默检测不写。
    @Published var manualMessage: String?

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
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? AppVersion.marketing
    }

    /// 每次进程只查一次（onAppear 可能多次触发）。
    func checkIfNeeded() {
        guard !started else { return }
        started = true
        run(current: Self.currentVersion, manual: false)
    }

    /// 0.2.5：设置页手动检查更新；不受启动只查一次限制，可反复点。
    func checkManually() {
        guard !isChecking else { return }
        isChecking = true
        manualMessage = nil
        run(current: Self.currentVersion, manual: true)
    }

    private func run(current: String, manual: Bool) {
        // 先查 Gitee（国内直连更稳）；Gitee 不可用再查 GitHub，均失败静默/提示失败。
        fetch(AppUpdateFeed.giteeReleasesAPI) { [weak self] gitee in
            guard let self else { return }
            if let gitee {
                let info = AppUpdateFeed.latest(fromReleasesData: gitee,
                                                 currentVersion: current)
                self.finish(info: info, reachable: true, current: current, manual: manual)
                return
            }
            self.fetch(AppUpdateFeed.githubReleasesAPI) { [weak self] github in
                guard let self else { return }
                let info = github.flatMap {
                    AppUpdateFeed.latest(fromReleasesData: $0, currentVersion: current)
                }
                self.finish(info: info, reachable: github != nil, current: current,
                            manual: manual)
            }
        }
    }

    private func finish(info: AppUpdateInfo?, reachable: Bool,
                        current: String, manual: Bool) {
        DispatchQueue.main.async {
            self.isChecking = false
            if let info {
                self.prompt = info
                if manual {
                    self.manualMessage = AppUpdateFeed.manualResultMessage(
                        info: info, reachable: true, current: current)
                }
            } else if manual {
                self.manualMessage = AppUpdateFeed.manualResultMessage(
                    info: nil, reachable: reachable, current: current)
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
