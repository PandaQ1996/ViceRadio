import SwiftUI
import UIKit

/// Xbox 串流 P0 测试页（实验特性，默认不启用，不混入 0.1.25(26)）。
/// 流程：微软设备码登录 → 列主机 → 连接（只取音频）→ 用 Xbox 音频开始识别 → 停止识别即断开删会话。
struct XboxP0View: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var viewModel: SubtitleViewModel
    @ObservedObject private var xbox = XboxStreamController.shared
    @ObservedObject private var diagnosticLog = DiagnosticLog.shared
    @State private var copied = false

    var body: some View {
        Form {
            accountSection
            consoleSection
            streamSection
            recognitionSection
            logSection
            footerSection
        }
        .scrollContentBackground(.hidden)
        .background(ViceBackground())
        .tint(settings.accentTheme.color)
        .navigationTitle("Xbox 串流（P0 测试）")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // 回到本页时若存在未完成的设备码登录（例如从浏览器切回），继续轮询。
            xbox.resumePendingSignInIfNeeded()
        }
    }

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

    private var phaseColor: Color {
        switch xbox.phase {
        case .idle: return Color.secondary
        case .connecting: return Color.orange
        case .streaming: return Color.green
        case .failed: return Color.red
        }
    }

    // MARK: - 微软账号

    @ViewBuilder private var accountSection: some View {
        Section("微软账号") {
            switch xbox.auth {
            case .signedOut:
                Button {
                    copied = false
                    xbox.beginSignIn()
                } label: {
                    Label("使用微软账号登录", systemImage: "person.crop.circle.badge.plus")
                }
                Text("设备码登录：点按后得到 8 位验证码，请在浏览器打开微软官方页面输入；App 不接触密码。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            case .requestingCode:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在向微软请求设备码…")
                }
            case .awaitingCode(let userCode, let url, _):
                VStack(alignment: .leading, spacing: 10) {
                    Text("请在浏览器打开下面的微软官方页面，输入 8 位验证码：")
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
                        Text("等待登录完成（保持联网）…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    Text("在浏览器输入验证码并完成登录后，回到 App 本页会自动继续，无需重新获取验证码。验证码有效期内即使 App 被系统关闭，重新打开也会自动接上。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button("取消登录", role: .cancel) {
                        copied = false
                        xbox.cancelSignIn()
                    }
                }
                // 关键修复：同一 Form 行里放了多个按钮，默认样式下点任一按钮会同时触发同行的「取消登录」
                //（表现为浏览器登录成功但 App 已退回未登录）。改用 borderless，各按钮只响应自己。
                .buttonStyle(.borderless)
            case .verifying:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在换取 Xbox 令牌…")
                }
            case .signedIn(let gamertag):
                Label("已登录：\(gamertag ?? "微软账号")", systemImage: "checkmark.seal.fill")
                    .foregroundColor(.green)
                Button("退出登录并清除本机 token", role: .destructive) {
                    xbox.signOut()
                }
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

    // MARK: - 主机

    @ViewBuilder private var consoleSection: some View {
        Section("主机（xHome）") {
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
                    Text("还没有主机。点「刷新主机列表」；若为空，请确认主机已登录同一微软账号、已开启「远程功能」且处于开机或即时开启待机。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(xbox.consoles) { console in
                        Button {
                            xbox.selectedConsoleID = console.id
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
                Text("登录后显示主机列表。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 串流

    @ViewBuilder private var streamSection: some View {
        Section("串流（只取音频）") {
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
            HStack(spacing: 12) {
                Button {
                    // 识别中（尤其是麦克风识别）会占用 AVAudioSession，先停止再建连；
                    // 否则 WebRTC 音频输出单元配置会失败（OSStatus 2003329396 / -10851）。
                    if viewModel.isRecognizing {
                        viewModel.stopRecognition()
                    }
                    xbox.connectAndStream()
                } label: {
                    Label("连接主机（只取音频）", systemImage: "antenna.radiowaves.left.and.right")
                }
                .disabled(!isSignedIn || xbox.selectedConsoleID == nil || isConnectingOrStreaming)
                Button(role: .destructive) {
                    xbox.stopSession()
                } label: {
                    Label("断开", systemImage: "xmark.circle")
                }
                .disabled(xbox.phase == .idle)
            }
            // 同一行两个按钮：borderless 防止点「连接」时连带触发「断开」（反之亦然）。
            .buttonStyle(.borderless)
            HStack {
                Label("音频 \(String(format: "%.1f", xbox.audioSeconds))s", systemImage: "waveform")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Spacer()
                Text("握手 \(xbox.handshakeDone ? "完成" : "未完成")")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.wave.2")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                ProgressView(value: Double(min(1, max(0, xbox.audioLevel))))
                    .progressViewStyle(.linear)
                Text(String(format: "%.2f", xbox.audioLevel))
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            Text("iPad 只取音频、不出声不显示画面；只在点「连接 / 开始识别」时建连，停止或断开即删除主机会话，不待机常连。")
                .font(.footnote)
                .foregroundColor(.secondary)
            Text("主机连接的电视 / 显示器没声音时：这是 Xbox 主机的音频设置，不是 App 静音。请在主机「设置 → 常规 → 音量和音频输出 → 其他选项（高级）」关闭「连接耳机时静音扬声器（Mute speaker audio when headset attached）」。该开关开启时，主机会把串流当作耳机接入并自动静音电视扬声器；关闭后主机电视与 iPad 同时得到音频，电视音量可按需调低。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - 识别验证

    @ViewBuilder private var recognitionSection: some View {
        Section("识别验证") {
            Button {
                viewModel.engineKind = .native
                settings.audioInputChoice = .xboxStream
                viewModel.startRecognition(source: .xboxStream)
            } label: {
                Label("用 Xbox 音频开始识别", systemImage: "captions.bubble")
            }
            .disabled(!xbox.isStreaming || viewModel.isRecognizing)
            if viewModel.isRecognizing {
                Button(role: .destructive) {
                    viewModel.stopRecognition()
                } label: {
                    Label("停止识别（同时断开串流）", systemImage: "stop.circle")
                }
            }
            Text("识别状态：\(viewModel.statusText)")
                .font(.footnote)
                .foregroundColor(.secondary)
            Text("0.2.0(5) 起主界面待机页开始按钮上方有「麦克风 / Xbox 串流」分段控件（默认麦克风、记住上次选择）；选 Xbox 串流未连接时按钮为「连接 Xbox 并开始识别」，一键完成登录、选主机、建连并自动开始识别。识别中左下常驻显示当前音源；本页按钮仍可用于单独验证。")
                .font(.footnote)
                .foregroundColor(.secondary)
            if let station = viewModel.stationName, !station.isEmpty {
                Text("当前电台：\(station)")
                    .font(.footnote)
            }
            if let line = viewModel.currentLine {
                VStack(alignment: .leading, spacing: 4) {
                    if !line.textZH.isEmpty {
                        Text(line.textZH)
                            .font(.subheadline.weight(.semibold))
                    }
                    if !line.textEN.isEmpty {
                        Text(line.textEN)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            } else if viewModel.isRecognizing {
                Text("暂未锁定字幕（等待音频/引擎锁定）…")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Text("Xbox 音频源固定使用 C++ 指纹引擎；停止识别会断开串流并删除主机会话。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Xbox 日志

    @ViewBuilder private var logSection: some View {
        Section("Xbox 日志（最近）") {
            let lines = Array(diagnosticLog.recentLines.filter { $0.contains("[XBOX") }.suffix(12))
            if lines.isEmpty {
                Text("暂无 Xbox 相关日志。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(lines.indices, id: \.self) { index in
                    Text(lines[index])
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }
            Text("完整日志见「设置 → 诊断与日志导出」。日志不记录 token 与密码。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var footerSection: some View {
        Section("说明") {
            Text("P0 测试包：Xbox xHome 局域网串流只取音频，实验性功能、默认关闭，不混入 0.1.25(26)。使用非官方串流协议（与 Greenlight / iGreenLight 同款客户端身份），存在账号风险，PandaQ 已确认接受；协议核心移植自 iGreenLight / Greenlight（MIT），WebRTC 为 BSD-3。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}
