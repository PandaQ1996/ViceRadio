import Foundation
import WebRTC
import QuartzCore

/// 数据通道基类（移植自 iGreenLight（MIT）Sources/Streaming/Channels.swift，裁剪到 P0 只取音频所需）。
class XboxDataChannel: NSObject, RTCDataChannelDelegate {
    let name: String
    let channel: RTCDataChannel
    let queue: DispatchQueue
    var onOpen: (() -> Void)?

    struct SetupError: LocalizedError {
        let what: String
        var errorDescription: String? { "无法建立连接（\(what)）" }
    }

    init(pc: RTCPeerConnection, name: String, protocolName: String, queue: DispatchQueue) throws {
        self.name = name
        self.queue = queue
        let cfg = RTCDataChannelConfiguration()
        cfg.isOrdered = true
        cfg.`protocol` = protocolName
        guard let channel = pc.dataChannel(forLabel: name, configuration: cfg) else {
            throw SetupError(what: "数据通道 \(name)")
        }
        self.channel = channel
        super.init()
        channel.delegate = self
    }

    var isOpen: Bool { channel.readyState == .open }

    /// 与 Greenlight 一致：字符串按 UTF-8 二进制帧发送。
    func send(_ text: String) { send(Data(text.utf8)) }

    func send(_ data: Data) {
        guard isOpen else {
            DiagnosticLog.shared.log("XBOX-CH", "\(name) 未打开，丢弃发送（state \(channel.readyState.rawValue)）")
            return
        }
        channel.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    func sendJSON(_ obj: [String: Any]) {
        send(String(data: XboxHTTP.jsonBody(obj), encoding: .utf8) ?? "{}")
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        DiagnosticLog.shared.log("XBOX-CH", "\(name) 状态 -> \(dataChannel.readyState.rawValue)")
        if dataChannel.readyState == .open {
            queue.async {
                self.didOpen()
                self.onOpen?()
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let d = buffer.data
        queue.async { self.didReceive(d, binary: buffer.isBinary) }
    }

    func didOpen() {}
    func didReceive(_ data: Data, binary: Bool) {}
    func close() { channel.close() }
}

/// control 通道：授权、分辨率请求、手柄注册。
final class XboxControlChannel: XboxDataChannel {
    init(pc: RTCPeerConnection, queue: DispatchQueue) throws {
        try super.init(pc: pc, name: "control", protocolName: "controlV1", queue: queue)
    }

    func sendAuthorization() {
        sendJSON(["message": "authorizationRequest", "accessKey": "4BDB3609-C1F1-4195-9B37-FEFF45DA8B8E"])
    }

    /// 请求最低档 720p（P0 只取音频，降带宽/发热；控制消息与官方网页端一致）。
    func requestResolution(_ alias: String) {
        sendJSON(["message": "userRequestedResolutionUpdate", "resolutionAlias": alias])
    }

    /// 注册 / 释放虚拟手柄槽位（与 Greenlight 一致）。输入问候期间临时注册 pad 0，1 秒后释放。
    func gamepadChanged(index: Int, added: Bool) {
        sendJSON(["message": "gamepadChanged", "gamepadIndex": index, "wasAdded": added])
        DiagnosticLog.shared.log("XBOX-CH", "control 发送 gamepadChanged pad \(index) \(added ? "added" : "removed")")
    }

    override func didReceive(_ data: Data, binary: Bool) {
        let text = String(data: data, encoding: .utf8) ?? "\(data.count)B"
        DiagnosticLog.shared.log("XBOX-CH", "control 收到：\(text.prefix(160))")
    }
}

/// message 通道：握手（Handshake / HandshakeAck）、客户端配置、事务应答。
final class XboxMessageChannel: XboxDataChannel {
    var onHandshake: (() -> Void)?
    var onServerDisconnect: (() -> Void)?
    var requestedWidth = 1280
    var requestedHeight = 720
    static let handshakeID = "be0bfc6d-1e83-4c8a-90ed-fa8601c5a179"

    init(pc: RTCPeerConnection, queue: DispatchQueue) throws {
        try super.init(pc: pc, name: "message", protocolName: "messageV1", queue: queue)
    }

    override func didOpen() {
        DiagnosticLog.shared.log("XBOX-CH", "message 发送握手")
        sendJSON(["type": "Handshake", "version": "messageV1", "id": Self.handshakeID, "cv": "0"])
    }

    override func didReceive(_ data: Data, binary: Bool) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else {
            DiagnosticLog.shared.log("XBOX-CH", "message 无法解析：\(String(data: data, encoding: .utf8)?.prefix(120) ?? "")")
            return
        }
        switch type {
        case "HandshakeAck":
            DiagnosticLog.shared.log("XBOX-CH", "message 握手完成")
            onHandshake?()
            sendConfig()
        case "TransactionStart", "Message":
            handle(obj)
        default:
            DiagnosticLog.shared.log("XBOX-CH", "message 未处理类型 \(type)")
        }
    }

    private func message(_ target: String, _ content: [String: Any]) -> [String: Any] {
        ["type": "Message", "content": String(data: XboxHTTP.jsonBody(content), encoding: .utf8) ?? "{}",
         "id": UUID().uuidString.lowercased(), "target": target, "cv": ""]
    }

    private func sendConfig() {
        sendJSON(message("/streaming/systemUi/configuration", ["version": [0, 2, 0], "systemUis": [Int]()]))
        sendJSON(message("/streaming/properties/clientappinstallidchanged",
                         ["clientAppInstallId": "c97d7ee0-73b2-4239-bf1d-9d805a338429"]))
        sendJSON(message("/streaming/characteristics/orientationchanged", ["orientation": 0]))
        sendJSON(message("/streaming/characteristics/touchinputenabledchanged", ["touchInputEnabled": false]))
        sendJSON(message("/streaming/characteristics/clientdevicecapabilities", [String: Any]()))
        let w = requestedWidth, h = requestedHeight
        sendJSON(message("/streaming/characteristics/dimensionschanged", [
            "horizontal": w, "vertical": h, "preferredWidth": w, "preferredHeight": h,
            "safeAreaLeft": 0, "safeAreaTop": 0, "safeAreaRight": w, "safeAreaBottom": h,
            "supportsCustomResolution": true,
        ]))
    }

    private func handle(_ obj: [String: Any]) {
        let target = obj["target"] as? String ?? ""
        let id = obj["id"] as? String ?? ""
        let content = (obj["content"] as? String).flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        } ?? [:]
        switch target {
        case "/streaming/sessionLifetimeManagement/serverInitiatedDisconnect":
            DiagnosticLog.shared.log("XBOX-CH", "主机会话主动结束（serverInitiatedDisconnect）")
            completeTransaction(id, "")
            onServerDisconnect?()
        case "/streaming/properties/titleinfo":
            DiagnosticLog.shared.log("XBOX-CH", "titleinfo 收到")
        case "/streaming/systemUi/messages/ShowMessageDialog":
            let title = content["TitleText"] as? String ?? ""
            let text = content["ContentText"] as? String ?? ""
            DiagnosticLog.shared.log("XBOX-CH", "主机弹窗：\(title) \(text.prefix(100))")
            completeTransaction(id, ["Result": 0])
        default:
            DiagnosticLog.shared.log("XBOX-CH", "message 未处理事务 \(target)")
            completeTransaction(id, "")
        }
    }

    /// 与 Greenlight 一致：content 是 JSON 字符串（空响应为 "\"\""）。
    func completeTransaction(_ id: String, _ content: Any) {
        let c: String
        if let s = content as? String {
            c = String(data: (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8), encoding: .utf8) ?? "\"\""
        } else {
            c = String(data: XboxHTTP.jsonBody(content), encoding: .utf8) ?? "\"\""
        }
        sendJSON(["type": "TransactionComplete", "content": c, "id": id, "cv": ""])
    }
}

/// input 通道：客户端元数据 + 开机后 1 秒中性手柄报告（仅防主机按无客户端踢会话），不发送真实输入；只读服务器元数据。
final class XboxInputChannel: XboxDataChannel {
    let startTime = CACurrentMediaTime()
    private var sequence: UInt32 = 0

