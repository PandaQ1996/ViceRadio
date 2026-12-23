import Foundation
import SQLite3

/// 一行双语字幕（对应资源包 cue 表一行）。
struct SubtitleLine: Identifiable, Equatable {
    /// 合成 id：cue 表无主键列，用 trackN 与轨内序号拼，避免 SwiftUI 列表冲突。
    let id: Int64
    /// "库:轨号"，如 "radio:1234"；与 RecognitionMatch.contentID 同格式。
    let contentID: String
    let library: LibraryKind
    /// 1-based 轨号（tracks.n / 引擎 track_n）。
    let trackN: Int
    /// 起止时间，单位秒（轨内相对时间，cue.a / cue.b）。
    let startSeconds: Double
    let endSeconds: Double
    /// 原文（cue.src）。
    let textEN: String
    /// 中文（cue.zh）。
    let textZH: String
    /// 说话人（cue.speaker，可空）。
    let speaker: String?
}

/// 轨元信息（tracks 表一行），补齐电台名/标题用。
struct ContentInfo: Equatable {
    let contentID: String
    let library: LibraryKind?
    let trackN: Int
    /// tracks.id（字符串 id，可空；警用 schema 无此列）。
    let trackID: String?
    /// 电台显示名：radio 库优先 station_zh，其次 StationNames 译名表，
    /// 格式「中文名（English）」；music/npc 库保持 station_zh ?? station_en。
    let stationName: String?
    let stationNameEN: String?
    /// tracks.station_zh 原值（官方译名表优先时作兜底，V4 两行排版用）。
    var stationNameZH: String? = nil
    /// tracks.title。
    let title: String?
    /// tracks.category。
    let category: String?
    /// tracks.duration（秒）。
    let durationSeconds: Double?
}

enum SubtitleStoreError: LocalizedError {
    case databaseNotFound(String)
    case openFailed(String)
    case queryFailed(String)

    var errorDescription: String? {
        switch self {
        case .databaseNotFound(let path):
            return "字幕库不存在：\(path)，请先下载资源包。"
        case .openFailed(let detail):
            return "打开字幕库失败：\(detail)"
        case .queryFailed(let detail):
            return "字幕查询失败：\(detail)"
        }
    }
}

/// 字幕库查询层：系统 libsqlite3 C API 封装，零第三方依赖。
/// 一个实例对应一个库（radio/music/npc 各一份 subtitles.sqlite）。
///
/// 真实 schema（上游 cuicui-V5/gtavi-radio-zh-android，研读报告 §3.3）：
///   标准（radio/music/npc）：
///     tracks(n INTEGER PRIMARY KEY, id TEXT UNIQUE, title TEXT,
///            duration REAL, station_zh TEXT, station_en TEXT, category TEXT)
///     cue(n INTEGER, a REAL, b REAL, src TEXT, zh TEXT, speaker TEXT)
///     索引 cue_n_a(n, a)
///   警用去重（二期预留，本类已兼容读取）：
///     tracks(n INTEGER PRIMARY KEY, duration REAL, canon_id INTEGER)
///     cue(canon_id INTEGER, a REAL, b REAL, src TEXT, zh TEXT, speaker TEXT)
///     索引 cue_canon_a(canon_id, a)
///   运行时用 pragma_table_info('tracks') 查 canon_id 列自动区分，
///   与上游 SubtitleRepository.kt 一致。
///
/// 查询模式照上游：启动全量载入 durations（喂引擎 setTrackDurations），
/// 锁定后按轨号整轨载入 cue 并缓存单轨，活跃行二分定位
/// （最后一个 a <= pos 且 pos < b）。
final class SubtitleStore {
    let library: LibraryKind
    /// 是否警用 canon_id schema（二期）。
    private(set) var isCanonSchema = false
    /// cue 表是否有 speaker 列（pragma 探测，缺列降级查询）。
    private var cueHasSpeaker = true
    private var cueFailureLogged = false

    private var db: OpaquePointer?
    private let lock = NSLock()
    /// 单轨 cue 缓存（与上游一致；换轨即失效）。
    private var cachedTrackN: Int?
    private var cachedLines: [SubtitleLine] = []

    /// SQLITE_TRANSIENT：让 SQLite 拷贝绑定字符串。
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(databaseURL: URL, library: LibraryKind) throws {
        self.library = library
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            throw SubtitleStoreError.databaseNotFound(databaseURL.path)
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            if let handle {
                sqlite3_close(handle)
            }
            throw SubtitleStoreError.openFailed(message)
        }
        db = handle
        isCanonSchema = detectCanonSchema()
        cueHasSpeaker = detectCueSpeakerColumn()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    // MARK: - durations（喂引擎）

