import Foundation

// MARK: - 0.2.6 显示优先级（三路状态机，纯逻辑，可注入时间戳）

/// 三路字幕轨道：电台/音乐、警用对讲、路人对话。
/// 现有引擎只有一条音频流，每次给出当前最匹配的一路；三路「同时活跃」指三路各自维护
/// 「最近命中 + 过期时间」，排序只决定谁在主画面、谁在叠加条，任何一路都不会因为
/// 排在后面而停止识别。是否漏认属于引擎单流限制，不属于这里的显示逻辑。
enum DisplayTrack: String, CaseIterable, Identifiable {
    case radio
    case police
    case npc

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .radio: return "电台 / 音乐"
        case .police: return "警用对讲"
        case .npc: return "路人对话"
        }
    }

    /// 叠加条来源标识（短文案）。
    var sourceLabel: String {
        switch self {
        case .radio: return "电台"
        case .police: return "警用"
        case .npc: return "路人"
        }
    }

    var iconName: String {
        switch self {
        case .radio: return "radio"
        case .police: return "shield.fill"
        case .npc: return "person.wave.2.fill"
        }
    }
}

/// 排序预设：默认 / 警察优先 / 路人优先；自定义拖拽后不属于任何预设。
enum DisplayPriorityPreset: String, CaseIterable, Identifiable {
    case standard
    case policeFirst
    case npcFirst

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return "默认"
        case .policeFirst: return "警察优先"
        case .npcFirst: return "路人优先"
        }
    }

    var order: [DisplayTrack] {
        switch self {
        case .standard: return [.radio, .police, .npc]
        case .policeFirst: return [.police, .radio, .npc]
        case .npcFirst: return [.npc, .radio, .police]
        }
    }
}

/// 排序的编码/解析/持久化（UserDefaults 字符串 "radio,police,npc"）。
/// 永远做一次归一化：去重、补齐缺失轨道、截断到 3 项，保证任意脏数据都得到合法排列。
enum DisplayPriorityOrder {
    static let storageKey = "settings.displayPriorityOrder"
    static let defaultOrder: [DisplayTrack] = DisplayPriorityPreset.standard.order

    /// 归一化：保留给定顺序里的合法轨道并去重，缺失的按枚举顺序补齐，最多 3 项。
    static func normalized(_ order: [DisplayTrack]) -> [DisplayTrack] {
        var seen = Set<DisplayTrack>()
        var result: [DisplayTrack] = []
        for track in order where !seen.contains(track) {
            seen.insert(track)
            result.append(track)
            if result.count == DisplayTrack.allCases.count { break }
        }
        for track in DisplayTrack.allCases where !seen.contains(track) {
            result.append(track)
        }
        return result
    }

    static func encode(_ order: [DisplayTrack]) -> String {
        normalized(order).map { $0.rawValue }.joined(separator: ",")
    }

    static func parse(_ raw: String?) -> [DisplayTrack] {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            return defaultOrder
        }
        let parts = raw.split(separator: ",").compactMap {
            DisplayTrack(rawValue: String($0).trimmingCharacters(in: .whitespaces))
        }
        return normalized(parts)
    }

    static func preset(for order: [DisplayTrack]) -> DisplayPriorityPreset? {
        let target = normalized(order)
        return DisplayPriorityPreset.allCases.first { $0.order == target }
    }

    static func load(from defaults: UserDefaults = .standard) -> [DisplayTrack] {
        parse(defaults.string(forKey: storageKey))
    }

    static func save(_ order: [DisplayTrack], to defaults: UserDefaults = .standard) {
        defaults.set(encode(order), forKey: storageKey)
    }
}

/// 单路参数（默认值见 0.2.6 参数表 design/display-priority-params.md）。
struct DisplayTrackConfig: Equatable {
    /// 无新命中过期 TTL（秒）：超过即该路退场。
    var ttl: Double
    /// 句子结束后宽限（秒）：offset > cue.b + grace 即判该句结束。
    var grace: Double
    /// 叠加条比主画面提前退（秒）。
    var overlayLead: Double
    /// 主画面句后保持（秒）：等下一句，防播报间隙跳屏。
    var hold: Double
    /// 最短显示（秒）：主画面至少显示这么久，多路人排队不瞬间顶掉。
    var minDisplay: Double
}

