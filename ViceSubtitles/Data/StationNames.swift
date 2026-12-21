import Foundation

/// 电台中文译名映射（仅 radio 库）。
///
/// 实测（2026-12-20 base_packs radio/subtitles.sqlite）：5056 轨中
/// station_zh 非空仅 97 轨；distinct station_en 共 36 个（含空字符串
/// 130 轨，news 类），具名电台/节目 35 个，其中 11 个已有 station_zh，
/// 其余 24 个靠本表补齐。music 库的 station_en 是艺人名、npc 库是
/// 场景标记，均不走本表。
///
/// 显示原则：已有 station_zh 优先，其次查本表，格式「中文名（English）」
/// 中文为主、英文为辅；查不到保留英文原名。译名以通行/意译为主：
/// 罪恶城、莱奥尼达等 GTA 地名用通行译法，品牌型台名（Circoloco、
/// On-U、WKTT）保留品牌词意译或音译其余部分。
///
/// 扩展方式：往 `table` 里加一行即可，键为小写英文名（查找时自动
/// 忽略大小写、首尾空白和弯引号差异）。表中同时收录已有 station_zh
/// 的 11 个，作资源包中文名缺失时的兜底。
enum StationNames {

    /// 电台显示名：station_zh 优先，其次译名表，均无则英文原名。
    /// english/chinese 均为空（news 类）时返回 nil。
    static func displayName(english: String?, chinese: String?) -> String? {
        let en = english?.trimmingCharacters(in: .whitespacesAndNewlines)
        let zh = chinese?.trimmingCharacters(in: .whitespacesAndNewlines)
        let enValue = (en?.isEmpty == false) ? en : nil
        let zhValue = (zh?.isEmpty == false) ? zh : nil
        if let enValue, let official = lookup(enValue) {
            return "\(official)（\(enValue)）"
        }
        if let zhValue {
            // 已有中文名优先；带英文原名作辅助（相同则不重复）。
            if let enValue, enValue != zhValue {
                return "\(zhValue)（\(enValue)）"
            }
            return zhValue
        }
        guard let enValue else { return nil }
        if let translated = lookup(enValue) {
            return "\(translated)（\(enValue)）"
        }
        return enValue
    }

    /// 引擎直接返回的原始电台名（无 station_zh 陪衬时）走译名表；
    /// 已含中文（已格式化/Mock 演示名）原样返回，避免二次拼接。
    static func displayName(forRawName raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsHan(trimmed) else { return raw }
        if let zh = lookup(trimmed) {
            return "\(zh)（\(trimmed)）"
        }
        return trimmed
    }

