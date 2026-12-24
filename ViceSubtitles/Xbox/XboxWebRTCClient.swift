import Foundation
import WebRTC

/// xHome Remote Play 的 WebRTC 客户端（只取音频版）。
/// 移植自 iGreenLight（MIT）Sources/Streaming/WebRTCClient.swift，裁剪掉视频解码/渲染/输入/探测钩子：
/// - 音频收发器 sendRecv（48 kHz 立体声 Opus，解码后走 XboxAudioTapDevice 取数，不出声）；
/// - 视频收发器保留 recvOnly 参与协商但不挂渲染器/解码器（不触发 VideoToolbox，不显示画面）；
/// - 数据通道 control / input / message / chat 与 iGreenLight 相同。
final class XboxWebRTCClient: NSObject, RTCPeerConnectionDelegate, @unchecked Sendable {
    /// 全局唯一的工厂与 tap 音频设备（与 iGreenLight 一样 factory 只建一次）。
    static let tapDevice = XboxAudioTapDevice()
    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory(),
                                        audioDevice: tapDevice)
    }()

    let pc: RTCPeerConnection
    let queue = DispatchQueue(label: "com.pandaq.vicesubtitles.xbox.webrtc")
    let control: XboxControlChannel
    let input: XboxInputChannel
    let message: XboxMessageChannel
    let chat: XboxChatChannel

    var onIceState: ((RTCIceConnectionState) -> Void)?
    var onConnectionState: ((RTCPeerConnectionState) -> Void)?

    private var localCandidates: [RTCIceCandidate] = []
    // 0.2.0(7) 诊断：统计收到的音视频轨道数，供第 9 条（串流下路人语音）定位。
    private var audioReceivers = 0
    private var videoReceivers = 0
    private var gatheringComplete = false
    private var firstReflexive: Date?
    private let lock = NSLock()

    init(stunServers: [String]) throws {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = stunServers.isEmpty ? [] : [RTCIceServer(urlStrings: stunServers)]
        config.continualGatheringPolicy = .gatherOnce
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        // 网络抖动后让音频抖动缓冲更快追上（iGreenLight fastAudioCatchUp 同款）。
        config.audioJitterBufferFastAccelerate = true
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = XboxWebRTCClient.factory.peerConnection(with: config, constraints: constraints, delegate: nil) else {
            throw XboxDataChannel.SetupError(what: "PeerConnection")
        }
        self.pc = pc

        let audioInit = RTCRtpTransceiverInit()
        audioInit.direction = .sendRecv
        pc.addTransceiver(of: .audio, init: audioInit)
        // 视频：仍参与协商（recvOnly），但客户端不挂渲染器/解码器，也不请求关键帧。
        let videoInit = RTCRtpTransceiverInit()
        videoInit.direction = .recvOnly
        _ = pc.addTransceiver(of: .video, init: videoInit)

        control = try XboxControlChannel(pc: pc, queue: queue)
        input = try XboxInputChannel(pc: pc, queue: queue)
        message = try XboxMessageChannel(pc: pc, queue: queue)
        chat = try XboxChatChannel(pc: pc, queue: queue)
        super.init()
        pc.delegate = self
    }

    func createOffer() async throws -> String {
        let constraints = RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveAudio": "true",
                                                                     "OfferToReceiveVideo": "true"],
                                              optionalConstraints: nil)
        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.offer(for: constraints) { sdp, err in
                if let sdp { cont.resume(returning: sdp) } else { cont.resume(throwing: err ?? URLError(.unknown)) }
            }
        }
        // Greenlight sdp.ts：把 Opus 改成请求立体声（48 kHz stereo），主机将回 48 kHz 立体声。
        let munged = offer.sdp.replacingOccurrences(of: "useinbandfec=1", with: "useinbandfec=1;stereo=1")
        let local = RTCSessionDescription(type: .offer, sdp: munged)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(local) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }
        return munged
    }

    func setRemoteAnswer(_ sdp: String) async throws {
        // 0.2.0(7) 诊断：记录 SDP answer 的音频/视频 m-line 数与音频编码行数，
        // 用于判断主机是否提供了多于一路音频（如路人/语音通道在另一路）。
        let sdpLines = sdp.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let audioMLines = sdpLines.filter { $0.hasPrefix("m=audio") }.count
        let videoMLines = sdpLines.filter { $0.hasPrefix("m=video") }.count
        let audioCodecs = sdpLines.filter {
            $0.hasPrefix("a=rtpmap:") && ($0.contains("opus") || $0.contains("PCMU") || $0.contains("PCMA") || $0.contains("G722") || $0.contains("red"))
        }.count
        DiagnosticLog.shared.log("XBOX-WEBRTC", "SDP answer：音频 m-line \(audioMLines) 条，视频 \(videoMLines) 条，音频 rtpmap \(audioCodecs) 条")
        let desc = RTCSessionDescription(type: .answer, sdp: sdp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(desc) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }
    }

    /// 等待候选收集结束，或带 STUN 时在拿到第一个公网候选约 0.5 秒后返回（iGreenLight 同款策略）。
    func gatheredCandidates(timeout: TimeInterval = 3) async -> [RTCIceCandidate] {
        let deadline = Date().addingTimeInterval(timeout)
        while !gatheringSettled(), Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return candidatesSoFar()
    }

    private func gatheringSettled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return gatheringComplete || firstReflexive.map { Date().timeIntervalSince($0) >= 0.5 } ?? false
    }

    private func candidatesSoFar() -> [RTCIceCandidate] {
        lock.lock(); defer { lock.unlock() }
        return localCandidates
    }

    var behindSymmetricNAT: Bool { XboxICE.isSymmetricNAT(candidatesSoFar().map(\.sdp)) }

    /// gssv `/ice` 接口要的候选形状，末尾带 end-of-candidates。
    func localCandidatePayload() async -> [[String: Any]] {
        var payload: [[String: Any]] = await gatheredCandidates().map {
            XboxICE.localCandidate(sdp: $0.sdp, mid: $0.sdpMid, index: $0.sdpMLineIndex)
        }
        payload.append(["candidate": "a=end-of-candidates", "sdpMid": "0", "sdpMLineIndex": 0])
        return payload
    }

    private func finishGathering() {
        lock.lock(); gatheringComplete = true; lock.unlock()
    }

    func addRemoteCandidate(_ sdp: String, mid: String?, index: Int32) async {
        let cand = RTCIceCandidate(sdp: sdp, sdpMLineIndex: index, sdpMid: mid)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            pc.add(cand) { err in
                if let err { DiagnosticLog.shared.log("XBOX-ICE", "addIceCandidate 失败：\(err.localizedDescription)") }
                c.resume()
            }
        }
    }

    func close() {
        for ch in [control, input, message, chat] { ch.close() }
        pc.close()
    }

    // MARK: RTCPeerConnectionDelegate

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {
        DiagnosticLog.shared.log("XBOX-WEBRTC", "signaling \(stateChanged.rawValue)")
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        DiagnosticLog.shared.log("XBOX-WEBRTC", "ICE 状态 \(newState.rawValue)")
        onIceState?(newState)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        DiagnosticLog.shared.log("XBOX-WEBRTC", "ICE 收集状态 \(newState.rawValue)")
        if newState == .complete { finishGathering() }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        lock.lock()
        localCandidates.append(candidate)
        if firstReflexive == nil, candidate.sdp.contains(" typ srflx") { firstReflexive = Date() }
        lock.unlock()
        // 候选含本机/公网地址，只记类型不记完整 SDP。
        let type = candidate.sdp.contains(" typ srflx") ? "srflx"
            : candidate.sdp.contains(" typ host") ? "host"
            : candidate.sdp.contains(" typ relay") ? "relay" : "other"
        DiagnosticLog.shared.log("XBOX-ICE", "本端候选 \(type)")
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        DiagnosticLog.shared.log("XBOX-WEBRTC", "连接状态 \(newState.rawValue)")
        onConnectionState?(newState)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        if let a = rtpReceiver.track as? RTCAudioTrack {
            a.isEnabled = true
            audioReceivers += 1
            DiagnosticLog.shared.log("XBOX-WEBRTC", "收到音频轨 #\(audioReceivers)（48 kHz 立体声 → tap）")
        } else if rtpReceiver.track is RTCVideoTrack {
            videoReceivers += 1
            DiagnosticLog.shared.log("XBOX-WEBRTC", "收到视频轨 #\(videoReceivers)（不挂渲染/解码）")
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChangeLocalCandidate local: RTCIceCandidate,
                        remoteCandidate remote: RTCIceCandidate, lastReceivedMs: Int32, changeReason reason: String) {
        DiagnosticLog.shared.log("XBOX-ICE", "选中候选对（\(reason)）")
    }
}
