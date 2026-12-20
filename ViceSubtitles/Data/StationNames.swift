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
        // MARK: 已有 station_zh（兜底，与资源包一致）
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
        "vice city true stories": "罪恶城真实故事",
        // MARK: 本表补齐（station_zh 为空的 24 个）
        "afrobank fm": "非洲节拍 FM",
        "back country radio": "乡野电台",
        "circoloco records radio": "Circoloco 唱片电台",
        "cocoteo fm": "可可特奥 FM",
        "dirty south classics": "南方嘻哈经典",
        "emotion 98.3": "情感 98.3",
        "flash fm": "闪电 FM",
        "gloriana blues radio": "格洛里亚纳蓝调电台",
        "honey fm": "蜂蜜 FM",
        "kaleidoscope fm": "万花筒 FM",
        "leonida jazz radio": "莱奥尼达爵士电台",
        "radio la ola": "海浪电台",
        "radio on-u": "On-U 电台",
        "stockyard fm": "牛栏 FM",
        "symphony fm": "交响 FM",
        "the chamber 106.6": "密室 106.6",
        "the sniper of la perle": "拉佩尔狙击手",
        "the vault radio": "金库电台",
        "the wipe talk radio": "怀普谈话电台",
        "v-rock": "V-摇滚",
        "vice city fm": "罪恶城 FM",
        "vice city rap radio": "罪恶城说唱电台",
        "wktt talk radio": "WKTT 谈话电台",
        "worldwide fm": "全球 FM",
        // 别名（游戏内短名/变体，真机反馈补齐）
        "the wipe": "怀普谈话电台",
        "wktt": "WKTT 谈话电台",
        "vcrr": "罪恶城说唱电台",
        "circoloco": "Circoloco 唱片电台",
        "the chamber": "密室 106.6",
        "emotion": "情感 98.3",
    ]
}
