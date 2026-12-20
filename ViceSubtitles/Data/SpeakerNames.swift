import Foundation

/// 说话人中文译名映射。
///
/// 来源与原则：
/// - GTA6 主要人物采用 Rockstar 官网简体中文通行译名（杰森·杜瓦、露西亚·卡米诺斯等）。
/// - 电台主持采用社区通行译法：有中文绰号/意译的用意译（如 El Martillo「铁锤」），
///   本人出演的艺人用通行中文名（如 Bad Bunny「坏痞兔」），其余音译。
/// - 通用角色（新闻主播、调度员等）意译。
/// - 映射不到的保留英文原名，不强行音译，避免误导。
///
/// 扩展方式：往 `table` 里加一行即可，键为小写英文名（查找时自动忽略大小写、
/// 首尾空白和弯引号差异）。
///
/// 实测（2026-12-20 base_packs）：radio/music/npc 三库 cue.speaker
/// 共 147703 行**全为 NULL**，字幕文本内亦无内嵌说话人前缀，
/// npc meta 标注 speaker_roles_internal_only=true。故本映射表
/// （147 条）当前无数据可触发，保留待未来资源包/警用包填充
/// speaker 后自动生效；届时按真实取值在此补齐。
enum SpeakerNames {

    /// 显示名：有译名时「中文名（English）」，无译名时原样返回英文。
    static func displayName(for speaker: String) -> String {
        let trimmed = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return speaker }
        if let zh = lookup(trimmed) {
            return "\(zh)（\(trimmed)）"
        }
        return trimmed
    }

    /// 仅中文译名（无映射返回 nil），供需要中文为主、英文为辅的排版使用。
    static func chineseName(for speaker: String) -> String? {
        lookup(speaker.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func lookup(_ speaker: String) -> String? {
        let key = normalize(speaker)
        if let zh = table[key] { return zh }
        // 「DJ X」形式：先查全名，再查去掉 DJ 前缀的名字并补回 DJ。
        if key.hasPrefix("dj ") {
            let rest = String(key.dropFirst(3))
            if let zh = table[rest] { return "DJ \(zh)" }
        }
        // 全名未命中时尝试只用名（Jason Duval -> Jason），姓氏不单独映射。
        if let first = key.split(separator: " ").first, key.contains(" "),
           let zh = table[String(first)] {
            return zh
        }
        return nil
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let table: [String: String] = [
        // MARK: GTA6 主要人物（官网通行译名）
        "jason": "杰森",
        "jason duval": "杰森·杜瓦",
        "lucia": "露西亚",
        "lucia caminos": "露西亚·卡米诺斯",
        "cal": "卡尔",
        "cal hampton": "卡尔·汉普顿",
        "boobie ike": "波比·艾克",
        "boobie": "波比",
        "dre'quan priest": "德雷奎恩·普里斯特",
        "dre'quan": "德雷奎恩",
        "raul bautista": "拉乌尔·巴蒂斯塔",
        "raul": "拉乌尔",
        "brian heder": "布莱恩·赫德",
        "brian": "布莱恩",
        "lori heder": "洛莉·赫德",
        "lori": "洛莉",
        "bae-luxe": "贝拉克斯",
        "roxy": "柔茜",
        "roxy rashad": "柔茜·拉沙德",
        "real dimez": "美金多姿",
        "wyman": "怀曼",
        "vicki": "维姬",
        "valentina": "瓦伦蒂娜",
        "briana": "布里安娜",
        "brianna": "布里安娜",
        "mandy": "曼迪",
        "sexyy red": "性感小红",
        "dante fresh": "但丁·弗雷什",
        "royce jones": "罗伊斯·琼斯",
        "abe": "亚伯",
        "abraham": "亚伯拉罕",
        "mendez": "门德斯",
        "aldo mendez": "阿尔多·门德斯",
        "captain aldo mendez": "阿尔多·门德斯上尉",
        "giorgio gallo": "乔治·加洛",
        "tomás": "托马斯",
        "tomas": "托马斯",
        "rocco": "罗科",
        "mia caminos": "米娅·卡米诺斯",
        "donnie": "唐尼",
        "dunk": "邓克",
        "billy": "比利",
        "linda": "琳达",
        "andy": "安迪",
        "karim": "卡里姆",
        "andrea": "安德烈娅",
        "felipe": "费利佩",
        "francisco": "弗朗西斯科",
        "stephanie": "斯蒂芬妮",

        // MARK: 电台主持 / DJ（社区通行译法）
        "el martillo": "铁锤",
        "bad bunny": "坏痞兔",
        "la gata": "母猫",
        "rainao": "莱瑙",
        "delta dawne": "三角洲黎明",
        "delta dawn": "三角洲黎明",
        "lana del rey": "拉娜·德雷",
        "morgan wallen": "摩根·沃伦",
        "mud dog mike": "泥狗迈克",
        "burna": "伯纳",
        "burna boy": "伯纳男孩",
        "palmsy": "棕榈仔",
        "dj kerry": "DJ 凯里",
        "kerry": "凯里",
        "dj tom": "DJ 汤姆",
        "tom": "汤姆",
        "big fan brian": "铁杆粉丝布莱恩",
        "trick daddy": "诡计老爹",
        "gucci mane": "古驰梅恩",
        "trina": "特里娜",
        "dj seth": "DJ 塞斯",
        "seth": "塞斯",
        "dj antonio": "DJ 安东尼奥",
        "antonio": "安东尼奥",
        "dj buddy": "DJ 巴迪",
        "buddy": "巴迪",
        "buddy guy": "巴迪·盖伊",
        "dj keith": "DJ 基思",
        "keith": "基思",
        "keith richards": "基思·理查兹",
        "liquid wilson": "液体威尔逊",
        "dj dicky": "DJ 迪基",
        "dicky": "迪基",
        "dj randy": "DJ 兰迪",
        "randy": "兰迪",
        "dj stanley": "DJ 斯坦利",
        "stanley": "斯坦利",
        "yussef dayes": "优素福·戴斯",
        "dj pretzel": "DJ 椒盐卷饼",
        "pretzel": "椒盐卷饼",
        "the buck": "雄鹿",
        "skipper mcd": "船长麦克迪",
        "richard bastion": "理查德·巴斯蒂安",
        "dominic brizzolato": "多米尼克·布里佐拉托",
        "the brick": "砖头",
        "dr. nita": "妮塔博士",
        "dr nita": "妮塔博士",
        "anitta": "安妮塔",
        "enrique romero": "恩里克·罗梅罗",
        "el enigma": "谜团",
        "tish": "蒂什",
        "robyn": "罗宾",
        "alex consani": "亚历克斯·康萨尼",
        "dj jt": "DJ JT",
        "dj stevie": "DJ 史蒂维",
        "stevie": "史蒂维",
        "charlamagne tha god": "查拉马涅大神",
        "ivy rivera": "艾薇·里维拉",
        "doug van dyke": "道格·范戴克",
        "harrison": "哈里森",
        "victoria": "维多利亚",
        "pinkpantheress": "粉红豹女",
        "chilli": "辣椒",
        "t-boz": "T-Boz",
        "gilles peterson": "吉尔斯·彼得森",
        "kodak black": "柯达黑",
        "michaël brun": "米凯尔·布伦",
        "michael brun": "米凯尔·布伦",
        "dj al": "DJ 艾尔",
        "madame brigitte": "布丽吉特夫人",
        "gloria": "格洛丽亚",
        "emilio": "埃米利奥",
        "gloria estefan": "格洛丽亚·埃斯特凡",
        "adrian sherwood": "阿德里安·舍伍德",
        "dj marina": "DJ 玛丽娜",
        "marina": "玛丽娜",

        // MARK: 通用角色 / 警用电台
        "news anchor": "新闻主播",
        "anchor": "主播",
        "reporter": "记者",
        "advertiser": "广告旁白",
        "announcer": "播音员",
        "narrator": "旁白",
        "caller": "来电听众",
        "host": "主持人",
        "co-host": "搭档主持",
        "guest": "嘉宾",
        "dispatcher": "调度员",
        // 警用包实测取值（2026-12-21 police_pack cue.speaker，
        // 1066525 行均为此值，其余为空）：调度员。
        "central/heli dispatch": "调度员",
        "dispatch": "调度中心",
        "officer": "警员",
        "police officer": "警员",
        "sergeant": "警长",
        "lieutenant": "警督",
        "detective": "探员",
        "suspect": "嫌疑人",
        "witness": "目击者",
        "civilian": "市民",
        "pedestrian": "路人",
        "unknown": "未知",
    ]
}
