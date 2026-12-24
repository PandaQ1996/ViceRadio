import AVFoundation
import Foundation

/// 线程安全的 Float32 环形缓冲：音频队列写入、按固定帧长取出。
/// 缓冲满时覆盖最旧样本（识别场景宁可丢旧数据也不能阻塞采集）。
final class PCMRingBuffer {
    private var storage: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var count = 0
    private let lock = NSLock()

    init(capacity: Int) {
        storage = [Float](repeating: 0, count: max(capacity, 1))
    }

    func write(_ samples: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        let capacity = storage.count
        for sample in samples {
            storage[writeIndex] = sample
            writeIndex = (writeIndex + 1) % capacity
            if count < capacity {
                count += 1
            } else {
                // 已满：读指针跟随前移，丢弃最旧样本
                readIndex = (readIndex + 1) % capacity
            }
        }
    }

    /// 取出恰好 frameSize 个样本；不足时返回 nil。
    func drain(frameSize: Int) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        guard count >= frameSize else { return nil }
        var frame = [Float]()
        frame.reserveCapacity(frameSize)
        let capacity = storage.count
        for _ in 0..<frameSize {
            frame.append(storage[readIndex])
            readIndex = (readIndex + 1) % capacity
        }
        count -= frameSize
        return frame
    }

    func clear() {
        lock.lock()
        readIndex = 0
        writeIndex = 0
        count = 0
        lock.unlock()
    }
}

enum AudioCaptureError: LocalizedError {
    case microphonePermissionDenied
    case noInputFormat
    case converterCreationFailed
    case underlying(String)

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "麦克风权限被拒绝，请在系统设置中允许 Vice Radio 使用麦克风。"
        case .noInputFormat:
            return "无法获取麦克风输入格式（设备无可用输入？）。"
        case .converterCreationFailed:
            return "创建音频格式转换器失败。"
        case .underlying(let detail):
            return detail
        }
    }
}

/// 麦克风采集层：AVAudioEngine 采集 -> 转成目标格式单声道 Float32
/// -> 环形缓冲 -> 按固定帧长回调给识别层。
///
/// 后台运行：Info.plist 已声明 UIBackgroundModes = audio，
/// AVAudioSession 保持 active 时切后台/锁屏可继续采集。
/// 注意 TrollStore 安装不改变这套常规权限模型：麦克风仍走系统弹窗授权。
final class AudioCapture: ObservableObject {
    // MARK: - 可调参数（已与引擎对齐）

    /// 目标采样率 22050 Hz 单声道 Float32。C++ 指纹引擎内部用窗函数
    /// sinc 重采样到 11025 Hz 单声道滑窗做匹配（指纹参数绑定 11025），
    /// 采集端无需降到 11025；22050 是其整数倍、重采样质量好，
    /// 且保留一倍带宽余量。改这里必须同步改
    /// NativeRecognitionEngine 的 session 采样率（建 session 时传入）。
    static let targetSampleRate: Double = 22050

    /// 回调给识别层的帧长（样本数）。引擎 push 是流式入环、无帧长/hop
    /// 要求，任意分块均可；当前无重叠、整帧推进，约 0.19 秒/帧
    /// （4096 @ 22050），识别节拍由引擎侧 step 定时器决定。
    static let frameSize = 4096

    /// 环形缓冲容量（样本数），约 4 秒，吸收引擎侧短暂抖动。
    static let ringBufferCapacity = Int(targetSampleRate) * 4

    // MARK: - 状态

    @Published private(set) var isRunning = false
    /// 0.2.2（P2）：同步运行标记，engine.start() 成功后立刻置位，
    /// stop() 以此判断，避免同 runloop 内「启动→立刻停止」被异步 isRunning 吞掉。
    private var engineActive = false
    /// 输入电平 0...1（RMS 放大后钳制），供 UI 指示麦克风是否收到声音。
    @Published private(set) var inputLevel: Float = 0

    /// PCM 帧回调（音频队列，非主线程）：单声道 Float32 + 采样率。
    var onPCMFrame: (([Float], Double) -> Void)?

    private let engine = AVAudioEngine()
    private let ringBuffer = PCMRingBuffer(capacity: AudioCapture.ringBufferCapacity)
    private var converter: AVAudioConverter?
    private var interruptionObserver: NSObjectProtocol?

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    // MARK: - 权限

    /// 当前麦克风授权状态（iPadOS 16 API；AVAudioApplication 是 iOS 17 的，禁用）。
    var recordPermission: AVAudioSession.RecordPermission {
        AVAudioSession.sharedInstance().recordPermission
    }

