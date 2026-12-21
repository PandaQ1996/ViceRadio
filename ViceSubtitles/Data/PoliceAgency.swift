import Foundation

/// 警察对讲地点 → 执法机构映射（0.1.17 起接入 Muse 词表 v3.1）。
///
/// 数据源：`mapping-v31.json`（2026-12-21，基于翻译库 v1.2.0；
/// gtadb/gtageolib a2e0c8e7，数据 CC BY 4.0 gtadb.org and all contributors），
/// 编译进 `PoliceAgencyTable.swift`（1332 条生效词条；v3.1 原始 1343 条中
/// 禁用非 explicit 的 review_flag 10 条——conflict / needs-dual-evidence，
/// 以及 1 条图产物 "Bar and Restaurant"；Courthouse、Downtown North 两条
/// generic-name-check 已由 Muse 复核放行）。
///
/// 运行时规则（对应 Muse report-v3 与 16:04 七条意见）：
/// 1. 英文 src 优先：英文命中即定案，中文 zh-place 仅在英文无命中时兜底；
/// 2. token 化 + 首 token 词典索引 + 最长匹配，每 cue 只算一次（ViewModel 缓存）；
/// 3. 英文归一化：小写、非字母数字转空格；街道后缀/方位/St/Saint/Mt/Ft 统一；
/// 4. 优先级：explicit(0) > combo/intersection(1) > place-seed(2) > street/poi(3)
///    > cooccurrence(4)；同级取命中最长词串、再取 weight 高；
/// 5. 显式机构词（priority 0）优先于任何地名；同句出现多个机构的地名冲突时
///    不判（保持粘性），只有显式机构词能打破；
/// 6. 单 token 非显式词必须落在定位框架里（前 3 词内有 at/in/on/near/... 介词），
///    裸出现不算，避免人名/普通词误命中；
/// 7. All-units 通用广播模板（"All units ..." / "All available units ..."）不参与
///    判定：Muse 语料核查这类模板跨机构复用，不指向辖区。
///
/// 警徽图为 GTA Wiki 游戏内图，存 Resources/StationLogos/，
/// 与电台 logo 同规格（512 透明底）。
struct PoliceAgency: Equatable {
    /// StationLogos 里的警徽文件名（不含 .png）。
    let logoAsset: String
    let nameZH: String
    let nameEN: String

    static let viceCity = PoliceAgency(
        logoAsset: "vice-city-police",
        nameZH: "罪恶城警局", nameEN: "Vice City Police Department")

    /// 全部 19 个机构（v3 词表里 20 个机构名：安柏西亚警局(凯利县) 与
    /// 安柏西亚警局共用同一警徽，映射到同一项）。静态表按 logoAsset 索引。
    static let all: [PoliceAgency] = [
        viceCity,
        PoliceAgency(logoAsset: "vice-beach-police",
                     nameZH: "罪恶海滩警局", nameEN: "Vice Beach Police Department"),
        PoliceAgency(logoAsset: "vice-dale-police",
                     nameZH: "罪恶戴尔警局", nameEN: "Vice-Dale Police Department"),
        PoliceAgency(logoAsset: "hamlet-police",
                     nameZH: "哈姆雷特警局", nameEN: "Hamlet City Police Department"),
        PoliceAgency(logoAsset: "belville-police",
                     nameZH: "贝尔维尔警局", nameEN: "Belville Police Department"),
        PoliceAgency(logoAsset: "capri-police",
                     nameZH: "卡普里警局", nameEN: "Capri Police Department"),
        PoliceAgency(logoAsset: "key-lento-police",
                     nameZH: "伦托礁警局", nameEN: "Key Lento Police Department"),
        PoliceAgency(logoAsset: "watson-bay-police",
                     nameZH: "沃森湾警局", nameEN: "Watson Bay Police Department"),
        PoliceAgency(logoAsset: "port-gellhorn-police",
                     nameZH: "盖尔霍恩港警局", nameEN: "Port Gellhorn Police Department"),
        PoliceAgency(logoAsset: "ambrosia-police",
                     nameZH: "安柏西亚警局", nameEN: "Ambrosia Police Department"),
        PoliceAgency(logoAsset: "waning-sands-police",
                     nameZH: "残月沙滩警局", nameEN: "Waning Sands Police Department"),
        PoliceAgency(logoAsset: "leonard-county-sheriff",
                     nameZH: "伦纳德县警长办公室", nameEN: "Leonard County Sheriff"),
        PoliceAgency(logoAsset: "mariana-county-sheriff",
                     nameZH: "玛丽安娜县警长办公室", nameEN: "Mariana County Sheriff"),
        PoliceAgency(logoAsset: "lummox-county-sheriff",
                     nameZH: "拉莫克斯县警长办公室", nameEN: "Lummox County Sheriff"),
        PoliceAgency(logoAsset: "leonida-highway-patrol",
                     nameZH: "雷奥奈达州警", nameEN: "Leonida Highway Patrol"),
        PoliceAgency(logoAsset: "leonida-corrections",
                     nameZH: "雷奥奈达惩教署", nameEN: "Leonida Department of Corrections"),
        PoliceAgency(logoAsset: "national-coast-guard",
                     nameZH: "国家海岸警卫队", nameEN: "National Coast Guard"),
        PoliceAgency(logoAsset: "fib",
                     nameZH: "联邦调查局", nameEN: "FIB"),
        PoliceAgency(logoAsset: "noose",
                     nameZH: "国家安全执法办公室", nameEN: "NOOSE"),
    ]

