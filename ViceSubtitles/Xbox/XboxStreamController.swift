import Foundation
import Combine

/// Xbox 串流音频的线程安全落点：tap 设备的 22050 Hz 单声道 PCM → 统计电平 + 转发给识别引擎。
/// tap 回调在音频处理队列，UI 定时在 tapQueue 之外轮询 snapshot；handler 在锁外调用（feed 本身非阻塞）。
final class XboxPCMSink: @unchecked Sendable {
    static let shared = XboxPCMSink()

    private let lock = NSLock()
    private var handler: (([Float], Double) -> Void)?
    private var sampleCount = 0
    private var chunkCount = 0
    private var level: Float = 0

    private init() {}

    func setHandler(_ handler: (([Float], Double) -> Void)?) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func consume(_ pcm: [Float], rate: Double) {
        guard !pcm.isEmpty else { return }
        var sum: Float = 0
        for s in pcm { sum += s * s }
        let rms = sqrt(sum / Float(pcm.count))
        lock.lock()
        sampleCount += pcm.count
        chunkCount += 1
        level = min(1, rms * 4)
        let h = handler
        lock.unlock()
        h?(pcm, rate)
    }

    func reset() {
        lock.lock()
        sampleCount = 0
        chunkCount = 0
        level = 0
        lock.unlock()
    }

    func snapshot() -> (samples: Int, chunks: Int, level: Float) {
        lock.lock()
        defer { lock.unlock() }
        return (sampleCount, chunkCount, level)
    }
}

enum XboxAuthState: Equatable {
    case signedOut
    case requestingCode
    case awaitingCode(userCode: String, url: String, expiresAt: Date)
    case verifying
    case signedIn(gamertag: String?)
    case failed(String)
}

enum XboxStreamPhase: Equatable {
    case idle
    case connecting(String)
    case streaming
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "未连接"
        case .connecting(let text): return text
        case .streaming: return "串流中（只取音频）"
        case .failed(let text): return "失败：\(text)"
        }
    }
}

/// Xbox xHome 串流控制器（P0 spike，实验性）：
/// 微软设备码登录 → 列主机 → gssv 会话 → WebRTC 协商/ICE → 音频 tap → 22050 Hz 单声道喂识别引擎。
/// 只在调用「连接」时建连，停止即关闭 PeerConnection 并 DELETE 主机会话（不待机常连）。
/// 协议流程移植自 iGreenLight（MIT）与其上游 Greenlight（MIT）；本类只保留只取音频所需路径。
final class XboxStreamController: ObservableObject {
    static let shared = XboxStreamController()

    private static let lastConsoleKey = "xbox.p0.lastConsoleID"
    static let requestedWidth = 1280
    static let requestedHeight = 720
    private static let fallbackBaseURL = "https://uks.core.gssv-play-prodxhome.xboxlive.com"

    // MARK: - 对 UI 发布的状态（主线程更新）

    @Published private(set) var auth: XboxAuthState = .signedOut
    @Published private(set) var consoles: [XboxConsole] = []
    @Published private(set) var consolesLoading = false
    @Published var selectedConsoleID: String? {
        didSet { UserDefaults.standard.set(selectedConsoleID, forKey: Self.lastConsoleKey) }
    }
    @Published private(set) var phase: XboxStreamPhase = .idle
    @Published private(set) var detailText = "未连接"
    @Published private(set) var handshakeDone = false
    @Published private(set) var audioSeconds: Double = 0
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var audioChunks = 0

    /// 是否已收到音频并进入串流态（供识别启动判断）。
    var isStreaming: Bool { phase == .streaming }

    // MARK: - 内部状态

    private var msaToken: MicrosoftAuth.UserToken?
    private var xhomeToken: XboxAuth.StreamToken?
    private var gamertag: String?
    /// 0.2.2（P2）：令牌刷新单飞，并发调用共用同一个刷新 Task，
    /// 避免 refresh token 轮换时并发刷新触发 invalid_grant 被登出。
    private let tokenLock = NSLock()
    private var tokenRefreshTask: Task<XboxAuth.StreamToken, Error>?