    /// 请求麦克风权限，已授权直接返回 true。
    func requestPermission() async -> Bool {
        switch recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    // MARK: - 启停

    func start() throws {
        guard !isRunning, !engineActive else { return }
        guard recordPermission == .granted else {
            throw AudioCaptureError.microphonePermissionDenied
        }

        let session = AVAudioSession.sharedInstance()
        do {
            // 0.1.14：改回录音类 + 测量模式（.record + .measurement）。
            // 0.1.12 为在控制中心开放「宽谱」切到 .playAndRecord + .videoChat，
            // 但 videoChat 会启用 VPIO 语音处理（降噪/AGC/频响塑形），真机 A/B
            // 对外放音乐识别是负优化；本 App 无播放需求，.record +
            // .measurement 关闭系统语音处理、保留平坦宽频响，适合指纹匹配。
            // 若设备/系统不支持 measurement，降级 .record + .default。
            // 0.1.25：测量模式可关（默认开）；关掉时走 .default，便于真机对比。
            let measurement = UserDefaults.standard.object(
                forKey: "settings.micMeasurementMode") as? Bool ?? true
            do {
                try session.setCategory(.record,
                                        mode: measurement ? .measurement : .default,
                                        options: [])
            } catch {
                try session.setCategory(.record, mode: .default, options: [])
            }
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            // 记录实际生效的会话参数，便于真机日志核对（模式/路由/采样率/通道）。
            let route = session.currentRoute
            let inputRoute = route.inputs.first
            let outputRoute = route.outputs.first
            DiagnosticLog.shared.log(
                "AUDIO",
                "音频会话 category=\(session.category.rawValue) "
                    + "mode=\(session.mode.rawValue) "
                    + "sampleRate=\(session.sampleRate) "
                    + "ioBuffer=\(String(format: "%.4f", session.ioBufferDuration))s "
                    // 0.2.2（P3）：不记录蓝牙耳机名等设备名称，只记端口类型。
                    + "输入=\(inputRoute?.portType.rawValue ?? "-") "
                    + "输出=\(outputRoute?.portType.rawValue ?? "-") "
                    + "其他音频=\(session.secondaryAudioShouldBeSilencedHint ? "有" : "无")")
        } catch {
            throw AudioCaptureError.underlying("配置音频会话失败：\(error.localizedDescription)")
        }

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        // 记录实际输入格式：采样率/通道数异常（如 0 或蓝牙 HFP 8k/16k）时
        // 一眼能从日志看出是会话/路由问题还是识别问题。
        DiagnosticLog.shared.log(
            "AUDIO",
            "输入格式 sampleRate=\(inputFormat.sampleRate) "
                + "channels=\(inputFormat.channelCount) "
                + "format=\(inputFormat.commonFormat.rawValue)")
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioCaptureError.noInputFormat
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioCapture.targetSampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioCaptureError.converterCreationFailed
        }
        self.converter = converter
        ringBuffer.clear()

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.handleInputBuffer(buffer, converter: converter, targetFormat: targetFormat)
        }

        observeInterruptions()

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw AudioCaptureError.underlying("启动音频引擎失败：\(error.localizedDescription)")
        }

        engineActive = true
        DispatchQueue.main.async { [weak self] in
            self?.isRunning = true
        }
    }

    func stop() {
        guard isRunning || engineActive else { return }
        engineActive = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        ringBuffer.clear()
        // 释放音频会话，让其他 App 的音频恢复。
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        DispatchQueue.main.async { [weak self] in
            self?.isRunning = false
            self?.inputLevel = 0
        }
    }

    // MARK: - 内部处理（音频队列）

    private func handleInputBuffer(
        _ buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) {
        let ratio = AudioCapture.targetSampleRate / buffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
            return
        }

        var conversionError: NSError?
        var inputConsumed = false
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if inputConsumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            inputConsumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil,
              let channelData = outputBuffer.floatChannelData,
              outputBuffer.frameLength > 0 else {
            return
        }

        let frameCount = Int(outputBuffer.frameLength)
        let samples = Array(UnsafeBufferPointer(start: channelData[0], count: frameCount))

        publishLevel(of: samples)
        ringBuffer.write(samples)
        while let frame = ringBuffer.drain(frameSize: AudioCapture.frameSize) {
            onPCMFrame?(frame, AudioCapture.targetSampleRate)
        }
    }

    private func publishLevel(of samples: [Float]) {
        guard !samples.isEmpty else { return }
        var sumOfSquares: Float = 0
        for sample in samples {
            sumOfSquares += sample * sample
        }
        let rms = sqrt(sumOfSquares / Float(samples.count))
        let level = min(1, rms * 4)
        DispatchQueue.main.async { [weak self] in
            self?.inputLevel = level
        }
    }

    /// 来电/闹钟等打断时系统会停掉采集；打断结束且系统建议恢复时自动重启。
    private func observeInterruptions() {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
                return
            }
            switch type {
            case .began:
                // 引擎已被系统暂停；保持 isRunning 语义由上层决定，这里只停引擎。
                self.engine.stop()
            case .ended:
                let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                if options.contains(.shouldResume), self.isRunning {
                    try? AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
                    try? self.engine.start()
                }
            @unknown default:
                break
            }
        }
    }
}