    /// 命中结果（供诊断日志记录命中词条）。
    struct Hit: Equatable {
        let agency: PoliceAgency
        let term: String
        let type: String
        let priority: Int
    }

    /// 在一行字幕（英+中）里找地点关键词，命中返回对应机构（兼容旧接口）。
    static func match(textEN: String, textZH: String) -> PoliceAgency? {
        matchDetail(textEN: textEN, textZH: textZH)?.agency
    }

    /// 返回命中详情（含命中词/类型/优先级），未命中或冲突返回 nil。
    static func matchDetail(textEN: String, textZH: String) -> Hit? {
        PoliceAgencyMatcher.shared.match(textEN: textEN, textZH: textZH)
    }
}

// MARK: - 运行时匹配器（token 化 + 首 token 词典索引 + 最长匹配）

private final class PoliceAgencyMatcher {
    static let shared = PoliceAgencyMatcher()

    private struct Entry {
        let tokens: [String]
        let priority: Int
        let weight: Double
        let agency: PoliceAgency
        let typeCode: String
        let needsLocative: Bool
    }

    private struct ZHEntry {
        let term: String
        let agency: PoliceAgency
        let priority: Int
    }

    private let index: [String: [Entry]]
    private let zhEntries: [ZHEntry]

    /// 归一化 token 映射：街道后缀、方位缩写、St/Saint、Mt/Mount、Ft/Fort。
    /// 与 gen_police_table.py 的 canon() 一一对应（两侧同一套映射）。
    private static let tokenMap: [String: String] = [
        "st": "street", "saint": "street",
        "ave": "avenue", "av": "avenue",
        "blvd": "boulevard", "dr": "drive", "rd": "road",
        "ln": "lane", "ct": "court", "cir": "circle", "pl": "place",
        "pkwy": "parkway", "hwy": "highway", "ter": "terrace",
        "trl": "trail", "sq": "square", "cswy": "causeway", "expy": "expressway",
        "n": "north", "s": "south", "e": "east", "w": "west",
        "ne": "northeast", "nw": "northwest",
        "se": "southeast", "sw": "southwest",
        "mt": "mount", "ft": "fort",
    ]

    private static let locativePrepositions: Set<String> = [
        "at", "in", "on", "near", "to", "from", "around", "past", "outside",
        "inside", "behind", "beside", "off", "along", "onto", "toward",
        "towards", "via", "across", "beyond", "by", "under", "over",
        "between", "into", "within",
    ]

    private static let typeNames: [String: String] = [
        "e": "explicit", "c": "combo", "i": "intersection", "s": "place-seed",
        "p": "poi", "t": "street", "o": "cooccurrence", "m": "manual", "z": "zh-place",
    ]