    /// 仅中文译名（无映射返回 nil），供中文为主、英文为辅的排版使用。
    static func chineseName(for english: String) -> String? {
        lookup(english.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 中英拆分（V4 两行排版：中文一行、英文下一行居中）。
    /// 译名表（游戏官方中文名）优先于资源包 station_zh——包内译名
    /// 与游戏内显示不一致时以官方为准（如 Radio On-U=皆您电台）。
    static func splitName(english: String?, chinese: String?) -> (zh: String?, en: String?) {
        let en = english?.trimmingCharacters(in: .whitespacesAndNewlines)
        let enValue = (en?.isEmpty == false) ? en : nil
        // 已含中文（Mock 演示名等）直接作中文行。
        if let enValue, containsHan(enValue) {
            return (enValue, nil)
        }
        if let enValue, let official = lookup(enValue) {
            return (official, enValue)
        }
        let zh = chinese?.trimmingCharacters(in: .whitespacesAndNewlines)
        let zhValue = (zh?.isEmpty == false) ? zh : nil
        return (zhValue, enValue)
    }

    /// 可筛选频道（英文原名，筛选 Picker 用）：主电台在前、节目/播客在后。
    static let filterableStations: [String] = [
        "Vice City FM", "Flash FM", "Emotion 98.3", "V-Rock",
        "Vice City Rap Radio", "Circoloco Records Radio", "Radio La Ola",
        "Radio On-U", "Back Country Radio", "The Chamber 106.6",
        "The Vault Radio", "Honey FM", "Stockyard FM", "AfroBank FM",
        "Cocoteo FM", "Dirty South Classics", "Gloriana Blues Radio",
        "Kaleidoscope FM", "Leonida Jazz Radio", "Symphony FM",
        "Worldwide FM", "The Wipe Talk Radio", "WKTT Talk Radio",
        "El Otro Lado", "Final Act", "Hit the Bricks", "Liquid City",
        "Ask Dr. Nita", "Drunk Kings", "She Got Assets",
        "The Richard Bastion Show", "The Safe Trap",
        "The Sniper of La Perle", "Vice City True Stories",
        "Fuck, Marry, Murder",
    ]

    /// 筛选比较用规范化（与译名表查找同规则）。
    static func normalizedKey(_ english: String) -> String { normalize(english) }

    // MARK: - 节目 → 所属电台（0.1.11 节目名拼电台名）

    /// 台内节目 → 所属电台（英文原名）。依据：DesignSystem 台标映射中
    /// 这些节目共用所属电台台标（卸妆/WKTT），且资源包 station_en
    /// 以节目名为准。显示时拼为「卸妆 · 婀娜多“资”」。
    private static let programParents: [String: String] = [
        "ask dr. nita": "The Wipe Talk Radio",
        "el otro lado": "The Wipe Talk Radio",
        "she got assets": "The Wipe Talk Radio",
        "hit the bricks": "WKTT Talk Radio",
        "the richard bastion show": "WKTT Talk Radio",
    ]

    /// 点播节目（自带整幅图、无所属电台证据）：只显示节目名 + 节目标签，
    /// 不臆造所属电台。拿到游戏内节目归属后再往 programParents 补。
    private static let standaloneShows: Set<String> = [
        "drunk kings", "final act", "fuck, marry, murder",
        "liquid city", "the safe trap", "the sniper of la perle",
        "vice city true stories",
    ]

    /// 节目所属电台英文名；非台内节目返回 nil。
    static func parentStation(forProgram english: String) -> String? {
        programParents[normalize(english)]
    }

    /// 是否点播节目（独立节目，无所属电台）。
    static func isStandaloneShow(_ english: String) -> Bool {
        standaloneShows.contains(normalize(english))
    }

    /// 电台/节目显示名拼接：台内节目拼所属电台（中英各一行同规则），
    /// 普通电台与点播节目原样返回拆分结果。
    /// 例：She Got Assets → (卸妆 · 婀娜多“资”, The Wipe Talk Radio · She Got Assets)。
    static func displaySplit(english: String?, chinese: String?)
        -> (zh: String?, en: String?) {
        let split = splitName(english: english, chinese: chinese)
        guard let en = english?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parentEN = parentStation(forProgram: en) else {
            return split
        }
        let parentZH = chineseName(for: parentEN) ?? parentEN
        let programZH = split.zh ?? en
        return ("\(parentZH) · \(programZH)", "\(parentEN) · \(en)")
    }

    private static func lookup(_ english: String) -> String? {
        table[normalize(english)]
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsHan(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    private static let table: [String: String] = [
        // MARK: 游戏官方中文名（2026-12-20 按游戏内显示逐个核对）
        "afrobank fm": "非洲乐行 FM",
        "back country radio": "乡村民谣电台",
        "circoloco records radio": "Circoloco Records 电台",
        "cocoteo fm": "高傲 FM",
        "dirty south classics": "脏南经典",
        "emotion 98.3": "情感 98.3",
        "flash fm": "闪电电台",
        "gloriana blues radio": "葛洛丽亚纳蓝调电台",
        "honey fm": "大宝贝 FM",
        "kaleidoscope fm": "万花筒 FM",
        "leonida jazz radio": "雷奥奈达爵士电台",
        "radio la ola": "热浪电台",
        "radio on-u": "皆您电台",
        "stockyard fm": "大围栏 FM",
        "symphony fm": "交响乐 FM",
        "the chamber 106.6": "步室 106.6",
        "the vault radio": "藏金窟电台",
        "v-rock": "V 摇滚",
        "vice city fm": "罪恶城 FM",
        "vice city rap radio": "VCRR",
        "worldwide fm": "全球 FM",
        "the wipe talk radio": "卸妆",
        "wktt talk radio": "洞若观火",
        // MARK: 节目/播客（与资源包 station_zh 一致，作兜底）
        "ask dr. nita": "妮塔医生问诊",
        "drunk kings": "国王饮酒游戏",
        "el otro lado": "彼岸",
        "final act": "终结之篇",
        "fuck, marry, murder": "操、婚、杀",
        "hit the bricks": "铁砖秀",
        "liquid city": "“滑溜”视界",
        "she got assets": "婀娜多“资”",
        "the richard bastion show": "理查德·巴斯汀秀",
        "the safe trap": "安全陷阱",
        "the sniper of la perle": "拉佩尔狙击手",
        "vice city true stories": "罪恶城真实故事",
        // 别名（游戏内短名/变体，真机反馈补齐）
        "the wipe": "卸妆",
        "wktt": "洞若观火",
        "vcrr": "VCRR",
        "circoloco": "Circoloco Records 电台",
        "the chamber": "步室 106.6",
        "emotion": "情感 98.3",
    ]
}
