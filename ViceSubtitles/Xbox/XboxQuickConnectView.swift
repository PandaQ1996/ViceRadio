import SwiftUI
import UIKit
import Combine

/// 0.2.0(5)：主界面「连接 Xbox 并开始识别」的紧凑连接面板（实验性）。
/// 一键走完：微软设备码登录（未登录时）→ 选主机（已记住上次主机则直接连）→ 建连 → 串流就绪后
/// 自动以 Xbox 串流音频开始识别并关闭本面板。断线不会回到麦克风，由主界面给出重连 / 切回麦克风。
struct XboxQuickConnectView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var viewModel: SubtitleViewModel
    @ObservedObject private var xbox = XboxStreamController.shared
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var didAutoSignIn = false
    @State private var didAutoConnect = false
    @State private var loadedConsolesForSignedIn = false

    private var isSignedIn: Bool {
        if case .signedIn = xbox.auth { return true }
        return false
    }

    private var isConnectingOrStreaming: Bool {
        switch xbox.phase {
        case .connecting, .streaming: return true
        case .idle, .failed: return false
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                introSection
                accountSection
                consoleSection
                streamSection
            }
            .scrollContentBackground(.hidden)
            .background(ViceBackground())
            .tint(settings.accentTheme.color)
            .navigationTitle("连接 Xbox 并开始识别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { cancelAndClose() }
                }
            }
        }
        .interactiveDismissDisabled(true)
        .onAppear {
            xbox.resumePendingSignInIfNeeded()
            if !didAutoSignIn, case .signedOut = xbox.auth {
                didAutoSignIn = true
                copied = false
                xbox.beginSignIn()
            }
            if isSignedIn && xbox.consoles.isEmpty {
                xbox.loadConsoles()
            }
        }
        .onReceive(xbox.$auth) { state in
            if case .signedIn = state {
                if !loadedConsolesForSignedIn {
                    loadedConsolesForSignedIn = true
                    if xbox.consoles.isEmpty { xbox.loadConsoles() }
                }
            } else {
                loadedConsolesForSignedIn = false
            }
        }
        .onReceive(xbox.$consoles) { _ in
            autoConnectIfReady()
        }
        .onReceive(xbox.$phase) { phase in
            if phase == .streaming {
                // 识别已由 SubtitleViewModel 在串流就绪后自动开始；关闭面板回到主界面。
                dismiss()
            }
        }
    }

    // MARK: - 首次说明 / 实验性标识

    @ViewBuilder private var introSection: some View {
        Section {
            Label("实验性功能 · 非官方串流协议", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.orange)
            Text("Xbox 串流通过 xHome 局域网协议连接你的主机，只取游戏音频交给识别引擎：iPad 不出声、不显示画面，电视照常出声；串流期间主机「连接耳机时静音扬声器」需关闭。该协议不是微软官方开放接口（与 Greenlight 相同的客户端身份），存在账号被限制的理论风险，请自行评估后使用。")
                .font(.footnote)
                .foregroundColor(.secondary)
            Text("只在本次识别期间建连，停止识别或断开即删除主机会话；App 不接触微软密码，仅保存本机 token。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - 微软账号

    @ViewBuilder private var accountSection: some View {
        Section("第 1 步 · 微软账号") {
            switch xbox.auth {
            case .signedOut:
                Button {
                    copied = false
                    xbox.beginSignIn()
                } label: {
                    Label("使用微软账号登录", systemImage: "person.crop.circle.badge.plus")
                }
                Text("点按后得到 8 位验证码，在浏览器打开微软官方页面输入；登录完成回到 App 会自动继续。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            case .requestingCode:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在向微软请求设备码…")
                }
            case .awaitingCode(let userCode, let url, _):
                VStack(alignment: .leading, spacing: 10) {
                    Text("请在浏览器打开微软官方页面，输入 8 位验证码：")
                        .font(.subheadline)
                    Text(userCode)
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                    HStack(spacing: 16) {
                        Button {
                            UIPasteboard.general.string = userCode
                            copied = true
                        } label: {
                            Label(copied ? "已复制" : "复制验证码", systemImage: "doc.on.doc")
                        }
                        if let link = URL(string: url) {
                            Link(destination: link) {
                                Label("打开微软登录页", systemImage: "safari")
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("等待登录完成（保持联网，回到 App 自动继续）…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    Button("取消登录", role: .cancel) {
                        copied = false
                        xbox.cancelSignIn()
                    }
                }
                // 同一行多个按钮：borderless 避免点复制/打开页面时连带触发取消登录。
                .buttonStyle(.borderless)
            case .verifying:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在换取 Xbox 令牌…")
                }
            case .signedIn(let gamertag):
                Label("已登录：\(gamertag ?? "微软账号")", systemImage: "checkmark.seal.fill")
                    .foregroundColor(.green)
            case .failed(let message):
                Text("登录失败：\(message)")
                    .font(.footnote)
                    .foregroundColor(.red)
                Button("重新登录") {
                    copied = false
                    xbox.beginSignIn()
                }
            }
        }
    }

    // MARK: - 选主机

    @ViewBuilder private var consoleSection: some View {
        Section("第 2 步 · 选择主机") {
            if isSignedIn {
                HStack {
                    Button {
                        xbox.loadConsoles()
                    } label: {
                        Label("刷新主机列表", systemImage: "arrow.clockwise")
                    }
                    .disabled(xbox.consolesLoading)
                    if xbox.consolesLoading {
                        Spacer()
                        ProgressView()
                    }
                }
                if xbox.consoles.isEmpty {
                    Text("还没有主机。请确认主机已登录同一微软账号、已开启「远程功能」并处于开机或即时开启待机。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(xbox.consoles) { console in
                        Button {
                            xbox.selectedConsoleID = console.id
                            didAutoConnect = false
                            autoConnectIfReady()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(console.name)
                                        .foregroundColor(.primary)
                                    Text("\(console.typeLabel) · \(console.powerLabel)")
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if xbox.selectedConsoleID == console.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(settings.accentTheme.color)
                                }
                            }
                        }
                    }
                }
            } else {
                Text("先完成第 1 步登录，随后自动列出你的主机。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 连接

    @ViewBuilder private var streamSection: some View {
        Section("第 3 步 · 连接并开始识别") {
            HStack(spacing: 8) {
                Circle()
                    .fill(phaseColor)
                    .frame(width: 10, height: 10)
                Text(xbox.phase.label)
                    .font(.subheadline.weight(.medium))
            }
            if !xbox.detailText.isEmpty, xbox.detailText != xbox.phase.label {
                Text(xbox.detailText)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Button {
                startConnect()
            } label: {
                Label("连接 Xbox 并开始识别", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(!isSignedIn || xbox.selectedConsoleID == nil || isConnectingOrStreaming)
            if case .failed(let message) = xbox.phase {
                Text("连接失败：\(message)")
                    .font(.footnote)
                    .foregroundColor(.red)
                Text("请检查：主机已开机/即时开启待机、同一局域网、iPad 未开会影响 Xbox 域名的代理/加速器；然后点上方按钮重试。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Text("串流就绪后会自动关闭本面板并开始识别；识别中主界面常驻显示当前音源。停止识别即断开会话。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private var phaseColor: Color {
        switch xbox.phase {
        case .idle: return Color.secondary
        case .connecting: return Color.orange
        case .streaming: return Color.green
        case .failed: return Color.red
        }
    }

    // MARK: - 流程

    private func startConnect() {
        guard isSignedIn, xbox.selectedConsoleID != nil, !isConnectingOrStreaming else { return }
        viewModel.armXboxAutoStart()
        xbox.connectAndStream()
    }

    /// 已记住上次主机且主机列表已加载：直接连接；仅一台主机时自动选中并连接。
    private func autoConnectIfReady() {
        guard isSignedIn, !didAutoConnect, !isConnectingOrStreaming, !xbox.consoles.isEmpty else { return }
        if let selected = xbox.selectedConsoleID,
           xbox.consoles.contains(where: { $0.id == selected }) {
            didAutoConnect = true
            startConnect()
        } else if xbox.consoles.count == 1 {
            xbox.selectedConsoleID = xbox.consoles[0].id
            didAutoConnect = true
            startConnect()
        }
    }

    private func cancelAndClose() {
        viewModel.cancelXboxAutoStart()
        if xbox.phase != .streaming && xbox.phase != .idle {
            xbox.stopSession(reason: "取消连接")
        }
        dismiss()
    }
}