    private init() {
        var byLogo: [String: PoliceAgency] = [:]
        for agency in PoliceAgency.all { byLogo[agency.logoAsset] = agency }
        var idx: [String: [Entry]] = [:]
        var zhs: [ZHEntry] = []
        for line in PoliceAgencyTable.rawTable.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 4, omittingEmptySubsequences: false)
            guard parts.count == 5,
                  let priority = Int(parts[0]),
                  let weight = Double(parts[2]),
                  let agency = byLogo[String(parts[1])] else { continue }
            let code = String(parts[3])
            let phrase = String(parts[4]).trimmingCharacters(in: .whitespaces)
            guard !phrase.isEmpty else { continue }
            if code == "z" {
                zhs.append(ZHEntry(term: phrase, agency: agency, priority: priority))
                continue
            }
            let tokens = phrase.split(separator: " ").map(String.init)
            guard let first = tokens.first else { continue }
            let entry = Entry(
                tokens: tokens,
                priority: priority,
                weight: weight,
                agency: agency,
                typeCode: code,
                needsLocative: tokens.count == 1 && priority > 0)
            idx[first, default: []].append(entry)
        }
        // 首 token 相同按词串长度降序，长词先试；同长度按优先级/权重。
        for key in idx.keys {
            idx[key]?.sort { a, b in
                if a.tokens.count != b.tokens.count { return a.tokens.count > b.tokens.count }
                if a.priority != b.priority { return a.priority < b.priority }
                return a.weight > b.weight
            }
        }
        zhs.sort { $0.term.count > $1.term.count }
        self.index = idx
        self.zhEntries = zhs
    }

    // MARK: 归一化

    /// 小写、非 ASCII 字母数字转空格、缩写统一。与 gen_police_table.py 的
    /// canon() 完全一致，保证词表与字幕文本两侧对齐。
    private static func canonicalTokens(_ text: String) -> [String] {
        let scalars = Array(text.lowercased().unicodeScalars)
        var tokens: [String] = []
        var current = ""
        current.reserveCapacity(16)
        func flush() {
            guard !current.isEmpty else { return }
            tokens.append(tokenMap[current] ?? current)
            current.removeAll(keepingCapacity: true)
        }
        var i = 0
        while i < scalars.count {
            let v = scalars[i].value
            if v == 39 || v == 8217 {
                // 撇号所有格 's / ’s 整体跳过，避免 "Hank's" 变成 "hank south"。
                if i + 1 < scalars.count, scalars[i + 1].value == 115 {
                    let next = i + 2 < scalars.count ? scalars[i + 2].value : 0
                    let nextIsAlnum = (next >= 97 && next <= 122) || (next >= 48 && next <= 57)
                    if !nextIsAlnum {
                        flush()
                        i += 2
                        continue
                    }
                }
                flush()
            } else if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                current.unicodeScalars.append(scalars[i])
            } else {
                flush()
            }
            i += 1
        }
        flush()
        return tokens
    }

    // MARK: 匹配

    private struct Candidate {
        let agency: PoliceAgency
        let term: String
        let typeCode: String
        let priority: Int
        let weight: Double
        let length: Int
    }

    func match(textEN: String, textZH: String) -> PoliceAgency.Hit? {
        let tokens = Self.canonicalTokens(textEN)
        if !tokens.isEmpty {
            // All-units 通用广播模板不参与机构判定（保持粘性）。
            let isAllUnits = (tokens.count >= 2 && tokens[0] == "all" && tokens[1] == "units")
                || (tokens.count >= 3 && tokens[0] == "all" && tokens[1] == "available" && tokens[2] == "units")
            if isAllUnits { return nil }

            var candidates: [Candidate] = []
            for i in 0..<tokens.count {
                guard let entries = index[tokens[i]] else { continue }
                for entry in entries {
                    let n = entry.tokens.count
                    guard i + n <= tokens.count else { continue }
                    var matched = true
                    for k in 0..<n where tokens[i + k] != entry.tokens[k] {
                        matched = false
                        break
                    }
                    guard matched else { continue }
                    if entry.needsLocative {
                        // 单 token 非显式词：必须落在定位框架里（前 3 词内有介词）。
                        guard i > 0 else { continue }
                        let lower = max(0, i - 3)
                        var framed = false
                        for j in lower..<i where Self.locativePrepositions.contains(tokens[j]) {
                            framed = true
                            break
                        }
                        guard framed else { continue }
                    }
                    candidates.append(Candidate(
                        agency: entry.agency,
                        term: tokens[i..<(i + n)].joined(separator: " "),
                        typeCode: entry.typeCode,
                        priority: entry.priority,
                        weight: entry.weight,
                        length: n))
                }
            }

            if !candidates.isEmpty {
                // 显式机构词优先；多个显式机构冲突则不判。
                let explicit = candidates.filter { $0.priority == 0 }
                let pool: [Candidate]
                if !explicit.isEmpty {
                    let distinct = Set(explicit.map { $0.agency.logoAsset })
                    if distinct.count > 1 { return nil }
                    pool = explicit
                } else {
                    let distinct = Set(candidates.map { $0.agency.logoAsset })
                    // 同句多个机构的地名冲突：不判，保持粘性（testset multi-seed 语义）。
                    if distinct.count > 1 { return nil }
                    pool = candidates
                }
                let best = pool.min { a, b in
                    if a.priority != b.priority { return a.priority < b.priority }
                    if a.length != b.length { return a.length > b.length }
                    return a.weight > b.weight
                }
                if let best {
                    return PoliceAgency.Hit(
                        agency: best.agency,
                        term: best.term,
                        type: Self.typeNames[best.typeCode] ?? best.typeCode,
                        priority: best.priority)
                }
            }
        }

        // 英文无命中：中文 zh-place 兜底（长度≥3、带通名后缀，Muse 已筛）。
        guard !textZH.isEmpty else { return nil }
        var zhHits: [Candidate] = []
        for z in zhEntries where textZH.contains(z.term) {
            zhHits.append(Candidate(
                agency: z.agency, term: z.term, typeCode: "z",
                priority: z.priority, weight: 0.5, length: z.term.count))
        }
        if zhHits.isEmpty { return nil }
        if Set(zhHits.map { $0.agency.logoAsset }).count > 1 { return nil }
        let best = zhHits.max { $0.length < $1.length }!
        return PoliceAgency.Hit(
            agency: best.agency, term: best.term, type: "zh-place", priority: best.priority)
    }
}
