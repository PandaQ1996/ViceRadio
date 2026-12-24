import SwiftUI
import UIKit

/// 0.2.3：iPhone / iPad 通用布局环境。
/// 主界面根视图使用 `.ignoresSafeArea(.all)` 自绘全屏背景，GeometryReader 内的
/// safeAreaInsets 恒为 0；这里统一从当前 key window 读取真实安全区，
/// 用于避开刘海/灵动岛、横屏两侧安全区与底部 Home 指示条。
enum ViceDeviceLayout {
    /// 当前设备是否为 iPhone（iPhone 走紧凑内容布局，iPad 保留原分屏/侧拉分档）。
    static var isPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    /// 当前窗口四边安全区；取不到时为 .zero。
    static var windowInsets: UIEdgeInsets {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        return window?.safeAreaInsets ?? .zero
    }
}
