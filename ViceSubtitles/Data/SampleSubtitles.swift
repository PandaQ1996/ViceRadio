import Foundation

/// 内置演示字幕：资源包未下载 / 字幕库不可用时，
/// 配合 MockRecognitionEngine 让 UI 完整演示双语字幕推进。
/// contentID 与 Mock 的演示段对应，均为占位演示内容。
enum SampleSubtitles {
    static func line(contentID: String, at offsetSeconds: Double) -> SubtitleLine? {
        lines(for: contentID).last { $0.startSeconds <= offsetSeconds }
    }

    static func lines(for contentID: String) -> [SubtitleLine] {
        allLines.filter { $0.contentID == contentID }
    }

    private static let allLines: [SubtitleLine] = [
        // demo_radio_001：电台串场
        line(1, "demo_radio_001", 0, 4,
             "Good morning, Vice City! You're locked into Vice Waves FM.",
             "早上好，罪恶都市！你正在收听 Vice Waves FM。", speaker: "DJ Marina"),
        line(2, "demo_radio_001", 4, 8,
             "Traffic on the causeway is backed up all the way to the beach.",
             "跨海大桥的交通已经堵到海滩边了。", speaker: "DJ Marina"),
        line(3, "demo_radio_001", 8, 12,
             "But hey, the sun is out and the water looks perfect today.",
             "不过今天阳光正好，海水看起来完美极了。", speaker: "DJ Marina"),
        line(4, "demo_radio_001", 12, 16,
             "Coming up next, a brand new track to start your drive.",
             "接下来是一首全新单曲，陪你开启今天的驾驶。", speaker: "DJ Marina"),
        line(5, "demo_radio_001", 16, 20,
             "Keep it right here, we have news and weather at the top of the hour.",
             "别走开，整点还有新闻和天气预报。", speaker: "DJ Marina"),
        line(6, "demo_radio_001", 20, 24,
             "This is Vice Waves FM, the sound of the coast.",
             "这里是 Vice Waves FM，海岸之声。", speaker: "DJ Marina"),

        // demo_music_001：歌曲歌词
        line(11, "demo_music_001", 0, 4,
             "Driving down the neon coastline, city lights in my rear view.",
             "沿着霓虹海岸线行驶，城市灯光留在后视镜里。", speaker: nil),
        line(12, "demo_music_001", 4, 8,
             "Salt in the air and your name on the radio.",
             "空气里有海盐的味道，电台里念着你的名字。", speaker: nil),
        line(13, "demo_music_001", 8, 12,
             "We were never meant to slow down, not in this town.",
             "我们注定不会慢下来，至少在这座城市不会。", speaker: nil),
        line(14, "demo_music_001", 12, 16,
             "Every sunset here feels like a promise.",
             "这里的每一次日落都像一个承诺。", speaker: nil),
        line(15, "demo_music_001", 16, 20,
             "Hold on tight, the night is just beginning.",
             "抓紧了，夜晚才刚刚开始。", speaker: nil),
        line(16, "demo_music_001", 20, 24,
             "Neon coastline, take me home.",
             "霓虹海岸线，带我回家。", speaker: nil),

        // demo_radio_002：新闻 + 广告
        line(21, "demo_radio_002", 0, 4,
             "This is Leonida Talk with your top-of-the-hour headlines.",
             "这里是 Leonida Talk，为你播报整点要闻。", speaker: "News Anchor"),
        line(22, "demo_radio_002", 4, 8,
             "Officials say the new bridge project will finish ahead of schedule.",
             "官方表示，新大桥工程将提前完工。", speaker: "News Anchor"),
        line(23, "demo_radio_002", 8, 12,
             "Meanwhile, beachgoers are warned about strong currents this weekend.",
             "同时提醒海滩游客，本周末海流强劲，请注意安全。", speaker: "News Anchor"),
        line(24, "demo_radio_002", 12, 16,
             "Tired of traffic? Try the all-new family SUV with room for everyone.",
             "受够了堵车？试试全新家庭 SUV，全家都坐得下。", speaker: "Advertiser"),
        line(25, "demo_radio_002", 16, 20,
             "Zero down, easy payments, only this month at your local dealer.",
             "零首付、轻松月供，仅限本月，本地经销商有售。", speaker: "Advertiser"),
        line(26, "demo_radio_002", 20, 24,
             "Back to the headlines after this short break.",
             "短暂广告之后，继续为您播报新闻。", speaker: "News Anchor"),
    ]

    private static func line(
        _ id: Int64,
        _ contentID: String,
        _ start: Double,
        _ end: Double,
        _ textEN: String,
        _ textZH: String,
        speaker: String?
    ) -> SubtitleLine {
        SubtitleLine(
            id: id,
            contentID: contentID,
            // 演示数据无真实库/轨号，占位 radio:0。
            library: .radio,
            trackN: 0,
            startSeconds: start,
            endSeconds: end,
            textEN: textEN,
            textZH: textZH,
            speaker: speaker
        )
    }
}
