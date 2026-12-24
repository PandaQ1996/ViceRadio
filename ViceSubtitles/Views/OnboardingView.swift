import SwiftUI

/// 首次使用引导（借鉴 ViceFrequency 0.3.4 首次使用引导）：
/// 首次启动以 sheet 展示一次，看完/跳过后不再自动弹；
/// 设置「帮助」里可重看。日落海岸风渐变底 + 分页卡片。
struct OnboardingView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var page = 0

    /// 0.2.3：iPhone 横屏等矮屏（verticalSizeClass == .compact）改用左右并排版式，
    /// 避免图标 + 标题 + 正文在 375–440pt 高度里被裁切。
    private var compactHeight: Bool { verticalSizeClass == .compact }

    private struct Page {
        let icon: String
        let title: String
        let body: String
    }

    private let pages: [Page] = [
        Page(icon: "radio.fill",
             title: "欢迎来到 Vice Radio",
             body: "把设备放在电视或音箱旁，它会聆听 GTA6 的外放声音，认出当前电台、歌曲、广告与警察对讲，同步显示双语字幕。音频只在本机处理，不会上传。"),
        Page(icon: "shippingbox.fill",
             title: "先下载基础资源包",
             body: "在「资源包」页下载基础资源包（电台/歌曲/NPC 指纹库与字幕库），再到设置里把引擎切到「C++ 指纹引擎」。警用对讲库默认关闭，需要时单独开启下载。"),
        Page(icon: "mic.fill",
             title: "开始识别",
             body: "点右下角「开始」，保持游戏音量适中、设备离音箱不要太远。识别中功能栏会自动隐藏，点按屏幕任意空白处可呼出或隐藏。"),
        Page(icon: "eye.fill",
             title: "专注与布局",
             body: "右上角眼睛图标进入专注模式：纯黑背景只留字幕，点任意处退出。旁边图标可切换左右分栏/居中布局与字幕语言。iPhone 与 iPad 分屏、侧拉小窗会自动适配字号与布局，横竖屏切换不丢内容；放大后恢复你的阅读偏好。"),
        Page(icon: "waveform.path.ecg",
             title: "出问题时",
             body: "识别不准或下载失败，进「诊断」页看麦克风电平与匹配分数，点「发送给 Rio」附上日志反馈。操作细节随时可在设置「操作指引」里查看。"),
    ]

    var body: some View {
        ZStack {
            // 日落海岸渐变：深海蓝 → 紫 → 落日橙，压暗保证白字可读。
            LinearGradient(
                colors: [
                    Color(red: 0.03, green: 0.10, blue: 0.24),
                    Color(red: 0.22, green: 0.06, blue: 0.30),
                    Color(red: 0.48, green: 0.16, blue: 0.10),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
            Color.black.opacity(0.22).ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.subheadline.weight(.bold))
                        Text("Vice Radio")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundColor(.white.opacity(0.9))
                    Spacer()
                    Button("跳过") { finish() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, compactHeight ? 20 : 28)
                .padding(.top, compactHeight ? 10 : 24)

                TabView(selection: $page) {
                    ForEach(pages.indices, id: \.self) { index in
                        pageCard(pages[index])
                            .tag(index)
                            .padding(.horizontal, compactHeight ? 20 : 28)
                            .padding(.vertical, compactHeight ? 2 : 20)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                .animation(.easeInOut(duration: 0.3), value: page)

                Button {
                    if page < pages.count - 1 {
                        withAnimation(.easeInOut(duration: 0.3)) { page += 1 }
                    } else {
                        finish()
                    }
                } label: {
                    Text(page < pages.count - 1 ? "下一步" : "开始使用")
                        .font(.headline.bold())
                        .foregroundColor(.white)
                        .frame(maxWidth: 360)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: ViceRadius.control, style: .continuous)
                                .fill(VicePalette.brandGradient))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, compactHeight ? 20 : 28)
                .padding(.bottom, compactHeight ? 8 : 30)
            }
        }
        .interactiveDismissDisabled(false)
        .onDisappear {
            // 下拉关闭也算看过，不再自动弹（设置里仍可重看）。
            if !settings.hasSeenOnboarding {
                settings.hasSeenOnboarding = true
            }
        }
    }

    private func pageCard(_ page: Page) -> some View {
        Group {
            if compactHeight {
                // 0.2.3 矮屏（iPhone 横屏）：图标左、标题与正文右，整块限宽 640。
                HStack(spacing: 18) {
                    Image(systemName: page.icon)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 68, height: 68)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.white.opacity(0.14))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(page.title)
                            .font(.title2.bold())
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                        Text(page.body)
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.88))
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 480, alignment: .leading)
                }
                .frame(maxWidth: 640, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 22) {
                    Spacer(minLength: 0)
                    Image(systemName: page.icon)
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 112, height: 112)
                        .background(
                            RoundedRectangle(cornerRadius: ViceRadius.icon, style: .continuous)
                                .fill(Color.white.opacity(0.14))
                                .overlay(
                                    RoundedRectangle(cornerRadius: ViceRadius.icon, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                    Text(page.title)
                        .font(.largeTitle.bold())
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    Text(page.body)
                        .font(.title3)
                        .foregroundColor(.white.opacity(0.88))
                        .multilineTextAlignment(.center)
                        .lineSpacing(6)
                        .frame(maxWidth: 560)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func finish() {
        settings.hasSeenOnboarding = true
        dismiss()
    }
}

struct OnboardingView_Previews: PreviewProvider {
    static var previews: some View {
        OnboardingView()
            .environmentObject(AppSettings())
            .preferredColorScheme(.dark)
    }
}
