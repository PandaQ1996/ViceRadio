import Foundation
import AVFAudio
import AudioToolbox
import WebRTC

/// 取代 libwebrtc 内置音频设备（P0 spike）：
/// - 用 48 kHz 立体声输出单元驱动 WebRTC 的播放取数（与 iGreenLight 的 GameAudioDevice 同思路，MIT）；
/// - 取到的解码 PCM 复制给识别引擎（48 kHz 立体声 Int16 → 重采样 22050 Hz 单声道 Float32）；
/// - 输出缓冲清零：iPad 端不出声（静音播放），电视侧照常出声。
///
/// 注意：机器人式的「数字直出」音频电平与麦克风外放不同，识别增益/静音阈值/同步偏移
/// 仍沿用当前设置，P0 阶段按实测调参。
final class XboxAudioTapDevice: NSObject, RTCAudioDevice, @unchecked Sendable {
    static let playoutSampleRate = 48_000.0
    static let targetSampleRate = 22_050.0
    private static let channels = 2

    private var unit: AudioUnit?
    private var delegate: RTCAudioDeviceDelegate?
    /// 音频渲染线程读取。
    fileprivate var playout: RTCAudioDeviceGetPlayoutDataBlock?
    private var playing = false
    private var observers: [NSObjectProtocol] = []

    // MARK: 重采样管线（处理队列）

    let tapQueue = DispatchQueue(label: "com.pandaq.vicesubtitles.xbox-audio-tap", qos: .userInteractive)
    private let ringLock = NSLock()
    /// 环形缓冲：立体声交错 Int16，按「帧」计数。
    private var ring = [Int16](repeating: 0, count: 48_000 * 2 * 2)   // 2 秒
    private var ringRead = 0
    private var ringWrite = 0
    private var ringCount = 0
    private var drainRunning = false
    private var droppedFrames = 0
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat

    /// PCM 输出（tapQueue 回调）：22050 Hz 单声道 Float32。
    var onPCM: (([Float], Double) -> Void)?