    init(pc: RTCPeerConnection, queue: DispatchQueue) throws {
        try super.init(pc: pc, name: "input", protocolName: "1.0", queue: queue)
    }

    private var nowMs: Double { (CACurrentMediaTime() - startTime) * 1000 }

    /// 客户端元数据（report type 8）：u16 type + u32 seq + f64 timestampMs + u8 maxTouchPoints。
    func sendClientMetadata() {
        var data = Data()
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func f64(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        u16(8)
        u32(0)
        f64(nowMs)
        data.append(1)
        send(data)
    }

    /// 中性手柄输入报告（report type 2）：pad 0 无按键、双摇杆回中、扳机为 0。
    /// 主机在会话开始后约 60 秒内没收到任何 input 报告时，会以 KickForNoClientConnection 主动结束会话；
    /// 与 iGreenLight「controller on console（被动模式）」一致：只需在开头发约 1 秒中性报告，
    /// 之后主机保持会话，不注册常驻虚拟手柄、不发送真实输入，也不影响主机端本地手柄。
    func sendNeutralGamepad(index: UInt8 = 0) {
        var data = Data()
        func u8(_ v: UInt8) { data.append(v) }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func i16(_ v: Int16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u32be(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
        func f64(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        sequence &+= 1
        u16(2)                  // gamepad
        u32(sequence)
        f64(nowMs)
        u8(1)                   // 1 frame
        u8(index)
        u16(0)                  // button mask
        i16(0); i16(0)          // left stick
        i16(0); i16(0)          // right stick
        u16(0); u16(0)          // left / right trigger
        u32(1)                  // PhysicalPhysicality
        u32be(1)                // VirtualPhysicality（Greenlight 写大端）
        send(data)
    }

    override func didReceive(_ data: Data, binary: Bool) {
        guard data.count >= 2 else { return }
        let b = [UInt8](data.prefix(10))
        if b[0] == 16, b.count >= 10 {
            // serverMetadata：视频宽高（仅记录，不显示画面）。
            func u32(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
            DiagnosticLog.shared.log("XBOX-CH", "input 服务器视频尺寸 \(u32(6))x\(u32(2))（不渲染）")
        } else {
            DiagnosticLog.shared.log("XBOX-CH", "input 收到 report type \(b[0])，\(data.count)B")
        }
    }
}

/// chat 通道：只为协商存在，不做语音。
final class XboxChatChannel: XboxDataChannel {
    init(pc: RTCPeerConnection, queue: DispatchQueue) throws {
        try super.init(pc: pc, name: "chat", protocolName: "chatV1", queue: queue)
    }
}
