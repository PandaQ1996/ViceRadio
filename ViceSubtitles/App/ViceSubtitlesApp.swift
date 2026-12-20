import SwiftUI
import UIKit

/// 后台下载唤醒入口：锁屏/后台下载完成时系统以此回调唤醒 App，
/// completion handler 转交 ResourcePackManager，事件处理完再调用。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == ResourcePackManager.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        ResourcePackManager.shared.backgroundCompletionHandler = completionHandler
    }
}

/// ViceSubtitles 入口。
///
/// 目标设备 iPad mini 6 / iPadOS 16.6，deployment target 16.0。
/// 状态管理统一用 ObservableObject（@Observable 是 iOS 17 API，禁用）。
@main
struct ViceSubtitlesApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = AppSettings()
    @StateObject private var viewModel = SubtitleViewModel()
    // 共用单例：后台 session identifier 唯一，且 AppDelegate 要能找到它。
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
