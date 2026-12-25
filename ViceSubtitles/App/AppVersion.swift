import Foundation

/// 0.2.5：版本号单一来源（与 project.yml / README 一致性由关键路径自动化测试校验）。
enum AppVersion {
    static let marketing = "0.2.5"
    static let build = "14"
    /// 设置页/启动提示展示用：带构建号。
    static var display: String { "\(marketing)(\(build))" }
}
