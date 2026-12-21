import SwiftUI

/// ViceSubtitles 入口。
///
/// 目标设备 iPad mini 6 / iPadOS 16.6，deployment target 16.0。
/// 状态管理统一用 ObservableObject（@Observable 是 iOS 17 API，禁用）。
@main
struct ViceSubtitlesApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var viewModel = SubtitleViewModel()
    // 共用单例：下载/导入状态全局唯一。
    @StateObject private var resourcePackManager = ResourcePackManager.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(viewModel)
                .environmentObject(resourcePackManager)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(settings.accentTheme.color)
        }
    }
}