    private var authTask: Task<Void, Never>?
    private var authGeneration = 0
    /// 本机待完成的设备码登录（与 XboxTokenStore 持久化副本同步）；pollingActive = 轮询任务正在跑。
    private var pendingLogin: MicrosoftAuth.PendingLogin?
    private var pollingActive = false

    private var sessionTask: Task<Void, Never>?
    private var sessionGeneration = 0
    private var keepaliveTask: Task<Void, Never>?
    private var statsTimer: Timer?
    private var sessionAPI: XboxSessionAPI?
    private var rtc: XboxWebRTCClient?
    private var iceConnected = false

    private init() {
        // 全局唯一 tap 设备 → 本落点（工厂在首次建连时创建，这里只挂回调）。
        XboxWebRTCClient.tapDevice.onPCM = { pcm, rate in
            XboxPCMSink.shared.consume(pcm, rate: rate)
        }
        selectedConsoleID = UserDefaults.standard.string(forKey: Self.lastConsoleKey)
        startStatsTimer()
        restoreAuthIfPossible()
    }

    // MARK: - 统计轮询（主线程 Timer）

    private func startStatsTimer() {
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let snap = XboxPCMSink.shared.snapshot()
            let seconds = Double(snap.samples) / XboxAudioTapDevice.targetSampleRate
            if self.audioChunks != snap.chunks {
                self.audioChunks = snap.chunks
                self.audioSeconds = seconds
                self.audioLevel = snap.level
            }
            if self.iceConnected, snap.samples > 0, case .connecting = self.phase {
                self.phase = .streaming
                let text = self.handshakeDone ? "串流中（只取音频，握手已完成）" : "串流中（只取音频，等待握手完成）"
                self.detailText = text
                DiagnosticLog.shared.log("XBOX-STREAM", "串流就绪：已收到音频（\(String(format: "%.2f", seconds))s，电平 \(String(format: "%.2f", snap.level))）")
            }
        }
    }

    // MARK: - 微软账号登录（设备码）

    private func restoreAuthIfPossible() {
        if let token = XboxTokenStore.load() {
            msaToken = token
            auth = .verifying
            authGeneration += 1
            let gen = authGeneration
            pendingLogin = nil
            XboxTokenStore.clearPendingLogin()
            DiagnosticLog.shared.log("XBOX-AUTH", "发现本机已保存的登录，刷新 Xbox 令牌…")
            authTask = Task { [weak self] in await self?.fetchTokensAndFinish(gen: gen) }
            return
        }
        auth = .signedOut
        // App 在浏览器登录期间被系统回收（进程重启）：本机还留着未过期的设备码，继续轮询换取 token。
        resumePendingSignInIfNeeded()
    }

    /// 开始设备码登录（页面显示 8 位码 + 微软官方链接），并在后台轮询到完成。
    func beginSignIn() {
        authTask?.cancel()
        authTask = nil
        pollingActive = false
        authGeneration += 1
        let gen = authGeneration
        pendingLogin = nil
        XboxTokenStore.clearPendingLogin()
        auth = .requestingCode
        DiagnosticLog.shared.log("XBOX-AUTH", "开始设备码登录（向微软请求设备码）")
        authTask = Task { [weak self] in await self?.requestDeviceCodeAndPoll(gen: gen) }
    }

    func cancelSignIn() {
        authTask?.cancel()
        authTask = nil
        pollingActive = false
        authGeneration += 1
        pendingLogin = nil
        XboxTokenStore.clearPendingLogin()
        auth = .signedOut
        DiagnosticLog.shared.log("XBOX-AUTH", "已取消设备码登录")
    }

    func signOut() {
        authTask?.cancel()
        authTask = nil
        pollingActive = false
        authGeneration += 1
        stopSession(reason: "退出登录")
        msaToken = nil
        xhomeToken = nil
        gamertag = nil
        pendingLogin = nil
        XboxTokenStore.clear()
        XboxTokenStore.clearPendingLogin()
        consoles = []
        auth = .signedOut
        DiagnosticLog.shared.log("XBOX-AUTH", "已退出登录并清除本机 token")
    }

    /// App 回到前台 / 重新打开时调用（主线程）：
    /// 若本机有未过期的待完成设备码登录且当前没有轮询在跑（典型：App 在浏览器登录期间被系统回收后重启），
    /// 恢复「等待登录」界面并立即补查一次 token。正在跑轮询时（只是切后台挂起）不重启，避免重复取 token。
    func resumePendingSignInIfNeeded() {
        guard !pollingActive else { return }
        switch auth {
        case .requestingCode, .verifying, .signedIn:
            return
        case .awaitingCode, .signedOut, .failed:
            break
        }
        guard msaToken == nil else { return }
        guard let pending = pendingLogin ?? XboxTokenStore.loadPendingLogin() else { return }
        let remaining = pending.expiresAt.timeIntervalSinceNow
        guard remaining > 5 else {
            pendingLogin = nil
            XboxTokenStore.clearPendingLogin()
            if case .awaitingCode = auth {
                auth = .failed("验证码已过期（超过有效期），请重新点登录获取新验证码。")
            }
            DiagnosticLog.shared.log("XBOX-AUTH", "本机未完成的设备码已过期，已清除")
            return
        }
        authGeneration += 1
        let gen = authGeneration
        pendingLogin = pending
        pollingActive = true
        auth = .awaitingCode(userCode: pending.code.user_code, url: pending.code.verification_uri,
                             expiresAt: pending.expiresAt)
        DiagnosticLog.shared.log("XBOX-AUTH", "恢复设备码轮询（剩余约 \(Int(remaining))s，立即查询一次）")
        authTask = Task { [weak self] in
            await self?.runPoll(pending: pending, gen: gen, pollImmediately: true)
        }
    }

    private func requestDeviceCodeAndPoll(gen: Int) async {
        do {
            let code = try await MicrosoftAuth.startDeviceCode()
            let pending = MicrosoftAuth.PendingLogin(code: code, startedAt: Date())
            let accepted: Bool = await MainActor.run {
                guard gen == self.authGeneration else { return false }
                self.pendingLogin = pending
                self.pollingActive = true
                XboxTokenStore.savePendingLogin(pending)
                self.auth = .awaitingCode(userCode: code.user_code, url: code.verification_uri,
                                          expiresAt: pending.expiresAt)
                return true
            }
            guard accepted else { return }
            DiagnosticLog.shared.log("XBOX-AUTH", "已获取设备码（有效期 \(code.expires_in)s，已写入本机以便 App 被系统回收后继续），等待在微软官方页面完成登录")
            await runPoll(pending: pending, gen: gen, pollImmediately: false)
        } catch is CancellationError {
            await MainActor.run { if gen == self.authGeneration { self.pollingActive = false } }
        } catch {
            DiagnosticLog.shared.log("XBOX-AUTH", "获取设备码失败：\(error.localizedDescription)")
            await MainActor.run {
                guard gen == self.authGeneration else { return }
                self.pollingActive = false
                self.auth = .failed(error.localizedDescription)
            }
        }
    }

    /// 轮询设备码直到拿到微软账号 token；成功后保存并换取 Xbox 令牌。
    private func runPoll(pending: MicrosoftAuth.PendingLogin, gen: Int, pollImmediately: Bool) async {
        do {
            let token = try await MicrosoftAuth.pollDeviceCode(pending.code, notAfter: pending.expiresAt,
                                                               pollImmediately: pollImmediately)
            let stored: Bool = await MainActor.run {
                if gen == self.authGeneration { self.pollingActive = false }
                guard gen == self.authGeneration else { return false }
                self.auth = .verifying
                self.msaToken = token
                self.pendingLogin = nil
                XboxTokenStore.save(token)
                XboxTokenStore.clearPendingLogin()
                return true
            }
            guard stored else { return }
            DiagnosticLog.shared.log("XBOX-AUTH", "设备码登录完成，开始换取 Xbox 令牌")
            await fetchTokensAndFinish(gen: gen)
        } catch is CancellationError {
            await MainActor.run { if gen == self.authGeneration { self.pollingActive = false } }
        } catch {
            DiagnosticLog.shared.log("XBOX-AUTH", "设备码登录未完成：\(error.localizedDescription)")
            await MainActor.run {
                if gen == self.authGeneration { self.pollingActive = false }
                guard gen == self.authGeneration else { return }
                self.pendingLogin = nil
                XboxTokenStore.clearPendingLogin()
                self.auth = .failed(error.localizedDescription)
            }
        }
    }

    /// 用本机微软账号 token 换取 XSTS + xHome gssv token，完成后进入已登录态。
    private func fetchTokensAndFinish(gen: Int) async {
        do {
            let (home, gt) = try await refreshTokens()
            await MainActor.run {
                guard gen == self.authGeneration else { return }
                self.xhomeToken = home
                if let gt { self.gamertag = gt }
                self.auth = .signedIn(gamertag: self.gamertag)
            }
            DiagnosticLog.shared.log("XBOX-AUTH", "已登录，xHome token 就绪（market \(home.market)，玩家代号 \(gt ?? "-")）")
        } catch is CancellationError {
        } catch {
            DiagnosticLog.shared.log("XBOX-AUTH", "换取 Xbox 令牌失败：\(error.localizedDescription)")
            await MainActor.run {
                guard gen == self.authGeneration else { return }
                self.auth = .failed(error.localizedDescription)
            }
        }
    }

    /// 刷新链：MSA token（过期先 refresh）→ Xbox user authenticate → XSTS gssv → xHome gssv token。
    private func refreshTokens() async throws -> (XboxAuth.StreamToken, String?) {
        guard var ut = msaToken else {
            throw XboxHTTPError(status: 401, url: "msa", body: "尚未登录微软账号")
        }
        if !ut.isFresh {
            DiagnosticLog.shared.log("XBOX-AUTH", "微软账号 token 已过期，刷新中")
            do {
                let fresh = try await MicrosoftAuth.refresh(ut)
                ut = fresh
                msaToken = fresh
                XboxTokenStore.save(fresh)
            } catch {
                if let e = error as? MicrosoftAuth.OAuthError, e.error == "invalid_grant" {
                    XboxTokenStore.clear()
                    msaToken = nil
                }
                throw error
            }
        }
        let user = try await XboxAuth.userAuthenticate(msaAccessToken: ut.access_token)
        let gssv = try await XboxAuth.xstsAuthorize(userToken: user.Token, relyingParty: "http://gssv.xboxlive.com/")
        let web = try? await XboxAuth.xstsAuthorize(userToken: user.Token, relyingParty: "http://xboxlive.com")
        let home = try await XboxAuth.streamToken(gssvToken: gssv.Token, offering: "xhome")
        return (home, web?.gamertag)
    }

    private func validStreamToken() async throws -> XboxAuth.StreamToken {
        tokenLock.lock()
        if let t = xhomeToken, t.isFresh {
            tokenLock.unlock()
            return t
        }
        if let inflight = tokenRefreshTask {
            tokenLock.unlock()
            return try await inflight.value
        }
        let task = Task { [weak self] () throws -> XboxAuth.StreamToken in
            guard let self else {
                throw XboxHTTPError(status: 500, url: "token", body: "controller released")
            }
            defer {
                self.tokenLock.lock()
                self.tokenRefreshTask = nil
                self.tokenLock.unlock()
            }
            let (home, gt) = try await self.refreshTokens()
            self.tokenLock.lock()
            self.xhomeToken = home
            if let gt { self.gamertag = gt }
            self.tokenLock.unlock()
            return home
        }
        tokenRefreshTask = task
        tokenLock.unlock()
        return try await task.value
    }

    private func baseURL(_ token: XboxAuth.StreamToken) -> String {
        // 0.2.2（P3）：baseUri 带 Bearer gsToken 请求，只允许 https 且域名为
        // xboxlive.com 或其子域，否则回落内置官方地址。
        guard let raw = token.defaultRegion?.baseUri,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "xboxlive.com" || host.hasSuffix(".xboxlive.com") else {
            DiagnosticLog.shared.log("XBOX-AUTH", "baseUri 域名校验未通过，回落内置地址")
            return Self.fallbackBaseURL
        }
        return raw
    }

    private func transferToken() async throws -> String {
        guard let rt = msaToken?.refresh_token else {
            throw XboxHTTPError(status: 401, url: "msa", body: "尚未登录微软账号")
        }
        return try await MicrosoftAuth.transferToken(refreshToken: rt)
    }

    // MARK: - 主机列表

    func loadConsoles() {
        guard !consolesLoading else { return }
        consolesLoading = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let token = try await self.validStreamToken()
                let list = try await XboxConsoleAPI.homeServers(baseURL: self.baseURL(token), gsToken: token.gsToken)
                await MainActor.run {
                    self.consoles = list
                    self.consolesLoading = false
                    if self.selectedConsoleID == nil || !list.contains(where: { $0.id == self.selectedConsoleID }) {
                        self.selectedConsoleID = list.first?.id
                    }
                }
            } catch {
                DiagnosticLog.shared.log("XBOX-CONSOLE", "获取主机列表失败：\(error.localizedDescription)")
                await MainActor.run {
                    self.consolesLoading = false
                    self.detailText = "获取主机列表失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 串流会话

    /// 开始一次主机串流会话（只取音频）。已有会话/正在连接时不重复发起。
    func connectAndStream() {
        guard let consoleID = selectedConsoleID, !consoleID.isEmpty else {
            phase = .failed("请先刷新主机列表并选择主机")
            return
        }
        switch phase {
        case .connecting, .streaming:
            return
        case .idle, .failed:
            break
        }
        // .idle / .failed 状态下旧会话已在 finishSession 收尾（rtc/sessionAPI 已清空、已 DELETE）；
        // 这里只作废旧回调并开新会话代号。
        sessionGeneration += 1
        let gen = sessionGeneration
        XboxPCMSink.shared.reset()
        audioSeconds = 0
        audioLevel = 0
        audioChunks = 0
        handshakeDone = false
        phase = .connecting("准备令牌…")
        detailText = "准备令牌…"
        sessionTask = Task { [weak self] in await self?.runSession(consoleID: consoleID, gen: gen) }
    }

    /// 断开：关闭 PeerConnection、DELETE 主机会话、清空统计。
    func stopSession(reason: String = "手动断开") {
        stopSessionInternal(reason: reason)
    }

    private func stopSessionInternal(reason: String) {
        sessionTask?.cancel()
        sessionTask = nil
        finishSession(failedMessage: nil, reason: reason)
    }

    /// 统一收尾：作废当前会话代号、取消保活、关闭 PeerConnection（延迟 0.2s 让协议包发完）、
    /// DELETE 会话、复位状态。代号 +1 后，旧会话的回调（ICE/连接态/主机断开）都会被 gen 校验忽略。
    private func finishSession(failedMessage: String?, reason: String) {
        sessionGeneration += 1
        keepaliveTask?.cancel()
        keepaliveTask = nil
        sessionTask?.cancel()
        sessionTask = nil
        let rtcToClose = rtc
        let api = sessionAPI
        rtc = nil
        sessionAPI = nil
        iceConnected = false
        if let rtcToClose {
            rtcToClose.queue.asyncAfter(deadline: .now() + 0.2) { rtcToClose.close() }
        }
        if let api {
            Task { await api.stop() }
        }
        XboxPCMSink.shared.reset()
        publish {
            self.handshakeDone = false
            self.audioSeconds = 0
            self.audioLevel = 0
            self.audioChunks = 0
            if let failedMessage {
                self.phase = .failed(failedMessage)
                self.detailText = failedMessage
            } else {
                self.phase = .idle
                self.detailText = "未连接"
            }
        }
        DiagnosticLog.shared.log("XBOX-STREAM",
            failedMessage.map { "会话结束（失败）：\($0)" } ?? "会话已断开（\(reason)）")
    }

    private func publish(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    private func updateDetail(_ text: String) {
        publish {
            self.detailText = text
            if case .connecting = self.phase { self.phase = .connecting(text) }
        }
    }

    private func runSession(consoleID: String, gen: Int) async {
        do {
            let token = try await validStreamToken()
            try Task.checkCancellation()
            let base = baseURL(token)
            let deviceInfo = XboxDeviceInfo.header(width: Self.requestedWidth, height: Self.requestedHeight)
            let api = XboxSessionAPI(baseURL: base, gsToken: token.gsToken, deviceInfo: deviceInfo)
            await MainActor.run { self.sessionAPI = api }
            DiagnosticLog.shared.log("XBOX-STREAM",
                "开始 xHome 会话：主机 \(consoleID)，请求 \(Self.requestedWidth)x\(Self.requestedHeight)，base=\(URL(string: base)?.host ?? base)")

            updateDetail("创建串流会话（唤醒 / 连接主机）…")
            // play 放在独立任务：即使本流程被取消，也能拿到 sessionPath 以便 DELETE 会话。
            let playTask = Task { try await api.play(target: consoleID, locale: "en-US", osName: XboxDeviceInfo.osName) }
            do {
                _ = try await playTask.value
            } catch {
                if api.sessionPath.isEmpty { throw error }
            }
            let stillActive: Bool = await MainActor.run { gen == self.sessionGeneration }
            guard stillActive else {
                await api.stop()
                return
            }
            DiagnosticLog.shared.log("XBOX-STREAM", "会话已创建：\(api.sessionId)")

            updateDetail("等待主机就绪（唤醒 / 授权）…")
            try await api.waitForProvisioned(transferToken: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.transferToken()
            }) { state in
                let text: String
                switch state {
                case "ReadyToConnect": text = "向主机提交转移令牌…"
                case "Provisioning": text = "主机正在准备串流…"
                case "WaitingForResources": text = "等待主机资源…"
                default: text = "主机状态：\(state)"
                }
                await MainActor.run {
                    guard gen == self.sessionGeneration else { return }
                    self.detailText = text
                    if case .connecting = self.phase { self.phase = .connecting(text) }
                }
            }
            try Task.checkCancellation()
            DiagnosticLog.shared.log("XBOX-STREAM", "主机已就绪（Provisioned）")

            updateDetail("读取会话配置（STUN / 主机地址）…")
            var stun: [String] = []
            var extra: [(String, Int)] = []
            if let cfg = try? await api.configuration() {
                let sd = cfg["serverDetails"] as? [String: Any] ?? [:]
                stun = XboxICE.stunServers(sd)
                extra = extraConsoleCandidates(sd)
                DiagnosticLog.shared.log("XBOX-ICE", "会话配置：STUN \(stun.count) 个，配置内主机地址候选 \(extra.count) 个")
            }
            try Task.checkCancellation()

            updateDetail("协商 WebRTC（SDP）…")
            let client = try XboxWebRTCClient(stunServers: stun)
            await MainActor.run { self.rtc = client }
            wire(client, gen: gen)
            let offer = try await client.createOffer()
            let answer = try await api.exchangeSDP(offer: offer)
            DiagnosticLog.shared.log("XBOX-STREAM", "收到 SDP answer（\(answer.count) 字节）")
            try await client.setRemoteAnswer(answer)
            try Task.checkCancellation()

            updateDetail("交换 ICE 候选…")
            let payload = await client.localCandidatePayload()
            let remote = try await api.exchangeICE(payload)
            DiagnosticLog.shared.log("XBOX-ICE", "主机候选 \(remote.count) 条")
            await addRemoteCandidates(remote, extra: extra, rtc: client)
            try Task.checkCancellation()

            updateDetail("连接主机（ICE）…")
            startKeepalive(api, gen: gen)
            startConnectTimeout(gen: gen)
        } catch is CancellationError {
            // stopSession/断开时取消：收尾已由 finishSession 完成。
        } catch {
            let active: Bool = await MainActor.run { gen == self.sessionGeneration }
            if active {
                DiagnosticLog.shared.log("XBOX-STREAM", "会话失败：\(error.localizedDescription)")
                finishSession(failedMessage: "串流失败：\(error.localizedDescription)", reason: "失败")
            }
        }
    }

    /// serverDetails 里主机自身的有线/内网地址（iGreenLight 的 consoleAddressCandidate）。
    private func extraConsoleCandidates(_ sd: [String: Any]) -> [(String, Int)] {
        var out: [(String, Int)] = []
        func port(_ v: Any?) -> Int? { (v as? Int) ?? (v as? String).flatMap(Int.init) }
        if let ip = sd["ipV4Address"] as? String, XboxICE.isIPv4(ip), let p = port(sd["ipV4Port"]), p > 0 {
            out.append((ip, p))
        }
        if let ip = sd["ipAddress"] as? String, XboxICE.isIPv4(ip) {
            if let p = port(sd["port"]), p > 0 { out.append((ip, p)) }
            out.append((ip, 9002))
        }
        var seen = Set<String>()
        return out.filter { seen.insert("\($0.0):\($0.1)").inserted }
    }

    private func addRemoteCandidates(_ remote: [[String: Any]], extra: [(String, Int)], rtc: XboxWebRTCClient) async {
        var foundation = 10
        var defaultMid = "0"
        var defaultIndex: Int32 = 0
        for c in remote {
            guard let (sdp, mid, index) = XboxICE.remoteCandidate(c) else { continue }
            defaultMid = mid
            defaultIndex = index
            let parts = sdp.split(separator: " ")
            if parts.count > 4, parts[4].hasPrefix("2001"), let t = XboxICE.teredo(String(parts[4])) {
                DiagnosticLog.shared.log("XBOX-ICE", "Teredo 候选解码为 \(t.ip):\(t.port)")
                await rtc.addRemoteCandidate(XboxICE.hostCandidate(foundation: foundation, ip: t.ip, port: 9002),
                                             mid: mid, index: index)
                await rtc.addRemoteCandidate(XboxICE.hostCandidate(foundation: foundation + 1, ip: t.ip, port: t.port),
                                             mid: mid, index: index)
                foundation += 2
            }
            await rtc.addRemoteCandidate(sdp, mid: mid, index: index)
        }
        for (ip, port) in extra {
            await rtc.addRemoteCandidate(XboxICE.hostCandidate(foundation: foundation, ip: ip, port: port),
                                         mid: defaultMid, index: defaultIndex)
            foundation += 1
        }
    }

    private func wire(_ rtc: XboxWebRTCClient, gen: Int) {
        rtc.message.onHandshake = { [weak self, weak rtc] in
            // 被动模式：不发送真实输入；授权 + 请求最低档 720p + 客户端元数据，并做 1 秒中性输入问候防主机踢会话。
            rtc?.control.sendAuthorization()
            rtc?.control.requestResolution("720")
            rtc?.input.sendClientMetadata()
            if let rtc { self?.startInputHello(rtc: rtc) }
            DiagnosticLog.shared.log("XBOX-STREAM", "message 握手完成：已发送授权、720p 分辨率请求与客户端元数据（输入问候 1 秒）")
            DispatchQueue.main.async {
                guard let self, gen == self.sessionGeneration else { return }
                self.handshakeDone = true
                if self.phase == .streaming {
                    self.detailText = "串流中（只取音频，握手已完成）"
                }
            }
        }
        rtc.message.onServerDisconnect = { [weak self] in
            DispatchQueue.main.async {
                guard let self, gen == self.sessionGeneration, self.phase != .idle else { return }
                self.finishSession(failedMessage: "主机结束了会话（可能主机端退出游戏或会话超时）", reason: "主机结束")
            }
        }
        rtc.onIceState = { [weak self, weak rtc] state in
            DispatchQueue.main.async {
                guard let self, gen == self.sessionGeneration else { return }
                switch state {
                case .connected, .completed:
                    self.iceConnected = true
                    let snap = XboxPCMSink.shared.snapshot()
                    if self.phase == .streaming || snap.samples > 0 {
                        self.phase = .streaming
                        self.detailText = self.handshakeDone ? "串流中（只取音频，握手已完成）" : "串流中（只取音频，等待握手完成）"
                    } else {
                        self.phase = .connecting("已连接主机，等待音频帧…")
                        self.detailText = "已连接主机，等待音频帧…"
                    }
                case .failed:
                    let nat = rtc?.behindSymmetricNAT ?? false
                    let msg = nat
                        ? "ICE 失败：本网络为对称 NAT，主机无法回连（可在路由器给主机转发 UDP 9002 后重试）"
                        : "ICE 失败：无法与主机建立连接（请确认主机在线且已开启远程功能）"
                    self.finishSession(failedMessage: msg, reason: "ICE 失败")
                case .disconnected:
                    DiagnosticLog.shared.log("XBOX-STREAM", "ICE 暂时断开（可能自动恢复）")
                default:
                    break
                }
            }
        }
        rtc.onConnectionState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, gen == self.sessionGeneration, self.phase != .idle else { return }
                if state == .failed || state == .closed {
                    self.finishSession(failedMessage: "WebRTC 连接已断开（state \(state.rawValue)）", reason: "连接断开")
                }
            }
        }
    }

    private func startKeepalive(_ api: XboxSessionAPI, gen: Int) {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while true {
                do {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                } catch {
                    return
                }
                guard let self else { return }
                let active: Bool = await MainActor.run { gen == self.sessionGeneration }
                guard active else { return }
                do {
                    try await api.keepalive()
                } catch {
                    DiagnosticLog.shared.log("XBOX-STREAM", "keepalive 失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// iGreenLight InputPump 被动模式「输入问候」：
    /// 注册 pad 0，每 16ms 发一帧中性 input 报告，持续 1 秒后补发一帧并 gamepadChanged(added:false) 释放。
    /// 原因：主机会在会话开始约 60 秒内没看到任何 input 报告时以 KickForNoClientConnection 结束会话；
    /// 1 份报告足以让主机认定有客户端，之后保持静默会话。不发送真实输入，也不长期占用虚拟手柄。
    /// 全部在 rtc.queue 上执行；断开时 rtc 被清空，弱引用链自然停止。
    private func startInputHello(rtc: XboxWebRTCClient) {
        rtc.control.gamepadChanged(index: 0, added: true)
        DiagnosticLog.shared.log("XBOX-STREAM", "输入问候开始：注册 pad 0，16ms 中性报告持续 1 秒（防主机 60 秒无输入踢会话）")
        sendInputHelloTick(rtc: rtc, start: DispatchTime.now().uptimeNanoseconds)
    }

    private func sendInputHelloTick(rtc: XboxWebRTCClient, start: UInt64) {
        rtc.input.sendNeutralGamepad()
        let elapsed = DispatchTime.now().uptimeNanoseconds &- start
        if elapsed < 1_000_000_000 {
            rtc.queue.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self, weak rtc] in
                guard let self, let rtc else { return }
                self.sendInputHelloTick(rtc: rtc, start: start)
            }
        } else {
            rtc.control.gamepadChanged(index: 0, added: false)
            DiagnosticLog.shared.log("XBOX-STREAM", "输入问候结束：已释放虚拟 pad 0（不发送真实输入，主机本地手柄不受影响）")
        }
    }

    private func startConnectTimeout(gen: Int) {
        Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 40_000_000_000)
            } catch {
                return
            }
            DispatchQueue.main.async {
                guard let self, gen == self.sessionGeneration else { return }
                if case .connecting = self.phase {
                    let msg = self.iceConnected ? "已连上主机，但 40 秒内没有收到音频帧" : "40 秒内未能连上主机"
                    self.finishSession(failedMessage: msg, reason: "连接超时")
                }
            }
        }
    }
}