/// 全局参数：三路各自一套 + 确认升级阈值。
struct DisplayPriorityConfig: Equatable {
    var radio = DisplayTrackConfig(ttl: 2.5, grace: 0.6, overlayLead: 0.8,
                                   hold: 1.5, minDisplay: 1.2)
    var police = DisplayTrackConfig(ttl: 3.0, grace: 0.8, overlayLead: 0.5,
                                    hold: 1.8, minDisplay: 1.5)
    var npc = DisplayTrackConfig(ttl: 2.0, grace: 0.5, overlayLead: 0.8,
                                 hold: 1.6, minDisplay: 1.2)
    /// 确认升级：连续命中帧数下限（默认 2 帧）。
    var confirmFrames: Int = 2
    /// 确认升级：首帧到确认的最短间隔（默认 0.5s ≈ 2 个 step）。
    var confirmInterval: Double = 0.5

    static let `default` = DisplayPriorityConfig()

    func config(for track: DisplayTrack) -> DisplayTrackConfig {
        switch track {
        case .radio: return radio
        case .police: return police
        case .npc: return npc
        }
    }

    mutating func set(_ config: DisplayTrackConfig, for track: DisplayTrack) {
        switch track {
        case .radio: radio = config
        case .police: police = config
        case .npc: npc = config
        }
    }
}

/// 参数持久化：所有数值写默认常量，但优先读 UserDefaults（settings.dp.*），
/// 诊断页滑杆改完即时生效，不为调参发版。
enum DisplayPrioritySettings {
    enum Field: String, CaseIterable {
        case ttl
        case grace
        case overlayLead
        case hold
        case minDisplay
    }

    static let keyPrefix = "settings.dp."
    static let confirmFramesKey = "settings.dp.confirmFrames"
    static let confirmIntervalKey = "settings.dp.confirmInterval"

    static let ttlRange: ClosedRange<Double> = 0.5...8.0
    static let graceRange: ClosedRange<Double> = 0.0...3.0
    static let overlayLeadRange: ClosedRange<Double> = 0.0...2.5
    static let holdRange: ClosedRange<Double> = 0.0...6.0
    static let minDisplayRange: ClosedRange<Double> = 0.2...4.0
    static let confirmFramesRange: ClosedRange<Int> = 1...6
    static let confirmIntervalRange: ClosedRange<Double> = 0.0...2.0

    static func key(_ track: DisplayTrack, _ field: Field) -> String {
        "\(keyPrefix)\(track.rawValue).\(field.rawValue)"
    }

    static func value(of config: DisplayTrackConfig, field: Field) -> Double {
        switch field {
        case .ttl: return config.ttl
        case .grace: return config.grace
        case .overlayLead: return config.overlayLead
        case .hold: return config.hold
        case .minDisplay: return config.minDisplay
        }
    }

    static func setValue(_ value: Double, of field: Field,
                         in config: inout DisplayTrackConfig) {
        switch field {
        case .ttl: config.ttl = value
        case .grace: config.grace = value
        case .overlayLead: config.overlayLead = value
        case .hold: config.hold = value
        case .minDisplay: config.minDisplay = value
        }
    }

    static func range(for field: Field) -> ClosedRange<Double> {
        switch field {
        case .ttl: return ttlRange
        case .grace: return graceRange
        case .overlayLead: return overlayLeadRange
        case .hold: return holdRange
        case .minDisplay: return minDisplayRange
        }
    }

