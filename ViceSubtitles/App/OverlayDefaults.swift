import Foundation

/// 0.2.5：主界面浮层默认值的纯逻辑（与 UserDefaults 解耦，便于自动化测试）。
enum OverlayDefaults {
    static let npcOverlayKey = "settings.npcOverlayEnabled"

    /// NPC 路人浮层：0.2.4 起默认开启；仅当用户显式保存过 Bool 时才尊重其选择。
    /// 未保存 / 非布尔脏值一律回落到默认开启（开箱即见路人短句）。
    static func npcOverlayEnabled(stored: Any?) -> Bool {
        (stored as? Bool) ?? true
    }
}
