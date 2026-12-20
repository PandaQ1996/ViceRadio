import Foundation

/// 模拟识别引擎：不做真实匹配，按时间轴轮播演示内容，
/// 让 UI（电台名、双语字幕、置信度、offset 推进）在真引擎/资源包
/// 接入前就能完整演示。演示字幕行见 Data/SampleSubtitles.swift，
/// contentID 与这里的演示段一一对应。
///
/// 注意：演示推进由内部定时器驱动（每 2 秒一个匹配事件），
/// 与 feed 进来的真实 PCM 无关；feed 只统计样本数，
/// 方便验证 AudioCapture -> 引擎 这条链路通不通。
final class MockRecognitionEngine: RecognitionEngine {
    var onMatch: ((RecognitionMatch) -> Void)?
    var onDiagnostic: ((RecognitionDiagnostic) -> Void)?
    private(set) var isReady = false

    /// 累计喂入的样本数（调试用）。
    private(set) var fedSampleCount: Int64 = 0

    private struct DemoSegment {
        let contentID: String
        let library: LibraryKind
        let stationID: String?
        let stationName: String?
        let title: String?
        let durationSeconds: Double
    }

    // 演示段：电台串场 -> 歌曲 -> 广告/新闻风格电台段，循环播放。
    // 均为占位演示内容，不代表 GTA6 实际电台/曲目。
    private let segments: [DemoSegment] = [
        DemoSegment(
            contentID: "demo_radio_001",
            library: .radio,
            stationID: "demo_station_a",
            stationName: "Vice Waves FM（演示）",
            title: "Morning Drive 串场",
            durationSeconds: 24
        ),
        DemoSegment(
            contentID: "demo_music_001",
            library: .music,
            stationID: "demo_station_a",
            stationName: "Vice Waves FM（演示）",
            title: "Neon Coastline（演示曲）",
            durationSeconds: 24
        ),
        DemoSegment(
            contentID: "demo_radio_002",
            library: .radio,
            stationID: "demo_station_b",
            stationName: "Leonida Talk（演示）",
            title: "整点新闻 + 广告",
            durationSeconds: 24
        ),
    ]

    private let tickInterval: TimeInterval = 2.0
    private var timer: DispatchSourceTimer?
    private var segmentIndex = 0
    private var offsetSeconds: Double = 0
    private var tickCount = 0
    private let lock = NSLock()

    func prepare() throws {
        isReady = true
    }

    func start() throws {
        guard isReady else {
            throw RecognitionError.engineNotReady("Mock 引擎尚未 prepare")
        }
        stopTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.pandaq.vicesubtitles.mock-engine"))
        timer.schedule(deadline: .now() + 0.6, repeating: tickInterval)
        timer.setEventHandler { [weak self] in
            self?.emitNextMatch()
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        stopTimer()
    }

    func feed(pcm: [Float], sampleRate: Double) {
        lock.lock()
        fedSampleCount += Int64(pcm.count)
        lock.unlock()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func emitNextMatch() {
        lock.lock()
        let segment = segments[segmentIndex]
        let offset = offsetSeconds
        tickCount += 1
        // 确定性伪置信度 0.84...0.97，避免引入随机导致演示不可复现。
        let confidence = 0.905 + 0.065 * sin(Double(tickCount) * 1.7)

        offsetSeconds += tickInterval
        if offsetSeconds >= segment.durationSeconds {
            offsetSeconds = 0
            segmentIndex = (segmentIndex + 1) % segments.count
        }
        lock.unlock()

        onDiagnostic?(RecognitionDiagnostic(
            stateText: "MOCK-LOCKED",
            isLocked: true,
            library: segment.library,
            trackN: nil,
            positionSeconds: offset,
            confidence: confidence,
            votes: nil,
            levelDb: nil,
            matchMs: nil,
            matchStage: nil,
            timestamp: Date()
        ))
        onMatch?(RecognitionMatch(
            contentID: segment.contentID,
            library: segment.library,
            stationID: segment.stationID,
            stationName: segment.stationName,
            title: segment.title,
            offsetSeconds: offset,
            confidence: confidence
        ))
    }
}
