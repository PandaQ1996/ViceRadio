import Foundation

/// 0.2.4：识别引擎默认值的单一来源（纯逻辑，供 App 与关键路径自动化测试共用）。
/// 规则：从未保存/保存值无效（含旧版本留下的 mock 之外的脏值）时一律回落到 C++ 指纹引擎；
/// 只有用户显式保存过 `mock` 才使用 Mock 演示引擎。
enum RecognitionEngineDefault {
    static let storageKey = "settings.engineKind"
    static let nativeRawValue = "native"
    static let mockRawValue = "mock"

    /// 把存储里的原始字符串解析成最终生效的引擎 rawValue；保证默认不可能是 Mock。
    static func resolvedRawValue(stored: String?) -> String {
        let raw = (stored ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nativeRawValue }
        guard raw == mockRawValue || raw == nativeRawValue else { return nativeRawValue }
        return raw
    }
}
