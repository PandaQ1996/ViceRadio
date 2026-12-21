import Foundation

/// 警察对讲地点 → 执法机构映射（V5）。
///
/// 警用包字幕无警局字段，但调度词里常带地点名
/// （实测 police_pack cue.src：Vice City 13639 行、Kelly County
/// 19523 行、Mariana County 16470 行、Lummox 16453 行等）。
/// 当前行命中地点关键词时切换对应警徽图标；未命中保留上一个
/// 已确认机构（粘性），默认罪恶城警局 VCPD。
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

    /// 关键词表：顺序即优先级（具体机构/地点在前，宽泛县名在后）。
    /// 英文匹配 cue.src（小写），中文匹配 cue.zh。
    private static let table: [(keywords: [String], agency: PoliceAgency)] = [
        // fib 加空格防 fiber 等误命中。
        ([" fib ", " fib.", "fib agents", "federal investigation bureau", "联邦调查局"],
         PoliceAgency(logoAsset: "fib", nameZH: "联邦调查局", nameEN: "FIB")),
        (["noose", "national office of security enforcement"],
         PoliceAgency(logoAsset: "noose", nameZH: "国家安全执法办公室", nameEN: "NOOSE")),
        (["coast guard", "海岸警卫队"],
         PoliceAgency(logoAsset: "national-coast-guard",
                      nameZH: "国家海岸警卫队", nameEN: "National Coast Guard")),
        (["highway patrol", "state trooper", "州警", "高速巡警"],
         PoliceAgency(logoAsset: "leonida-highway-patrol",
                      nameZH: "雷奥奈达州警", nameEN: "Leonida Highway Patrol")),
        (["department of corrections", "state prison", "惩教", "州立监狱"],
         PoliceAgency(logoAsset: "leonida-corrections",
                      nameZH: "雷奥奈达惩教署", nameEN: "Leonida Department of Corrections")),
        (["vice beach", "vicebeach", "ocean beach", "washington beach",
          "罪恶海滩", "海洋海滩", "华盛顿海滩"],
         PoliceAgency(logoAsset: "vice-beach-police",
                      nameZH: "罪恶海滩警局", nameEN: "Vice Beach Police Department")),
        (["vice-dale", "vice dale"],
         PoliceAgency(logoAsset: "vice-dale-police",
                      nameZH: "罪恶戴尔警局", nameEN: "Vice-Dale Police Department")),
        // 卓越广场（Excelsior Plaza）归哈姆雷特（0.1.14，真机反馈：
        // 报卓越广场时仍显示上一机构警徽）。
        (["hamlet", "哈姆雷特", "蓝庄", "excelsior plaza", "卓越广场"],
         PoliceAgency(logoAsset: "hamlet-police",
                      nameZH: "哈姆雷特警局", nameEN: "Hamlet City Police Department")),
        (["port gellhorn", "盖尔霍恩港"],
         PoliceAgency(logoAsset: "port-gellhorn-police",
                      nameZH: "盖尔霍恩港警局", nameEN: "Port Gellhorn Police Department")),
        (["ambrosia", "安柏西亚"],
         PoliceAgency(logoAsset: "ambrosia-police",
                      nameZH: "安柏西亚警局", nameEN: "Ambrosia Police Department")),
        (["belville", "贝尔维尔"],
         PoliceAgency(logoAsset: "belville-police",
                      nameZH: "贝尔维尔警局", nameEN: "Belville Police Department")),
        (["waning sands", "残月沙滩", "万宁沙"],
         PoliceAgency(logoAsset: "waning-sands-police",
                      nameZH: "残月沙滩警局", nameEN: "Waning Sands Police Department")),
        (["capri", "卡普里"],
         PoliceAgency(logoAsset: "capri-police",
                      nameZH: "卡普里警局", nameEN: "Capri Police Department")),
        (["key lento", "伦托礁", "大鹅礁"],
         PoliceAgency(logoAsset: "key-lento-police",
                      nameZH: "伦托礁警局", nameEN: "Key Lento Police Department")),
        (["watson bay", "沃森湾"],
         PoliceAgency(logoAsset: "watson-bay-police",
                      nameZH: "沃森湾警局", nameEN: "Watson Bay Police Department")),
        (["leonard county", "伦纳德县"],
         PoliceAgency(logoAsset: "leonard-county-sheriff",
                      nameZH: "伦纳德县警长办公室", nameEN: "Leonard County Sheriff")),
        (["mariana county", "grassrivers", "玛丽安娜县", "草河"],
         PoliceAgency(logoAsset: "mariana-county-sheriff",
                      nameZH: "玛丽安娜县警长办公室", nameEN: "Mariana County Sheriff")),
        (["lummox", "mount kalaga", "lake leonida", "拉莫克斯", "卡拉加山", "雷奥奈达湖"],
         PoliceAgency(logoAsset: "lummox-county-sheriff",
                      nameZH: "拉莫克斯县警长办公室", nameEN: "Lummox County Sheriff")),
        // 凯利县无单独警徽图，县治安由安柏西亚警局辖区覆盖。
        (["kelly county", "凯利县"],
         PoliceAgency(logoAsset: "ambrosia-police",
                      nameZH: "安柏西亚警局", nameEN: "Ambrosia Police Department")),
        (["vice city", "starfish island", "prawn island", "罪恶城", "海星岛", "大虾岛"],
         viceCity),
    ]

    /// 在一行字幕（英+中）里找地点关键词，命中返回对应机构。
    static func match(textEN: String, textZH: String) -> PoliceAgency? {
        let en = textEN.lowercased()
        for entry in table {
            for keyword in entry.keywords {
                if en.contains(keyword) || textZH.contains(keyword) {
                    return entry.agency
                }
            }
        }
        return nil
    }
}
