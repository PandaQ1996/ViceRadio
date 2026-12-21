import Foundation

/// 警察对讲地点 → 执法机构映射（V6，0.1.15 全量地名表）。
///
/// 警用包字幕无警局字段，但调度词里常带地点名（实测 police_pack cue.src：
/// Vice City 13639 行、Kelly County 19523 行、Mariana County 16470 行、
/// Lummox 16453 行等）。当前行命中地点关键词时切换对应警徽图标；未命中
/// 保留上一个已确认机构（粘性），默认罪恶城警局 VCPD。
///
/// 地名表来源（2026-12-21 抓取，存档 radio-audit/police/）：
/// - GTA Wiki `Template:Navbox gtavi neighborhoods`（全州街区/岛屿/区域）；
/// - Vice City、Vice Beach、Vice-Dale / Mariana / Kelly / Leonard / Lummox
///   各县页面与 Starfish Island、Lake Leonida 条目（核对市/县归属）。
/// 只收有独立警徽的机构；凯利县无独立警徽，县治安沿用安柏西亚警局。
/// 测试版（beta）地点（Bohemia / Redhill / Yorktown 等）未收，避免错配。
///
/// 匹配规则（0.1.15）：
/// 1. 英文先归一小写、标点转空格、压缩空格，整词匹配，避免「capri」
///    误命中「capricious」这类子串；中文仍按包含匹配。
/// 2. 表内顺序即优先级（联邦/州级在最前，市级警局在前，县警长在后），
///    命中即返回，避免「Belville, Leonard County」被更长的县名抢走。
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

    /// 关键词表：顺序即优先级。英文匹配 cue.src（归一化后整词），
    /// 中文匹配 cue.zh（包含）。同一机构可拆成多行（市级具体地点在前，
    /// 县级泛称在后），让「Vice City, Vice-Dale County」仍判给市警。
    private static let table: [(keywords: [String], agency: PoliceAgency)] = [
        // MARK: 联邦 / 州级（提到即覆盖地方警力）
        (["fib", "fib agents", "federal investigation bureau", "联邦调查局"],
         PoliceAgency(logoAsset: "fib", nameZH: "联邦调查局", nameEN: "FIB")),
        (["noose", "national office of security enforcement"],
         PoliceAgency(logoAsset: "noose", nameZH: "国家安全执法办公室", nameEN: "NOOSE")),
        (["coast guard", "national coast guard", "海岸警卫队"],
         PoliceAgency(logoAsset: "national-coast-guard",
                      nameZH: "国家海岸警卫队", nameEN: "National Coast Guard")),
        // 惩教：含州立监狱与哈姆雷特惩教设施（优先于 Hamlet 市警）。
        (["department of corrections", "corrections", "state prison",
          "leonida state prison", "correctional facility",
          "hamlet correctional facility", "惩教", "州立监狱"],
         PoliceAgency(logoAsset: "leonida-corrections",
                      nameZH: "雷奥奈达惩教署", nameEN: "Leonida Department of Corrections")),
        (["highway patrol", "leonida highway patrol", "state trooper",
          "state troopers", "州警", "高速巡警"],
         PoliceAgency(logoAsset: "leonida-highway-patrol",
                      nameZH: "雷奥奈达州警", nameEN: "Leonida Highway Patrol")),

        // MARK: 玛丽安娜县（县内市镇警局，先于县警长）
        (["key lento", "key lento police", "伦托礁", "大鹅礁"],
         PoliceAgency(logoAsset: "key-lento-police",
                      nameZH: "伦托礁警局", nameEN: "Key Lento Police Department")),
        (["watson bay", "watson bay police", "沃森湾"],
         PoliceAgency(logoAsset: "watson-bay-police",
                      nameZH: "沃森湾警局", nameEN: "Watson Bay Police Department")),
        (["capri", "capri police", "卡普里"],
         PoliceAgency(logoAsset: "capri-police",
                      nameZH: "卡普里警局", nameEN: "Capri Police Department")),

        // MARK: 伦纳德县（县内市镇警局，先于县警长）
        (["belville", "belville police", "belville topiary", "贝尔维尔"],
         PoliceAgency(logoAsset: "belville-police",
                      nameZH: "贝尔维尔警局", nameEN: "Belville Police Department")),
        // 残月沙滩市：维恩伍德海滩、黑尔斯山乡村俱乐部、萨巴尔棕榈、邦纳湖
        (["waning sands", "waning sands police", "vinewood beach",
          "mount hailes country club", "sabal palms", "lake bonner",
          "残月沙滩", "万宁沙"],
         PoliceAgency(logoAsset: "waning-sands-police",
                      nameZH: "残月沙滩警局", nameEN: "Waning Sands Police Department")),

        // MARK: 凯利县（县内市镇警局；凯利县无独立警徽，县治安归安柏西亚）
        (["port gellhorn", "port gellhorn police", "gellhorn",
          "gellhorn international raceway", "盖尔霍恩港"],
         PoliceAgency(logoAsset: "port-gellhorn-police",
                      nameZH: "盖尔霍恩港警局", nameEN: "Port Gellhorn Police Department")),
        (["ambrosia", "ambrosia police", "ambrosia county", "kelly county",
          "allied crystal sugar refinery", "old goliath", "thrillbilly mud club",
          "tucker's citrus farms", "buckskin swamp", "crude islands",
          "draper island", "emerald springs", "frogswater", "manifest canyon",
          "north kelly county", "south kelly county", "sandbars", "wild hog point",
          "安柏西亚", "凯利县"],
         PoliceAgency(logoAsset: "ambrosia-police",
                      nameZH: "安柏西亚警局", nameEN: "Ambrosia Police Department")),

        // MARK: 罪恶戴尔县（市警在前）
        // 哈姆雷特市：卓越广场（Excelsior Plaza）按真机反馈归哈姆雷特。
        (["hamlet", "hamlet police", "excelsior plaza", "卓越广场", "哈姆雷特", "蓝庄"],
         PoliceAgency(logoAsset: "hamlet-police",
                      nameZH: "哈姆雷特警局", nameEN: "Hamlet City Police Department")),
        // 罪恶海滩市：含海洋海滩、华盛顿海滩与各岛（Starfish Island 属
        // Vice Beach，见其条目与街区导航模板）。
        (["vice beach", "vicebeach", "vice beach police", "ocean beach",
          "washington beach", "leaf links", "rialto islands", "casanova island",
          "catalan island", "salton memorial island", "starfish island",
          "waxman island", "dalton island", "atlantic island",
          "flamingo island", "oldby island", "penmarch isle",
          "washington island", "罪恶海滩", "海洋海滩", "华盛顿海滩", "海星岛"],
         PoliceAgency(logoAsset: "vice-beach-police",
                      nameZH: "罪恶海滩警局", nameEN: "Vice Beach Police Department")),
        // 罪恶戴尔县警局（具体地点：机场、蓝草、龟头、东西县区）
        (["vice city international airport", "south vice-dale county",
          "south vice dale county", "west vice-dale county",
          "west vice dale county", "bluegrass", "tortoise head"],
         PoliceAgency(logoAsset: "vice-dale-police",
                      nameZH: "罪恶戴尔警局", nameEN: "Vice-Dale Police Department")),
        // 罪恶城市警（VCPD）：市区各区与近岸岛。
        (["vice city", "vcpd", "vice city police",
          "balsero", "bayside", "panos plaza", "crosstown", "downtown vice city",
          "la perle", "little cuba", "peacock bay", "peacock estates",
          "rockridge", "salton", "southside", "stockyard", "tequesta",
          "vice decor district", "catalan key", "gloriana key",
          "port vice city", "tequesta retreat", "prawn island",
          "罪恶城", "大虾岛"],
         viceCity),
        // 罪恶戴尔县警局（县级泛称，放市警之后）。
        (["vice-dale county", "vice dale county", "vice-dale", "vice dale",
          "vice dale police", "罪恶戴尔"],
         PoliceAgency(logoAsset: "vice-dale-police",
                      nameZH: "罪恶戴尔警局", nameEN: "Vice-Dale Police Department")),

        // MARK: 县警长（县内所有未设市警的街区/岛屿/乡镇）
        // 伦纳德县：含 Lake Leonida（三分之二在伦纳德县，原误挂拉莫克斯）。
        (["leonard county", "leonard county sheriff", "north leonard county",
          "south leonard county", "little hardin island", "sharktooth island",
          "richard barebone state park", "lake leonida", "伦纳德县", "雷奥奈达湖"],
         PoliceAgency(logoAsset: "leonard-county-sheriff",
                      nameZH: "伦纳德县警长办公室", nameEN: "Leonard County Sheriff")),
        // 玛丽安娜县：含草河国家公园、雷奥奈达群岛（除 Key Lento 市）。
        (["mariana county", "mariana county sheriff", "north mariana county",
          "leonida keys", "abismo key", "corsair key", "goose key",
          "mile zero air station", "southwind", "maroon key", "permit keys",
          "riquezas keys", "shoeless keys", "belpoint", "bobcat key",
          "breakwater quarry", "big pine", "pelican valley", "grassrivers",
          "玛丽安娜县", "草河"],
         PoliceAgency(logoAsset: "mariana-county-sheriff",
                      nameZH: "玛丽安娜县警长办公室", nameEN: "Mariana County Sheriff")),
        // 拉莫克斯县：含卡拉加山、格雷森、博南扎、米尔波特等。
        (["lummox", "lummox county", "lummox county sheriff", "east lummox county",
          "southwest lummox county", "lake tallaloko", "featherstone islands",
          "frampton islands", "grayson", "hyde island", "millport", "moreau",
          "macalister gold mine", "mount kalaga", "mount kalaga national park",
          "saint attaway islands", "zephyr islands", "bonanza",
          "拉莫克斯", "卡拉加山"],
         PoliceAgency(logoAsset: "lummox-county-sheriff",
                      nameZH: "拉莫克斯县警长办公室", nameEN: "Lummox County Sheriff")),
    ]

    /// 在一行字幕（英+中）里找地点关键词，命中返回对应机构。
    static func match(textEN: String, textZH: String) -> PoliceAgency? {
        let en = normalizeEnglish(textEN)
        for entry in table {
            for keyword in entry.keywords {
                if isCJK(keyword) {
                    if textZH.contains(keyword) { return entry.agency }
                } else {
                    let normalized = normalizeEnglish(keyword)
                    if !normalized.isEmpty, en.contains(normalized) {
                        return entry.agency
                    }
                }
            }
        }
        return nil
    }

    /// 英文归一化：小写、非字母数字转空格、压缩连续空格，首尾各补一个
    /// 空格，便于整词匹配（「 la perle 」不会命中「la perlegirl」）。
    private static func normalizeEnglish(_ text: String) -> String {
        var result = ""
        var pendingSpace = false
        for character in text.lowercased() {
            if character.isASCII && (character.isLetter || character.isNumber) {
                if pendingSpace && !result.isEmpty { result.append(" ") }
                result.append(character)
                pendingSpace = false
            } else {
                pendingSpace = true
            }
        }
        guard !result.isEmpty else { return "" }
        return " " + result + " "
    }

    private static func isCJK(_ keyword: String) -> Bool {
        keyword.unicodeScalars.contains { $0.value >= 0x2E80 }
    }
}