    /// 全量载入轨时长：返回 1-based 数组，durations[n] = 第 n 轨时长（秒），
    /// durations[0] 占位 0，长度 maxN + 1。直接喂
    /// VSFingerprintIndex.setTrackDurations。
    /// 上游对 maxN > 5000 的库写 durations.cache.bin 缓存加速；
    /// npc 35,485 轨全表扫描也只是万行级，一期先直查，真机慢再加缓存。
    func loadTrackDurations() -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [0] }
        // 先取 max(n) 直接填 1-based 数组：警用库 112.8 万轨，
        // 旧实现先攒 [(n,duration)] 元组数组再回填，多一轮大分配。
        var maxStatement: OpaquePointer?
        guard sqlite3_prepare_v2(
                db, "SELECT COALESCE(MAX(n), 0) FROM tracks;",
                -1, &maxStatement, nil) == SQLITE_OK,
              let maxStatement else {
            return [0]
        }
        var maxN = 0
        if sqlite3_step(maxStatement) == SQLITE_ROW {
            maxN = Int(sqlite3_column_int64(maxStatement, 0))
        }
        sqlite3_finalize(maxStatement)
        guard maxN > 0 else { return [0] }
        var durations = [Double](repeating: 0, count: maxN + 1)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT n, duration FROM tracks;", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            return [0]
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let n = Int(sqlite3_column_int64(statement, 0))
            guard n > 0, n <= maxN else { continue }
            durations[n] = sqlite3_column_type(statement, 1) == SQLITE_NULL
                ? 0
                : sqlite3_column_double(statement, 1)
        }
        return durations
    }

    // MARK: - 轨信息与字幕行

    /// 查 tracks 一行（电台名/标题/时长补齐用）。
    func trackInfo(trackN: Int) -> ContentInfo? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        // 警用 schema 只有 n/duration/canon_id、没有 title 列：
        // 经 canon_id JOIN 首条 cue，用原文作标题。旧实现 title=nil，
        // UI 内容行与日志「内容=-」全空（2026-12-21 真机日志）。
        // 实测 police_pack：1128302 轨全部有 cue、src/zh 均非空，
        // 如轨 324821→canon 324821、1102333→1098540、609086→609086。
        let sql = isCanonSchema
            ? """
              SELECT t.n, t.duration, c.src, c.zh FROM tracks t
              LEFT JOIN cue c ON c.canon_id = t.canon_id
              WHERE t.n = ? ORDER BY c.a ASC LIMIT 1;
              """
            : """
              SELECT n, id, title, duration, station_zh, station_en, category
              FROM tracks WHERE n = ? LIMIT 1;
              """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(trackN))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        if isCanonSchema {
            return ContentInfo(
                contentID: contentID(forTrackN: trackN),
                library: library,
                trackN: trackN,
                trackID: nil,
                stationName: nil,
                stationNameEN: nil,
                stationNameZH: nil,
                title: nonEmpty(columnText(statement, 2))
                    ?? nonEmpty(columnText(statement, 3)),
                category: "police",
                durationSeconds: nullableDouble(statement, 1)
            )
        }
        // 实测（2026-12-20 base_packs）：radio 的 station_zh 4959/5056 为空字符串
        // （非 NULL），news 类 station_en 亦为空。空字符串必须当缺失处理，
        // 否则 stationName 为 ""，UI 显示空白电台名。
        let stationZH = nonEmpty(columnText(statement, 4))
        let stationEN = nonEmpty(columnText(statement, 5))
        return ContentInfo(
            contentID: contentID(forTrackN: trackN),
            library: library,
            trackN: trackN,
            trackID: nonEmpty(columnText(statement, 1)),
            // radio 库 station_zh 覆盖率低（97/5056），缺失时查译名表补中文；
            // music（艺人名）/npc（场景标记）不走译名表，保持原逻辑。
            stationName: library == .radio
                ? StationNames.displayName(english: stationEN, chinese: stationZH)
                : stationZH ?? stationEN,
            stationNameEN: stationEN,
            stationNameZH: stationZH,
            title: nonEmpty(columnText(statement, 2)),
            category: nonEmpty(columnText(statement, 6)),
            durationSeconds: nullableDouble(statement, 3)
        )
    }

    /// 整轨 cue（按 a 升序），单轨缓存。锁定后 UI 滚动预览用。
    func cues(trackN: Int) -> [SubtitleLine] {
        lock.lock()
        defer { lock.unlock() }
        if cachedTrackN == trackN {
            return cachedLines
        }
        let lines = queryCues(trackN: trackN)
        cachedTrackN = trackN
        cachedLines = lines
        return lines
    }

    /// offset 秒处正在显示的字幕行：二分找最后一个 a <= offset，
    /// 且 offset < b 才算活跃（与上游一致）；落在行间空隙返回 nil，
    /// UI 决定是否保留上一行不闪空。
    func line(trackN: Int, at offsetSeconds: Double) -> SubtitleLine? {
        let lines = cues(trackN: trackN)
        guard let index = lastLineIndex(in: lines, atOrBefore: offsetSeconds) else {
            return nil
        }
        let candidate = lines[index]
        return offsetSeconds < candidate.endSeconds ? candidate : nil
    }

    /// offset 前后窗口内的字幕行（上一行/当前行/下一行预览用）。
    func lines(trackN: Int, around offsetSeconds: Double, windowSeconds: Double = 30) -> [SubtitleLine] {
        // 二分切片而非整轨 filter：每 step（250ms）在主线程调用，
        // 长轨 cue 数百行时旧实现每步全表扫一遍。
        let all = cues(trackN: trackN)
        guard !all.isEmpty else { return [] }
        let start = lastLineIndex(
            in: all, atOrBefore: offsetSeconds - windowSeconds) ?? 0
        var end = start
        while end < all.count,
              all[end].startSeconds <= offsetSeconds + windowSeconds {
            end += 1
        }
        return Array(all[start..<end]).filter {
            $0.endSeconds >= offsetSeconds - windowSeconds
        }
    }

    func contentID(forTrackN trackN: Int) -> String {
        "\(library.rawValue):\(trackN)"
    }

    // MARK: - 歌曲 -> 电台映射（V4）

    /// slug -> 候选电台英文名（按 DJ 介绍片段数降序），懒构建后缓存。
    private var cachedSongStations: [String: [String]]?

    /// 歌曲所属电台候选（仅 radio 库有数据）。
    ///
    /// 原理：music 库 tracks 无电台信息，但 radio 库 speech 类
    /// （DJ 介绍歌曲的串场片段）标题格式为「电台名 · 歌名slug · hash」，
    /// 如 "Back Country Radio · stop_the_world_and_let_me_off · xxxxxxxx"。
    /// 以歌名 slug 关联两库即可知道每首歌在哪个电台播。
    /// 实测 base_packs（798 首）：618 首可映射，仅 4 个 slug 跨两台
    /// （baby/candy/forever_more/dance_with_me，调用方结合上一电台消歧）；
    /// 其余 180 首包内无 DJ 介绍片段。未映射不等于沿用旧台——
    /// 调用方在切歌时清旧台（见 SubtitleViewModel），宁可未识别不报错台。
    func stations(forSongTitle title: String) -> [String] {
        guard library == .radio else { return [] }
        let slug = Self.songSlug(title)
        guard !slug.isEmpty else { return [] }
        if let mapped = songStationMap()[slug] { return mapped }
        // 0.1.25：静态映射兜底 816/827（先于旧兜底、次于运行时 DJ speech 证据）。
        // 未决 8 首留空不猜，View 层会直接清台不沿用上一台。
        if let staticStation = StaticStationMapping.station(forSlug: slug) {
            return [staticStation]
        }
        // 静态兜底（0.1.14）：官方曲目表里明确归属、但包内没有对应 DJ
        // 介绍片段的歌曲（真机反馈 3 首切歌后显示未识别电台）。
        if let fallback = Self.fallbackSongStations[slug] { return fallback }
        // 180 首中 2 首标题自带电台前缀（symphonyfm_…），
        // DJ slug 无对应片段，按前缀归 Symphony FM。
        if slug.hasPrefix("symphonyfm_") || slug.hasPrefix("symphony_fm_") {
            return ["Symphony FM"]
        }
        return []
    }

    /// 静态歌曲→电台兜底（仅在 songStationMap() 无记录时生效；键为
    /// `songSlug()` 结果，电台名为资源包 station_en 原名）。
    /// 来源：GTA Wiki / 官方曲目表（2026-12-21 核对）。
    private static let fallbackSongStations: [String: [String]] = [
        // Stockyard FM（大围栏 FM）：Overmono《Good Lies》、
        // Justice & Tame Impala《One Night / All Night》。
        "good_lies": ["Stockyard FM"],
        "one_night": ["Stockyard FM"],
        "one_night_all_night": ["Stockyard FM"],
        // Vice City FM（罪恶城 FM）：Curiosity Killed the Cat《Name and Number》。
        "name_and_number": ["Vice City FM"],
        // 0.1.16 真机日志补（包内无对应 DJ 介绍片段）：
        // Radio On-U：Horace Andy《Skylarking》（音轨 519，识别时挂未知台）；
        "skylarking": ["Radio On-U"],
        // Gloriana Blues Radio：Lightnin' Slim《Hoodoo Blues》；
        "hoodoo_blues": ["Gloriana Blues Radio"],
        // Kaleidoscope FM：George Lam 林子祥《敢爱敢做》（Gan Ai Gan Zuo），
        // 包内歌名为中文「敢爱敢做 — GEORGE LAM」，两种 slug 都收。
        "敢爱敢做": ["Kaleidoscope FM"],
        "gan_ai_gan_zuo": ["Kaleidoscope FM"],
        // 0.1.19 真机日志补：Radio On-U 两首未映射导致电台闪烁未知。
        "frontline_dub": ["Radio On-U"],
        "caught_you_in_a_lie": ["Radio On-U"],
        // 0.1.24：交响乐 FM 纯音乐（轨 114）标题无 symphonyfm_ 前缀也无 DJ
        // 串场 slug，官方曲目表明确归属 Symphony FM（Rio 核查）。
        "mozart_sinfonia_concertante": ["Symphony FM"],
    ]

    /// 0.1.25：是否算「可读歌词」cue——排除「纯音乐，请欣赏」占位与整句方括号
    /// 非歌词标注（如 [wordless vocals]/[无词人声]/[Chorus fragment: …]），
    /// 供聆听态标记判断整轨无歌词（纯音乐/无词人声）与前奏倒计时。
    static func isLyricCue(_ line: SubtitleLine) -> Bool {
        let zh = line.textZH.trimmingCharacters(in: .whitespacesAndNewlines)
        let en = line.textEN.trimmingCharacters(in: .whitespacesAndNewlines)
        if zh == "纯音乐，请欣赏" { return false }
        func bracketed(_ text: String) -> Bool {
            (text.hasPrefix("[") && text.hasSuffix("]"))
                || (text.hasPrefix("［") && text.hasSuffix("］"))
        }
        if !zh.isEmpty { return !bracketed(zh) }
        if !en.isEmpty { return !bracketed(en) }
        return false
    }

    /// 0.1.25：该歌名是否属于静态映射表明确留空的未决 8 首（不沿用上一台）。
    static func isUnresolvedStationSong(_ title: String) -> Bool {
        let slug = songSlug(title)
        return !slug.isEmpty && StaticStationMapping.unresolvedSlugs.contains(slug)
    }

    /// 后台预热歌曲→电台映射：首次构建要扫 radio speech 3417 行，
    /// 不能落在识别中主线程的首个 music step 上。
    func prewarmSongStationMap() {
        guard library == .radio else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.songStationMap()
        }
    }

    /// 歌名 slug 化：去音标、小写、撇号删除、非字母数字转下划线。
    /// music 标题格式「歌名 — 歌手」，只取歌名部分。
    static func songSlug(_ title: String) -> String {
        var song = title
        if let range = song.range(of: " — ", options: .backwards) {
            song = String(song[..<range.lowerBound])
        }
        let folded = song.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US"))
        var slug = ""
        var lastWasUnderscore = true
        for scalar in folded.unicodeScalars {
            if scalar == "'" || scalar == "\u{2019}" {
                continue
            }
            if CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
                lastWasUnderscore = false
            } else if !lastWasUnderscore {
                slug.append("_")
                lastWasUnderscore = true
            }
        }
        return slug.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    private func songStationMap() -> [String: [String]] {
        lock.lock()
        defer { lock.unlock() }
        if let cachedSongStations { return cachedSongStations }
        var counts: [String: [String: Int]] = [:]
        if let db {
            var statement: OpaquePointer?
            let sql = """
                SELECT title, station_en FROM tracks
                WHERE category = 'speech' AND station_en != '';
                """
            if sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
               let statement {
                defer { sqlite3_finalize(statement) }
                while sqlite3_step(statement) == SQLITE_ROW {
                    guard let title = columnText(statement, 0),
                          let station = nonEmpty(columnText(statement, 1)) else {
                        continue
                    }
                    // 「电台名 · slug · hash」取中间段；intro/speech/outro
                    // 等通用串场 slug 不是歌名，跳过避免误映射。
                    let parts = title.components(separatedBy: " · ")
                    guard parts.count == 3 else { continue }
                    let slug = parts[1]
                    guard !["intro", "speech", "outro", "to_ads", "to_news"]
                        .contains(slug) else { continue }
                    counts[slug, default: [:]][station, default: 0] += 1
                }
            }
        }
        let map = counts.mapValues { stations in
            stations.sorted { $0.value > $1.value }.map(\.key)
        }
        cachedSongStations = map
        return map
    }

    // MARK: - 内部

    private func detectCueSpeakerColumn() -> Bool {
        guard let db else { return false }
        var statement: OpaquePointer?
        let sql = "SELECT COUNT(*) FROM pragma_table_info('cue') WHERE name = 'speaker';"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            logCueFailure("pragma_table_info('cue') 探测失败")
            return false
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        return sqlite3_column_int64(statement, 0) > 0
    }

    /// cue 查询失败只记一次，避免每步刷日志；带 sqlite3_errmsg。
    private func logCueFailure(_ context: String) {
        guard !cueFailureLogged else { return }
        cueFailureLogged = true
        let detail = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无数据库句柄"
        DiagnosticLog.shared.log("ERROR", "字幕查询失败 库=\(library) \(context)：\(detail)")
    }

    private func detectCanonSchema() -> Bool {
        guard let db else { return false }
        var statement: OpaquePointer?
        let sql = "SELECT COUNT(*) FROM pragma_table_info('tracks') WHERE name = 'canon_id';"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        return sqlite3_column_int64(statement, 0) > 0
    }

    /// 调用方须持 lock。
    private func queryCues(trackN: Int) -> [SubtitleLine] {
        guard let db else { return [] }
        // 警用：先由 tracks.n 解析 canon_id，再按 canon_id 查 cue（二期）。
        let speakerColumn = cueHasSpeaker ? "speaker" : "NULL AS speaker"
        let sql: String
        var bindValue = Int64(trackN)
        if isCanonSchema {
            guard let canonID = canonID(forTrackN: trackN) else { return [] }
            bindValue = canonID
            sql = "SELECT a, b, src, zh, \(speakerColumn) FROM cue WHERE canon_id = ? ORDER BY a ASC;"
        } else {
            sql = "SELECT a, b, src, zh, \(speakerColumn) FROM cue WHERE n = ? ORDER BY a ASC;"
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            logCueFailure("cue prepare 失败 track=\(trackN)")
            return []
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, bindValue)

        var results: [SubtitleLine] = []
        var ordinal: Int64 = 0
        var stepResult: Int32 = SQLITE_ROW
        while true {
            stepResult = sqlite3_step(statement)
            guard stepResult == SQLITE_ROW else { break }
            results.append(SubtitleLine(
                id: (Int64(trackN) << 32) | ordinal,
                contentID: contentID(forTrackN: trackN),
                library: library,
                trackN: trackN,
                startSeconds: sqlite3_column_double(statement, 0),
                endSeconds: sqlite3_column_double(statement, 1),
                textEN: columnText(statement, 2) ?? "",
                textZH: columnText(statement, 3) ?? "",
                // 实测 base_packs 三库 cue.speaker 全为 NULL（147703 行），
                // 说话人显示靠未来资源包/警用包填充；空字符串同样当缺失。
                speaker: nonEmpty(columnText(statement, 4))
            ))
            ordinal += 1
        }
        if stepResult != SQLITE_DONE {
            logCueFailure("cue step 失败 track=\(trackN) rc=\(stepResult)")
        }
        return results
    }

    /// 调用方须持 lock。二期警用 schema 用。
    private func canonID(forTrackN trackN: Int) -> Int64? {
        guard let db else { return nil }
        var statement: OpaquePointer?
        let sql = "SELECT canon_id FROM tracks WHERE n = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(trackN))
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_int64(statement, 0)
    }

    /// 二分：最后一个 startSeconds <= offset 的下标。
    private func lastLineIndex(in lines: [SubtitleLine], atOrBefore offsetSeconds: Double) -> Int? {
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].startSeconds <= offsetSeconds {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low > 0 ? low - 1 : nil
    }

    private func nullableDouble(_ statement: OpaquePointer, _ index: Int32) -> Double? {
        sqlite3_column_type(statement, index) == SQLITE_NULL
            ? nil
            : sqlite3_column_double(statement, index)
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        return value
    }

    private func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, index) else { return nil }
        let byteCount = Int(sqlite3_column_bytes(statement, index))
        let buffer = UnsafeBufferPointer(start: pointer, count: byteCount)
        return String(decoding: buffer, as: UTF8.self)
    }
}
