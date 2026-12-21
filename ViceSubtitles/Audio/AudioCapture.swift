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
        guard !isRunning else { return }
        guard recordPermission == .granted else {
            throw AudioCaptureError.microphonePermissionDenied
        }

        let session = AVAudioSession.sharedInstance()
        do {
            // 麦克风模式（标准/语音凸显/宽谱）在 iPadOS 16.6 只对
            // 通话类会话开放：.record+.default 时控制中心显示不可用
            // （2026-12-21 真机实测）。改 .playAndRecord+.videoChat
            // 声明通话类采集，控制中心即可选宽谱（外放识别推荐，
            // 环境声不滤除）/语音凸显。defaultToSpeaker 防输出走听筒。
            // 只开 .allowBluetoothA2DP（蓝牙耳机/音箱作输出），不开
            // .allowBluetooth（HFP）：后者会把蓝牙设备麦克风纳入输入
            // 路由，可能抢走 iPad 本机麦克风（识别的是电视外放声，
            // 蓝牙麦离电视远且音质差），还会把输出压到通话音质。
            try session.setCategory(.playAndRecord, mode: .videoChat,
                                    options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            throw AudioCaptureError.underlying("配置音频会话失败：\(error.localizedDescription)")
        }

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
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

        DispatchQueue.main.async { [weak self] in
            self?.isRunning = true
        }
    }

    func stop() {
        guard isRunning else { return }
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