    override init() {
        let inF = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: XboxAudioTapDevice.playoutSampleRate,
                                channels: 2, interleaved: false)!
        let outF = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: XboxAudioTapDevice.targetSampleRate,
                                 channels: 1, interleaved: false)!
        inputFormat = inF
        outputFormat = outF
        converter = AVAudioConverter(from: inF, to: outF)
        super.init()
    }

    // MARK: RTCAudioDevice — 参数

    var deviceInputSampleRate: Double { Self.playoutSampleRate }
    var inputIOBufferDuration: TimeInterval { 0.01 }
    var inputNumberOfChannels: Int { 1 }
    var inputLatency: TimeInterval { 0 }
    var deviceOutputSampleRate: Double { Self.playoutSampleRate }
    var outputNumberOfChannels: Int { Self.channels }
    var outputIOBufferDuration: TimeInterval { max(0.005, AVAudioSession.sharedInstance().ioBufferDuration) }
    var outputLatency: TimeInterval { AVAudioSession.sharedInstance().outputLatency }

    // MARK: 生命周期

    private(set) var isInitialized = false

    func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
        self.delegate = delegate
        playout = delegate.getPlayoutData
        isInitialized = true
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] n in
                guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self?.delegate?.dispatchAsync { self?.resume() }
            },
            nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
                self?.delegate?.dispatchAsync { self?.rebuild() }
            },
        ]
        return true
    }

    func terminateDevice() -> Bool {
        _ = stopPlayout()
        disposeUnit()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        playout = nil
        delegate = nil
        isInitialized = false
        return true
    }

    // MARK: 播放（被 tap 取代：只取数、不出声）

    var isPlayoutInitialized: Bool { unit != nil }

    func initializePlayout() -> Bool {
        if unit != nil { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try configurePlayoutSession(session)
        } catch {
            let ns = error as NSError
            DiagnosticLog.shared.log("XBOX-AUDIO",
                "音频会话配置失败：domain=\(ns.domain) code=\(ns.code) \(ns.localizedDescription)；释放会话占用后重试")
            // 常见于上一次麦克风识别或上一会话仍占用 AVAudioSession（setCategory 返回 'what' 2003329396）。
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            do {
                try configurePlayoutSession(session)
            } catch {
                let ns2 = error as NSError
                DiagnosticLog.shared.log("XBOX-AUDIO",
                    "音频会话重试仍失败：domain=\(ns2.domain) code=\(ns2.code) \(ns2.localizedDescription)")
            }
        }

        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                             componentSubType: kAudioUnitSubType_RemoteIO,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else {
            DiagnosticLog.shared.log("XBOX-AUDIO", "找不到输出 AudioUnit")
            return false
        }
        var u: AudioUnit?
        guard AudioComponentInstanceNew(component, &u) == noErr, let u else {
            DiagnosticLog.shared.log("XBOX-AUDIO", "创建输出 AudioUnit 失败")
            return false
        }

        // WebRTC 交来的是 48 kHz 立体声 Int16（交错）。
        let bytesPerFrame = UInt32(Self.channels * 2)
        var format = AudioStreamBasicDescription(
            mSampleRate: Self.playoutSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(Self.channels), mBitsPerChannel: 16, mReserved: 0)
        var callback = AURenderCallbackStruct(
            inputProc: xboxAudioRender,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        var status = AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        if status == noErr {
            status = AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                                          UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        }
        if status == noErr { status = AudioUnitInitialize(u) }
        guard status == noErr else {
            DiagnosticLog.shared.log("XBOX-AUDIO", "输出 AudioUnit 配置失败：\(status)")
            AudioComponentInstanceDispose(u)
            return false
        }
        unit = u
        DiagnosticLog.shared.log("XBOX-AUDIO",
            "输出单元就绪：48 kHz 立体声 → tap（22050 Hz 单声道），设备采样率 \(Int(session.sampleRate)) Hz，"
            + "缓冲 \(String(format: "%.1f", session.ioBufferDuration * 1000)) ms")
        return true
    }

    /// 串流取数的音频会话：只用播放类 + 混音（静音输出，不打断其他 App 音频）。
    private func configurePlayoutSession(_ session: AVAudioSession) throws {
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setPreferredSampleRate(Self.playoutSampleRate)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
    }

    var isPlaying: Bool { playing }

    func startPlayout() -> Bool {
        guard let unit else { return false }
        let status = AudioOutputUnitStart(unit)
        playing = status == noErr
        DiagnosticLog.shared.log("XBOX-AUDIO", playing ? "tap 启动（取数，静音输出）" : "tap 启动失败：\(status)")
        return playing
    }

    func stopPlayout() -> Bool {
        if let unit, playing { AudioOutputUnitStop(unit) }
        playing = false
        return true
    }

    private func resume() {
        guard playing, let unit else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        let status = AudioOutputUnitStart(unit)
        DiagnosticLog.shared.log("XBOX-AUDIO", "打断结束，恢复 tap：\(status)")
    }

    private func rebuild() {
        let was = playing
        _ = stopPlayout()
        disposeUnit()
        if initializePlayout(), was { _ = startPlayout() }
    }

    private func disposeUnit() {
        guard let u = unit else { return }
        AudioUnitUninitialize(u)
        AudioComponentInstanceDispose(u)
        unit = nil
    }

    // MARK: 录制 — 不使用（麦克风从不打开）

    var isRecordingInitialized: Bool { false }
    func initializeRecording() -> Bool { true }
    var isRecording: Bool { false }
    func startRecording() -> Bool { true }
    func stopRecording() -> Bool { true }

    // MARK: 渲染线程 → 环形缓冲

    /// 由渲染回调调用（音频实时线程）：把交错立体声 PCM 写入环形缓冲，满了丢最旧。
    fileprivate func pushInterleaved(_ samples: UnsafePointer<Int16>, sampleCount: Int) {
        let frames = sampleCount / 2
        guard frames > 0 else { return }
        var startDrain = false
        ringLock.lock()
        let capacity = ring.count / 2
        for i in 0..<frames {
            if ringCount == capacity {
                ringRead = (ringRead + 1) % capacity
                ringCount -= 1
                droppedFrames += 1
            }
            ring[ringWrite * 2] = samples[i * 2]
            ring[ringWrite * 2 + 1] = samples[i * 2 + 1]
            ringWrite = (ringWrite + 1) % capacity
            ringCount += 1
        }
        if !drainRunning {
            drainRunning = true
            startDrain = true
        }
        ringLock.unlock()
        if startDrain {
            tapQueue.async { [weak self] in self?.drainLoop() }
        }
    }

    /// 处理队列：循环取出环形缓冲里的帧 → 重采样 → onPCM。
    private func drainLoop() {
        while true {
            ringLock.lock()
            let frames = ringCount
            guard frames > 0 else {
                drainRunning = false
                ringLock.unlock()
                return
            }
            let capacity = ring.count / 2
            let take = min(frames, 4800)
            var chunk = [Int16](repeating: 0, count: take * 2)
            for i in 0..<take {
                chunk[i * 2] = ring[ringRead * 2]
                chunk[i * 2 + 1] = ring[ringRead * 2 + 1]
                ringRead = (ringRead + 1) % capacity
            }
            ringCount -= take
            let dropped = droppedFrames
            droppedFrames = 0
            ringLock.unlock()

            if dropped > 0 {
                DiagnosticLog.shared.log("XBOX-AUDIO", "tap 缓冲溢出，丢弃 \(dropped) 帧")
            }
            convertAndEmit(stereoInterleaved: chunk, frames: take)
        }
    }

    /// 0.2.0(7) 诊断：每 5 秒记录左右声道各自电平（dB），用于判断人声/路人语音是否只在一侧或未进流。
    private var lastChannelLevelLog = Date.distantPast

    private func convertAndEmit(stereoInterleaved: [Int16], frames: Int) {
        guard frames > 0, let converter else { return }
        let now = Date()
        if now.timeIntervalSince(lastChannelLevelLog) >= 5, frames * 2 <= stereoInterleaved.count {
            lastChannelLevelLog = now
            var sumL = 0.0, sumR = 0.0
            for i in 0..<frames {
                let l = Double(stereoInterleaved[i * 2]) / 32768.0
                let r = Double(stereoInterleaved[i * 2 + 1]) / 32768.0
                sumL += l * l
                sumR += r * r
            }
            let n = Double(max(frames, 1))
            let dbL = 10 * log10(max(sumL / n, 1e-12))
            let dbR = 10 * log10(max(sumR / n, 1e-12))
            DiagnosticLog.shared.log("XBOX-AUDIO",
                String(format: "声道电平 L=%.1f dB R=%.1f dB（左右分开统计）", dbL, dbR))
        }
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frames)),
              let channels = inBuf.floatChannelData else { return }
        inBuf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            channels[0][i] = Float(stereoInterleaved[i * 2]) / 32768.0
            channels[1][i] = Float(stereoInterleaved[i * 2 + 1]) / 32768.0
        }
        let outCapacity = AVAudioFrameCount(Double(frames) * Self.targetSampleRate / Self.playoutSampleRate) + 512
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCapacity) else { return }
        var error: NSError?
        var consumed = false
        let status = converter.convert(to: outBuf, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inBuf
        }
        guard status != .error, error == nil, outBuf.frameLength > 0,
              let out = outBuf.floatChannelData else { return }
        let n = Int(outBuf.frameLength)
        let samples = Array(UnsafeBufferPointer(start: out[0], count: n))
        onPCM?(samples, Self.targetSampleRate)
    }

    /// 清空缓冲与统计（每次新串流前调用）。
    func resetTap() {
        ringLock.lock()
        ringRead = 0
        ringWrite = 0
        ringCount = 0
        droppedFrames = 0
        ringLock.unlock()
    }
}