    static func title(for field: Field) -> String {
        switch field {
        case .ttl: return "无新命中过期"
        case .grace: return "句后宽限"
        case .overlayLead: return "叠加条提前退"
        case .hold: return "主画面句后保持"
        case .minDisplay: return "最短显示"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> DisplayPriorityConfig {
        var config = DisplayPriorityConfig.default
        for track in DisplayTrack.allCases {
            var trackConfig = config.config(for: track)
            for field in Field.allCases {
                if let stored = defaults.object(forKey: key(track, field)) as? Double {
                    let range = range(for: field)
                    setValue(min(max(stored, range.lowerBound), range.upperBound),
                             of: field, in: &trackConfig)
                }
            }
            config.set(trackConfig, for: track)
        }
        if let frames = defaults.object(forKey: confirmFramesKey) as? Int {
            config.confirmFrames = min(max(frames, confirmFramesRange.lowerBound),
                                       confirmFramesRange.upperBound)
        } else if let frames = defaults.object(forKey: confirmFramesKey) as? Double {
            config.confirmFrames = min(max(Int(frames.rounded()), confirmFramesRange.lowerBound),
                                       confirmFramesRange.upperBound)
        }
        if let interval = defaults.object(forKey: confirmIntervalKey) as? Double {
            config.confirmInterval = min(max(interval, confirmIntervalRange.lowerBound),
                                         confirmIntervalRange.upperBound)
        }
        return config
    }

    static func save(_ config: DisplayPriorityConfig, to defaults: UserDefaults = .standard) {
        for track in DisplayTrack.allCases {
            let trackConfig = config.config(for: track)
            for field in Field.allCases {
                defaults.set(value(of: trackConfig, field: field), forKey: key(track, field))
            }
        }
        defaults.set(config.confirmFrames, forKey: confirmFramesKey)
        defaults.set(config.confirmInterval, forKey: confirmIntervalKey)
    }

    static func reset(to defaults: UserDefaults = .standard) {
        for track in DisplayTrack.allCases {
            for field in Field.allCases {
                defaults.removeObject(forKey: key(track, field))
            }
        }
        defaults.removeObject(forKey: confirmFramesKey)
        defaults.removeObject(forKey: confirmIntervalKey)
    }

    static func isDefault(_ config: DisplayPriorityConfig) -> Bool {
        config == DisplayPriorityConfig.default
    }
}

// MARK: - 状态机

/// 一次命中事件：某一路在 time 时刻命中某句（cue 起止 + 当前播放位置）。
struct DisplayTrackEvent: Equatable {
    let track: DisplayTrack
    let lineID: Int64
    let cueStart: Double?
    let cueEnd: Double?
    let offset: Double
    let time: TimeInterval
}

/// 单路内部状态。
struct DisplayTrackState: Equatable {
    var lineID: Int64
    var cueStart: Double?
    var cueEnd: Double?
    var offset: Double
    var firstMatchAt: TimeInterval
    var lastMatchAt: TimeInterval
    var hitCount: Int
    /// 确认时刻（nil = 尚未确认，只可上叠加条预热，不能上主画面）。
    var confirmedAt: TimeInterval?
    var lineSince: TimeInterval
    /// 成为主画面的时刻（最短显示约束用）。
    var mainSince: TimeInterval?
    /// 句末被判定结束的时刻（offset > cue.b + grace 首次成立；nil = 该句仍在播）。
    var sentenceEndedAt: TimeInterval?

    var isConfirmed: Bool { confirmedAt != nil }
}

/// 一次评估结果：主画面 + 叠加条（按排序，最多 2 条）+ 当前活跃轨道。
struct DisplayLayout: Equatable {
    var main: DisplayTrack?
    var overlays: [DisplayTrack]
    var active: [DisplayTrack]
}

/// 三路显示优先级状态机（纯逻辑、无 UI 依赖、时间戳注入便于测试）。
///
/// 规则（0.2.6 参数表）：
/// - 首次命中先上叠加条预热；连续 confirmFrames 帧且首帧起 ≥ confirmInterval 才确认升级。
/// - 主画面正在播一句时不被打断（抢占只在句间）；句末后保持 hold 再考虑切换。
/// - 同路新句立刻顶旧句，不受最短显示约束。
/// - 过期退场与切换同样受最短显示约束；叠加条比主画面提前退 overlayLead。
/// - 排序只决定显示，不停止识别；排队超出 2 条的不显示但在 active 里。
final class DisplayPriorityArbiter {
    static let maxOverlays = 2

    private(set) var entries: [DisplayTrack: DisplayTrackState] = [:]
    private(set) var main: DisplayTrack?
    var order: [DisplayTrack] = DisplayPriorityOrder.defaultOrder
    var config: DisplayPriorityConfig = .default

    init(order: [DisplayTrack] = DisplayPriorityOrder.defaultOrder,
         config: DisplayPriorityConfig = .default) {
        self.order = DisplayPriorityOrder.normalized(order)
        self.config = config
    }

    func reset() {
        entries.removeAll()
        main = nil
    }

    /// 某路换轨且无当前句（前奏 / 纯音乐）时立即清掉该路旧句，避免残句继续显示。
    func clearTrack(_ track: DisplayTrack) {
        entries.removeValue(forKey: track)
        if main == track { main = nil }
    }

    func entry(for track: DisplayTrack) -> DisplayTrackState? { entries[track] }

    /// 某路是否处于活跃（未过期）状态。
    func isActive(_ track: DisplayTrack, now: TimeInterval) -> Bool {
        guard let entry = entries[track] else { return false }
        return now <= activeUntil(entry, track: track) + Self.epsilon
    }

    /// 某路当前是否已确认（持续命中）。
    func isConfirmed(_ track: DisplayTrack) -> Bool {
        entries[track]?.isConfirmed ?? false
    }

    /// 记录一次命中。返回是否使状态发生变化（供调试/测试，不参与显示逻辑）。
    func ingest(_ event: DisplayTrackEvent) {
        let track = event.track
        let trackConfig = config.config(for: track)
        var entry: DisplayTrackState

        if let old = entries[track],
           event.time - old.lastMatchAt <= trackConfig.ttl + Self.epsilon {
            entry = old
            if entry.lineID != event.lineID {
                // 同路新句：立刻顶旧句（保留本次 burst 的确认状态与主画面起点）。
                entry.lineID = event.lineID
                entry.cueStart = event.cueStart
                entry.cueEnd = event.cueEnd
                entry.lineSince = event.time
                entry.sentenceEndedAt = nil
            }
            if entry.cueStart == nil, event.cueStart != nil { entry.cueStart = event.cueStart }
            if entry.cueEnd == nil, event.cueEnd != nil { entry.cueEnd = event.cueEnd }
            entry.hitCount += 1
            entry.lastMatchAt = event.time
            entry.offset = event.offset
        } else {
            // 新 burst（首次命中，或过期后重新出现）：确认从头累计。
            entry = DisplayTrackState(
                lineID: event.lineID,
                cueStart: event.cueStart,
                cueEnd: event.cueEnd,
                offset: event.offset,
                firstMatchAt: event.time,
                lastMatchAt: event.time,
                hitCount: 1,
                confirmedAt: nil,
                lineSince: event.time,
                mainSince: nil,
                sentenceEndedAt: nil)
            if main == track { main = nil }
        }

        if entry.confirmedAt == nil,
           entry.hitCount >= config.confirmFrames,
           event.time - entry.firstMatchAt >= config.confirmInterval - Self.epsilon {
            entry.confirmedAt = event.time
        }

        if let end = entry.cueEnd {
            if event.offset > end + trackConfig.grace {
                if entry.sentenceEndedAt == nil { entry.sentenceEndedAt = event.time }
            } else {
                entry.sentenceEndedAt = nil
            }
        } else {
            // 无真实结束时间：只能靠 TTL 兜底退场。
            entry.sentenceEndedAt = nil
        }

        if main == track, entry.mainSince == nil { entry.mainSince = event.time }
        entries[track] = entry
    }

    /// 时间推进评估：清理过期轨道、维护主画面与叠加条，返回当前布局。
    @discardableResult
    func evaluate(now: TimeInterval) -> DisplayLayout {
        let ordered = DisplayPriorityOrder.normalized(order)

        // 1) 清理彻底过期（超过 TTL）的轨道；主画面在最短显示未满前不清理
        //    （「过期退场同样受最短显示约束」）。
        for track in Array(entries.keys) {
            guard let entry = entries[track] else { continue }
            if now > activeUntil(entry, track: track) + Self.epsilon {
                if main == track,
                   let since = entry.mainSince,
                   now < since + config.config(for: track).minDisplay - Self.epsilon {
                    continue
                }
                entries.removeValue(forKey: track)
                if main == track { main = nil }
            }
        }

        // 2) 当前主画面是否仍可显示；不可显示时受最短显示约束兜底。
        if let current = main {
            if let entry = entries[current] {
                let canKeep = isMainDisplayable(entry, track: current, now: now)
                if !canKeep {
                    let minDisplay = config.config(for: current).minDisplay
                    let since = entry.mainSince ?? entry.firstMatchAt
                    if now < since + minDisplay - Self.epsilon {
                        // 最短显示未到：继续保留主画面。
                    } else {
                        var updated = entry
                        updated.mainSince = nil
                        entries[current] = updated
                        main = nil
                    }
                }
            } else {
                main = nil
            }
        }

        // 3) 无主画面：按排序从「已确认且仍处于主画面显示窗口」的轨道里选第一个。
        //    句末已过 hold 的轨道即使还在 TTL 内也不会被重新选回主画面。
        if main == nil {
            for track in ordered {
                guard let entry = entries[track], entry.isConfirmed,
                      isMainDisplayable(entry, track: track, now: now) else { continue }
                var promoted = entry
                promoted.mainSince = now
                entries[track] = promoted
                main = track
                break
            }
        }

        // 4) 叠加条：其余在显示窗口内的轨道（含未确认预热），按排序最多 2 条。
        var overlays: [DisplayTrack] = []
        var active: [DisplayTrack] = []
        for track in ordered {
            guard let entry = entries[track],
                  now <= activeUntil(entry, track: track) + Self.epsilon else { continue }
            active.append(track)
            guard track != main else { continue }
            guard now <= overlayDeadline(entry, track: track) + Self.epsilon else { continue }
            if overlays.count < Self.maxOverlays { overlays.append(track) }
        }
        return DisplayLayout(main: main, overlays: overlays, active: active)
    }

    /// 某路叠加条是否处于「待确认预热」（首帧/未满确认条件）。
    func isPendingOverlay(_ track: DisplayTrack, now: TimeInterval) -> Bool {
        guard let entry = entries[track], !entry.isConfirmed else { return false }
        return now <= overlayDeadline(entry, track: track) + Self.epsilon
    }

    // MARK: - 内部判定

    private static let epsilon: TimeInterval = 1e-9

    private func activeUntil(_ entry: DisplayTrackState, track: DisplayTrack) -> TimeInterval {
        entry.lastMatchAt + config.config(for: track).ttl
    }

    private func isMainDisplayable(_ entry: DisplayTrackState, track: DisplayTrack,
                                   now: TimeInterval) -> Bool {
        guard now <= activeUntil(entry, track: track) + Self.epsilon else { return false }
        if let ended = entry.sentenceEndedAt {
            return now <= ended + config.config(for: track).hold + Self.epsilon
        }
        return true
    }

    private func overlayDeadline(_ entry: DisplayTrackState, track: DisplayTrack) -> TimeInterval {
        let trackConfig = config.config(for: track)
        let activeDeadline = activeUntil(entry, track: track)
        guard entry.isConfirmed else {
            // 未确认预热：只闪一下叠加条，避免单帧误识别长时间挂条。
            return min(activeDeadline, entry.lastMatchAt + trackConfig.grace)
        }
        if let ended = entry.sentenceEndedAt {
            let lead = max(0, trackConfig.hold - trackConfig.overlayLead)
            return min(activeDeadline, ended + lead)
        }
        return activeDeadline
    }
}

// MARK: - 叠加条规格（纯逻辑常量，视图与测试共用）

/// 叠加条版式：固定预留区、不覆盖主画面；字号比主字幕小一档；最多两行；超长缩字不截断。
enum OverlayBarSpec {
    static let maxOverlays = DisplayPriorityArbiter.maxOverlays
    static let maxTextLines = 2
    /// 相对主字幕基准字号的倍率（小一档）。
    static let fontScale = 0.62
    static let rowHeightPhone = 46.0
    static let rowHeightPad = 54.0
    static let spacing = 8.0
    /// 沉浸（专注）模式下更小更透明。
    static let immersiveOpacity = 0.72
    static let immersiveScale = 0.90

    /// 预留区高度：仅按当前叠加条数量占位（0/1/2 条），主画面底部据此让位不被覆盖。
    static func reservedHeight(count: Int, isPhone: Bool) -> Double {
        let shown = min(max(count, 0), maxOverlays)
        guard shown > 0 else { return 0 }
        let row = isPhone ? rowHeightPhone : rowHeightPad
        return Double(shown) * row + Double(shown - 1) * spacing
    }
}

// MARK: - 路人说话人标签与配色

/// 路人说话人显示规则（数据限制下的诚实兜底）：
/// - cue.speaker 有值时直接显示该值；
/// - 无 speaker 数据（base 包全 NULL / npc 元数据仅内部）时用数据给的通用标签「路人」，
///   不编造角色名；颜色按轨号稳定，同一段对话内不会每句换色。
enum OverlaySpeakerStyle {
    static let paletteCount = 6
    static let fallbackLabel = "路人"

    static func label(speaker: String?) -> String {
        let trimmed = speaker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallbackLabel : trimmed
    }

    static func colorIndex(speaker: String?, trackN: Int) -> Int {
        let trimmed = speaker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return stableIndex(for: trimmed) }
        return abs(trackN) % paletteCount
    }

    static func stableIndex(for key: String) -> Int {
        var hash: UInt64 = 5381
        for byte in key.utf8 {
            hash = (hash &* 33) &+ UInt64(byte)
        }
        return Int(hash % UInt64(paletteCount))
    }
}