/// 渲染线程：向 WebRTC 要下一批解码帧 → 复制给 tap → 清零输出（iPad 静音）。
private func xboxAudioRender(_ refCon: UnsafeMutableRawPointer, _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                             _ timestamp: UnsafePointer<AudioTimeStamp>, _ bus: UInt32, _ frames: UInt32,
                             _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    guard let data else { return noErr }
    let device = Unmanaged<XboxAudioTapDevice>.fromOpaque(refCon).takeUnretainedValue()
    let buffers = UnsafeMutableAudioBufferListPointer(data)
    var filled = false
    if let playout = device.playout, playout(flags, timestamp, Int(bus), frames, data) == noErr {
        filled = true
        // 输出格式为交错立体声 Int16：单缓冲，或每通道一缓冲（按单声道取）。
        if buffers.count == 1, let p = buffers[0].mData, buffers[0].mNumberChannels == 2 {
            let count = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
            device.pushInterleaved(p.assumingMemoryBound(to: Int16.self), sampleCount: count)
        } else if buffers.count >= 2 {
            // 罕见布局（分平面立体声）：交织后送入。
            let n = Int(min(buffers[0].mDataByteSize, buffers[1].mDataByteSize)) / MemoryLayout<Int16>.size
            if n > 0, let l = buffers[0].mData?.assumingMemoryBound(to: Int16.self),
               let r = buffers[1].mData?.assumingMemoryBound(to: Int16.self) {
                var interleaved = [Int16](repeating: 0, count: n * 2)
                for i in 0..<n {
                    interleaved[i * 2] = l[i]
                    interleaved[i * 2 + 1] = r[i]
                }
                interleaved.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress { device.pushInterleaved(base, sampleCount: n * 2) }
                }
            }
        } else if buffers.count == 1, let p = buffers[0].mData {
            // 单声道兜底：复制成双声道。
            let n = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
            let src = p.assumingMemoryBound(to: Int16.self)
            var interleaved = [Int16](repeating: 0, count: n * 2)
            for i in 0..<n {
                interleaved[i * 2] = src[i]
                interleaved[i * 2 + 1] = src[i]
            }
            interleaved.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress { device.pushInterleaved(base, sampleCount: n * 2) }
            }
        }
    }
    for buffer in buffers {
        if let p = buffer.mData { memset(p, 0, Int(buffer.mDataByteSize)) }
    }
    if !filled {
        flags.pointee.insert(.unitRenderAction_OutputIsSilence)
    }
    return noErr
}
