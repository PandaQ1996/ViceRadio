import Foundation
import CryptoKit

// 0.2.5 关键路径自动化测试（无 XCTest / 无模拟器依赖，macOS runner 上直接编译运行）。
// 覆盖：默认识别引擎、资源包下载续传/校验与熄屏切后台恢复重试、警用包/基础包目录替换回滚、
// manifest 验签与防降级、启动与手动更新检查、菜单栏完整与 Xbox 入口不裁切、NPC 浮层默认开、
// 版本号与 project.yml/README 一致。由 scripts/run_critical_tests.sh 在每次构建（含 CI 发版构建）前自动执行。

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if condition {
        passed += 1
        print("[PASS] \(name)")
    } else {
        failed += 1
        print("[FAIL] \(name) \(detail())")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    check(actual == expected, name, "实际=\(actual) 期望=\(expected)")
}

func expectThrows(_ name: String, _ block: () throws -> Void) {
    do {
        try block()
        failed += 1
        print("[FAIL] \(name)（未抛错）")
    } catch {
        passed += 1
        print("[PASS] \(name)")
    }
}

func expectThrowsCode(_ name: String, code: Int, _ block: () throws -> Void) {
    do {
        try block()
        failed += 1
        print("[FAIL] \(name)（未抛错）")
    } catch {
        let ns = error as NSError
        check(ns.code == code, name, "code=\(ns.code) 期望=\(code)")
    }
}

// MARK: - 1. 默认识别引擎不能是 Mock

checkEqual(RecognitionEngineDefault.resolvedRawValue(stored: nil), "native",
           "默认引擎：首次安装未保存时为 C++ 指纹引擎")
checkEqual(RecognitionEngineDefault.resolvedRawValue(stored: ""), "native",
           "默认引擎：空存储回落到 C++ 指纹引擎")
checkEqual(RecognitionEngineDefault.resolvedRawValue(stored: "corrupted"), "native",
           "默认引擎：非法存储值回落到 C++ 指纹引擎")
check(RecognitionEngineDefault.resolvedRawValue(stored: nil)
        != RecognitionEngineDefault.mockRawValue,
      "默认引擎：结果绝不是 mock")
checkEqual(RecognitionEngineDefault.resolvedRawValue(stored: "mock"), "mock",
           "默认引擎：用户显式选择 Mock 时尊重选择")
checkEqual(RecognitionEngineDefault.resolvedRawValue(stored: "native"), "native",
           "默认引擎：已保存 native 保持")

// MARK: - 2. 资源包下载断点续传与校验

let rangePolicy = DownloadResumePolicy(supportsRange: true)
let giteePolicy = DownloadResumePolicy(supportsRange: false)

checkEqual(rangePolicy.modeSequence(existing: 0), [.plainZero],
           "续传：本地 0 字节时直接从头下载")
checkEqual(rangePolicy.modeSequence(existing: 1024), [.range, .plainSkip, .plainZero],
           "续传：支持 Range 的源依次尝试 Range → 丢前缀续写 → 从 0 重下")
checkEqual(giteePolicy.modeSequence(existing: 1024), [.plainSkip, .plainZero],
           "续传：忽略 Range 的源（Gitee）依次尝试丢前缀续写 → 从 0 重下")
checkEqual(rangePolicy.mode(stage: 0, existing: 1024), .range, "续传：支持 Range 第 0 档为 Range")
checkEqual(rangePolicy.mode(stage: 1, existing: 1024), .plainSkip, "续传：支持 Range 第 1 档降级丢前缀续写")
checkEqual(rangePolicy.mode(stage: 2, existing: 1024), .plainZero, "续传：支持 Range 第 2 档降级从 0 重下")
checkEqual(rangePolicy.mode(stage: 99, existing: 1024), .plainZero, "续传：档位越界不崩溃取最后一档")
checkEqual(giteePolicy.mode(stage: 0, existing: 1024), .plainSkip, "续传：Gitee 首档为丢前缀续写")
checkEqual(giteePolicy.mode(stage: 5, existing: 1024), .plainZero, "续传：Gitee 兜底从 0 重下")

check(DownloadResumePolicy.validateContentRange("bytes 100-199/200", received: 100, expectedBytes: 200),
      "206 校验：Content-Range 起点与已下字节一致且总长匹配")
check(!DownloadResumePolicy.validateContentRange("bytes 99-199/200", received: 100, expectedBytes: 200),
      "206 校验：Content-Range 起点不一致时拒绝")
check(DownloadResumePolicy.validateContentRange("bytes 100-199/*", received: 100, expectedBytes: 200),
      "206 校验：总长为 * 时只校验起点")
check(!DownloadResumePolicy.validateContentRange("bytes 100-199/201", received: 100, expectedBytes: 200),
      "206 校验：总长与预期不一致时拒绝")
check(!DownloadResumePolicy.validateContentRange(nil, received: 100, expectedBytes: 200),
      "206 校验：缺失 Content-Range 时拒绝")
check(!DownloadResumePolicy.validateContentRange("garbage", received: 100, expectedBytes: 200),
      "206 校验：畸形 Content-Range 时拒绝")
check(DownloadResumePolicy.validateTotalLength(-1, expectedBytes: 200),
      "200 校验：未知总长（-1）放行")
check(DownloadResumePolicy.validateTotalLength(200, expectedBytes: 200),
      "200 校验：总长与预期一致放行")
check(!DownloadResumePolicy.validateTotalLength(199, expectedBytes: 200),
      "200 校验：总长不足时拒绝")
let lostError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
check(DownloadErrorText.describe(lostError).contains("网络连接中断"),
      "错误文案：连接中断给出中文说明而非英文系统文案")

// MARK: - 3. 警用包 / 基础包目录替换与回滚不丢包

let fm = FileManager.default
let testRoot = fm.temporaryDirectory
    .appendingPathComponent("vice-critical-tests-\(UUID().uuidString)", isDirectory: true)
do {
    try fm.createDirectory(at: testRoot, withIntermediateDirectories: true)
} catch {
    print("[FAIL] 无法创建测试临时目录：\(error)")
    exit(1)
}

func makeDir(_ url: URL, marker: String) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    try Data(marker.utf8).write(to: url.appendingPathComponent("marker.txt"))
}

func marker(_ url: URL) -> String? {
    (try? String(contentsOf: url.appendingPathComponent("marker.txt"), encoding: .utf8))
}

do {
    // 正常替换：旧包 → 备份 → 新包就位 → 删备份
    let base = testRoot.appendingPathComponent("ok", isDirectory: true)
    let dest = base.appendingPathComponent("police", isDirectory: true)
    let staged = base.appendingPathComponent("police.tmp", isDirectory: true)
    let backup = base.appendingPathComponent("police.bak", isDirectory: true)
    try makeDir(dest, marker: "old")
    try makeDir(staged, marker: "new")
    try PackDirectoryInstaller.install(staged: staged, to: dest, backup: backup)
    checkEqual(marker(dest), "new", "包替换：新包就位")
    check(!fm.fileExists(atPath: staged.path), "包替换：staged 目录已移走")
    check(!fm.fileExists(atPath: backup.path), "包替换：成功后清理 .bak")

    // 首次安装（无旧包）
    let fresh = base.appendingPathComponent("fresh", isDirectory: true)
    let freshStage = base.appendingPathComponent("fresh.tmp", isDirectory: true)
    try makeDir(freshStage, marker: "first")
    try PackDirectoryInstaller.install(staged: freshStage, to: fresh,
                                       backup: base.appendingPathComponent("fresh.bak"))
    checkEqual(marker(fresh), "first", "包替换：无旧包时直接安装")

    // 失败：staged 不存在 → 抛错且旧包原样保留
    let dest2 = base.appendingPathComponent("police2", isDirectory: true)
    let backup2 = base.appendingPathComponent("police2.bak", isDirectory: true)
    try makeDir(dest2, marker: "old2")
    expectThrows("包替换：staged 缺失时抛错") {
        try PackDirectoryInstaller.install(
            staged: base.appendingPathComponent("missing.tmp"), to: dest2, backup: backup2)
    }
    checkEqual(marker(dest2), "old2", "包替换：staged 缺失时旧包不丢")

    // 失败回滚：旧包已移入备份后，新包移入失败 → 自动把备份移回，不丢包
    let dest3 = base.appendingPathComponent("police3", isDirectory: true)
    let backup3 = base.appendingPathComponent("police3.bak", isDirectory: true)
    try makeDir(dest3, marker: "old3")
    expectThrows("包替换：移入失败时抛错") {
        // staged 与 destination 同路径：旧包先被移为 .bak，随后移动 staged 必然失败。
        try PackDirectoryInstaller.install(staged: dest3, to: dest3, backup: backup3)
    }
    checkEqual(marker(dest3), "old3", "包替换：移入失败后自动回滚，旧包完整保留")
    check(!fm.fileExists(atPath: backup3.path), "包替换：回滚后不残留 .bak")
    check(!fm.fileExists(atPath: dest3.appendingPathComponent("marker.txt.bak").path),
          "包替换：旧目录无错位残留")

    // 安装前清理上一次残留的旧备份
    let dest4 = base.appendingPathComponent("police4", isDirectory: true)
    let staged4 = base.appendingPathComponent("police4.tmp", isDirectory: true)
    let backup4 = base.appendingPathComponent("police4.bak", isDirectory: true)
    try makeDir(dest4, marker: "old4")
    try makeDir(staged4, marker: "new4")
    try makeDir(backup4, marker: "stale")
    try PackDirectoryInstaller.install(staged: staged4, to: dest4, backup: backup4)
    checkEqual(marker(dest4), "new4", "包替换：残留旧备份被清理并完成替换")
    check(!fm.fileExists(atPath: backup4.path), "包替换：残留旧备份不保留")

    // 启动恢复：目标缺失、备份仍在 → 恢复旧包
    let dest5 = base.appendingPathComponent("police5", isDirectory: true)
    let backup5 = base.appendingPathComponent("police5.bak", isDirectory: true)
    try makeDir(backup5, marker: "backup5")
    let recovered = PackDirectoryInstaller.recoverIfNeeded(destination: dest5, backup: backup5)
    check(recovered, "启动恢复：目标缺失时从 .bak 恢复")
    checkEqual(marker(dest5), "backup5", "启动恢复：恢复出的旧包内容完整")
    check(!fm.fileExists(atPath: backup5.path), "启动恢复：恢复后 .bak 已移走")

    // 启动恢复：目标存在、残留备份 → 删备份不动目标
    let dest6 = base.appendingPathComponent("police6", isDirectory: true)
    let backup6 = base.appendingPathComponent("police6.bak", isDirectory: true)
    try makeDir(dest6, marker: "current6")
    try makeDir(backup6, marker: "stale6")
    let recovered6 = PackDirectoryInstaller.recoverIfNeeded(destination: dest6, backup: backup6)
    check(!recovered6, "启动恢复：目标存在时不覆盖")
    checkEqual(marker(dest6), "current6", "启动恢复：目标存在时保留当前包")
    check(!fm.fileExists(atPath: backup6.path), "启动恢复：目标存在时清理残留备份")

    // 备份不存在时恢复为无操作
    let dest7 = base.appendingPathComponent("police7", isDirectory: true)
    check(!PackDirectoryInstaller.recoverIfNeeded(
            destination: dest7, backup: base.appendingPathComponent("police7.bak")),
          "启动恢复：无备份时不做任何事")
} catch {
    failed += 1
    print("[FAIL] 目录替换测试异常：\(error)")
}

// MARK: - 4. manifest 验签与防降级

do {
    let keyBytes = Data(base64Encoded: PackManifestSecurity.manifestPublicKeyBase64)
    checkEqual(keyBytes?.count ?? -1, 32, "验签：内置公钥可解码且为 32 字节")

    let privateKey = Curve25519.Signing.PrivateKey()
    let pubBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
    let manifest = Data("{\"schema\":1,\"components\":[{\"id\":\"base-music\",\"version\":\"1.4.0\"}]}".utf8)
    let signature = try privateKey.signature(for: manifest)
    let hexUpper = signature.map { String(format: "%02X", $0) }.joined()
    let sigData = Data("  \(hexUpper)\n".utf8)

    do {
        try PackManifestSecurity.verifySignature(
            manifestData: manifest, signatureData: sigData, publicKeyBase64: pubBase64)
        passed += 1
        print("[PASS] 验签：合法 Ed25519 签名（大写十六进制 + 首尾空白）通过")
    } catch {
        failed += 1
        print("[FAIL] 验签：合法签名未通过 \(error.localizedDescription)")
    }

    let tampered = Data("{\"schema\":1,\"components\":[{\"id\":\"base-music\",\"version\":\"9.9.9\"}]}".utf8)
    expectThrowsCode("验签：manifest 被篡改时拒绝", code: 11) {
        try PackManifestSecurity.verifySignature(
            manifestData: tampered, signatureData: sigData, publicKeyBase64: pubBase64)
    }
    expectThrowsCode("验签：签名格式非法时拒绝", code: 9) {
        try PackManifestSecurity.verifySignature(
            manifestData: manifest, signatureData: Data("not-hex".utf8), publicKeyBase64: pubBase64)
    }
    let otherKey = Curve25519.Signing.PrivateKey()
    expectThrowsCode("验签：换用其他公钥时拒绝", code: 11) {
        try PackManifestSecurity.verifySignature(
            manifestData: manifest, signatureData: sigData,
            publicKeyBase64: otherKey.publicKey.rawRepresentation.base64EncodedString())
    }
    expectThrowsCode("验签：公钥损坏时拒绝", code: 10) {
        try PackManifestSecurity.verifySignature(
            manifestData: manifest, signatureData: sigData, publicKeyBase64: "AAAA")
    }
    expectThrowsCode("验签：默认内置公钥不接受外部私钥签名", code: 11) {
        try PackManifestSecurity.verifySignature(manifestData: manifest, signatureData: sigData)
    }

    checkEqual(PackManifestSecurity.compareVersion("0.2.4", "0.2.3"), 1, "版本比较：0.2.4 > 0.2.3")
    checkEqual(PackManifestSecurity.compareVersion("0.2.10", "0.2.9"), 1, "版本比较：逐段数字比较 0.2.10 > 0.2.9")
    checkEqual(PackManifestSecurity.compareVersion("0.2.3", "0.2.3"), 0, "版本比较：相同版本相等")
    checkEqual(PackManifestSecurity.compareVersion("1.0", "1.0.0"), 0, "版本比较：缺失段按 0")
    checkEqual(PackManifestSecurity.compareVersion("0.2.3", "0.2.4"), -1, "版本比较：0.2.3 < 0.2.4")

    check(PackManifestSecurity.isDowngrade(candidate: "0.2.2", floor: "0.2.3"),
          "防降级：低于已装最高版本的 manifest 被拒绝")
    check(!PackManifestSecurity.isDowngrade(candidate: "0.2.3", floor: "0.2.3"),
          "防降级：同版本允许（幂等检查）")
    check(!PackManifestSecurity.isDowngrade(candidate: "0.2.4", floor: "0.2.3"),
          "防降级：更高版本允许")
    check(!PackManifestSecurity.isDowngrade(candidate: "0.1.0", floor: nil),
          "防降级：无历史最高版本时不拦")
    check(!PackManifestSecurity.isDowngrade(candidate: "0.1.0", floor: ""),
          "防降级：空最高版本不拦")

    check(PackManifestSecurity.meetsMinimumAppVersion(appVersion: "0.2.4", minAppVersion: "0.2.1"),
          "min_app_version：当前 App 满足要求")
    check(!PackManifestSecurity.meetsMinimumAppVersion(appVersion: "0.2.0", minAppVersion: "0.2.1"),
          "min_app_version：当前 App 低于要求时跳过组件")
    check(PackManifestSecurity.meetsMinimumAppVersion(appVersion: "0.2.4", minAppVersion: nil),
          "min_app_version：未声明时不限制")
    check(PackManifestSecurity.meetsMinimumAppVersion(appVersion: "0.2.4", minAppVersion: ""),
          "min_app_version：空字符串不限制")
} catch {
    failed += 1
    print("[FAIL] 验签测试异常：\(error)")
}

// MARK: - 5. 启动更新检查版本解析

do {
    let releasesJSON = """
    [
      {"tag_name":"packs-manifest-v1","assets":[{"name":"manifest.json","browser_download_url":"https://gitee.com/x/manifest.json"}]},
      {"tag_name":"v0.1.25-26","assets":[{"name":"ViceVideo-unsigned-0.1.25-26.ipa","browser_download_url":"https://gitee.com/x/old.ipa"}]},
      {"tag_name":"v0.2.0-p0.8","assets":[{"name":"ViceVideo-unsigned-0.2.0-p0.8.ipa","browser_download_url":"https://gitee.com/x/p08.ipa"}]},
      {"tag_name":"v0.2.3","assets":[{"name":"ViceRadio-unsigned-0.2.3.ipa","browser_download_url":"https://gitee.com/x/023.ipa"}]},
      {"tag_name":"v0.2.4","assets":[{"name":"ViceRadio-unsigned-0.2.4.ipa","browser_download_url":"https://gitee.com/x/024.ipa"}]}
    ]
    """
    let data = Data(releasesJSON.utf8)

    checkEqual(AppUpdateFeed.appVersion(fromTag: "v0.2.4"), "0.2.4", "更新检查：v0.2.4 解析为 0.2.4")
    check(AppUpdateFeed.appVersion(fromTag: "packs-manifest-v1") == nil, "更新检查：资源包镜像 release 被忽略")
    check(AppUpdateFeed.appVersion(fromTag: "v0.2.0-p0.8") == nil, "更新检查：带后缀旧 tag 被忽略")
    check(AppUpdateFeed.appVersion(fromTag: "v0.1.25-26") == nil, "更新检查：旧版本号 tag 被忽略")

    let current023 = AppUpdateFeed.latest(fromReleasesData: data, currentVersion: "0.2.3")
    checkEqual(current023?.version ?? "", "0.2.4", "更新检查：0.2.3 发现 0.2.4 新版")
    checkEqual(current023?.downloadURL.absoluteString ?? "",
               "https://gitee.com/PandaQ1996/ViceRadio/releases/download/v0.2.4/ViceRadio-unsigned-0.2.4.ipa",
               "更新检查：下载按钮指向 Gitee 直链 IPA")
    checkEqual(current023?.releasePageURL.absoluteString ?? "",
               "https://gitee.com/PandaQ1996/ViceRadio/releases/tag/v0.2.4",
               "更新检查：附带 Gitee Release 页")

    check(AppUpdateFeed.latest(fromReleasesData: data, currentVersion: "0.2.4") == nil,
          "更新检查：已是最新版本时不弹窗")
    check(AppUpdateFeed.latest(fromReleasesData: data, currentVersion: "0.2.5") == nil,
          "更新检查：本地版本更高时不弹窗")
    check(AppUpdateFeed.latest(fromReleasesData: Data("not json".utf8), currentVersion: "0.2.3") == nil,
          "更新检查：接口异常数据静默忽略")

    let noAssetJSON = """
    [{"tag_name":"v0.2.6","assets":[]}]
    """
    let fallback = AppUpdateFeed.latest(fromReleasesData: Data(noAssetJSON.utf8), currentVersion: "0.2.4")
    checkEqual(fallback?.downloadURL.absoluteString ?? "",
               "https://gitee.com/PandaQ1996/ViceRadio/releases/download/v0.2.6/ViceRadio-unsigned-0.2.6.ipa",
               "更新检查：资产缺失时按约定文件名回退拼 Gitee 直链")
} catch {
    failed += 1
    print("[FAIL] 更新检查测试异常：\(error)")
}

// MARK: - 6. 0.2.5：菜单栏完整、Xbox 入口不被裁切

struct MenuCase {
    let name: String
    let width: CGFloat
    let isPhone: Bool
    let isLandscape: Bool
    let safeInset: CGFloat
}

do {
    let cases: [MenuCase] = [
        MenuCase(name: "iPhone 竖屏 375（SE/迷你）", width: 375, isPhone: true, isLandscape: false, safeInset: 0),
        MenuCase(name: "iPhone 竖屏 393", width: 393, isPhone: true, isLandscape: false, safeInset: 0),
        MenuCase(name: "iPhone Plus/Max 竖屏 430", width: 430, isPhone: true, isLandscape: false, safeInset: 0),
        MenuCase(name: "iPhone 横屏 667（SE）", width: 667, isPhone: true, isLandscape: true, safeInset: 0),
        MenuCase(name: "iPhone 横屏 852", width: 852, isPhone: true, isLandscape: true, safeInset: 59),
        MenuCase(name: "iPhone 横屏 932（Pro Max）", width: 932, isPhone: true, isLandscape: true, safeInset: 59),
        MenuCase(name: "iPad 窄窗/侧拉 507", width: 507, isPhone: false, isLandscape: false, safeInset: 0),
        MenuCase(name: "iPad mini 竖屏 744", width: 744, isPhone: false, isLandscape: false, safeInset: 0),
        MenuCase(name: "iPad 竖屏 820", width: 820, isPhone: false, isLandscape: false, safeInset: 0),
        MenuCase(name: "iPad 横屏 1024", width: 1024, isPhone: false, isLandscape: true, safeInset: 0),
        MenuCase(name: "iPad mini 横屏 1133", width: 1133, isPhone: false, isLandscape: true, safeInset: 0),
        MenuCase(name: "iPad Pro 11 横屏 1194", width: 1194, isPhone: false, isLandscape: true, safeInset: 0),
        MenuCase(name: "iPad Pro 12.9 横屏 1366", width: 1366, isPhone: false, isLandscape: true, safeInset: 0)
    ]
    for c in cases {
        let spec = MainMenuSpec.spec(width: c.width, isPhone: c.isPhone, isLandscape: c.isLandscape)
        let rows = spec.rows
        check(rows.contains { $0.contains(.links) },
              "菜单栏完整：\(c.name) 含资源包/诊断/Xbox/设置入口行")
        check(spec.linkLabels.count == 4 && spec.hasXboxLink,
              "菜单栏完整：\(c.name) 链接含 Xbox 入口（\(spec.linkLabels.joined(separator: "/"))）")
        check(rows.contains { $0.contains(.audioSource) },
              "菜单栏完整：\(c.name) 含麦克风 / Xbox 串流切换")
        check(spec.fits(screenWidth: c.width, safeInsets: c.safeInset),
              "菜单栏完整：\(c.name) 菜单估算宽 \(Int(spec.requiredCardWidth))pt 不超过可用宽（Xbox 入口不被裁切）")
    }

    // 0.2.5 真机反馈 1：iPad 横屏（宽屏分型）必须有音源切换；竖屏（窄窗分型）同样有。
    let padLandscape = MainMenuSpec.spec(width: 1133, isPhone: false, isLandscape: true)
    checkEqual(padLandscape.variant, .padWide, "菜单栏完整：iPad mini 横屏走宽屏分型")
    check(padLandscape.rows.contains { $0.contains(.audioSource) },
          "菜单栏完整：iPad 横屏宽屏菜单含麦克风 / Xbox 串流切换（修复真机反馈 1）")
    let padPortrait = MainMenuSpec.spec(width: 744, isPhone: false, isLandscape: false)
    checkEqual(padPortrait.variant, .padCompact, "菜单栏完整：iPad mini 竖屏走窄窗分型")
    check(padPortrait.rows.contains { $0.contains(.audioSource) },
          "菜单栏完整：iPad 竖屏窄窗菜单含麦克风 / Xbox 串流切换")

    // iPhone 横竖屏一致（真机反馈 3）：横屏同时有音源说明与「暂无匹配」行，竖屏同样有标题/未截断的深浅色。
    let phoneLandscape = MainMenuSpec.spec(width: 852, isPhone: true, isLandscape: true)
    check(phoneLandscape.rows.contains { $0.contains(.audioHint) },
          "菜单栏完整：iPhone 横屏菜单含音源说明行（与竖屏一致）")
    check(phoneLandscape.rows.contains { $0.contains(.matchMeta) },
          "菜单栏完整：iPhone 横屏菜单含暂无匹配/字幕库状态行（与竖屏一致）")
    let phonePortrait = MainMenuSpec.spec(width: 393, isPhone: true, isLandscape: false)
    check(phonePortrait.rows.contains { $0.contains(.audioHint) }
            || phonePortrait.rows.contains { $0.contains(.audioSource) },
          "菜单栏完整：iPhone 竖屏菜单同样含音源切换与说明")
    check(MainMenuSpec.minWidth(of: .appearance, variant: .phonePortrait) >= 156,
          "菜单栏完整：深浅色分段控件最小宽 ≥156pt（跟随系统不截成“跟随…”）")
} catch {
    failed += 1
    print("[FAIL] 菜单栏测试异常：\(error)")
}

// MARK: - 7. 0.2.5：NPC 浮层默认开

checkEqual(OverlayDefaults.npcOverlayEnabled(stored: nil), true,
           "NPC 浮层：首次安装未保存时默认开启")
checkEqual(OverlayDefaults.npcOverlayEnabled(stored: "corrupted"), true,
           "NPC 浮层：非布尔脏值回落默认开启")
checkEqual(OverlayDefaults.npcOverlayEnabled(stored: true), true,
           "NPC 浮层：用户显式开启保持开启")
checkEqual(OverlayDefaults.npcOverlayEnabled(stored: false), false,
           "NPC 浮层：用户显式关闭时尊重关闭")
checkEqual(OverlayDefaults.npcOverlayKey, "settings.npcOverlayEnabled",
           "NPC 浮层：持久化键与 AppSettings 一致")

// MARK: - 8. 0.2.5：熄屏 / 切后台后下载自动恢复、重试并续传

check(DownloadResumePolicy.shouldSuspendOnInterruption(appActive: false),
      "后台续传：App 不在前台时任务中断 → 挂起保留分片，不算失败")
check(!DownloadResumePolicy.shouldSuspendOnInterruption(appActive: true),
      "后台续传：App 在前台时任务中断 → 走正常失败重试/降级")
check(DownloadResumePolicy.shouldAutoResumeOnForeground(cancelled: false, completed: false),
      "后台续传：回前台未取消未完成 → 自动续传")
check(!DownloadResumePolicy.shouldAutoResumeOnForeground(cancelled: true, completed: false),
      "后台续传：已取消任务回前台不自动续传")
check(!DownloadResumePolicy.shouldAutoResumeOnForeground(cancelled: false, completed: true),
      "后台续传：已完成任务回前台不重复续传")
check(DownloadResumePolicy.shouldRetryOnFailure(failureStep: 0, maxFailureSteps: 2),
      "后台续传：第 0 次失败后仍自动降级重试")
check(DownloadResumePolicy.shouldRetryOnFailure(failureStep: 1, maxFailureSteps: 2),
      "后台续传：第 1 次失败后仍自动降级重试")
check(!DownloadResumePolicy.shouldRetryOnFailure(failureStep: 2, maxFailureSteps: 2),
      "后台续传：重试步进耗尽后停止自动重试并保留分片")
checkEqual(DownloadResumePolicy.nextFailureStep(current: 1, madeProgress: true, maxFailureSteps: 2), 0,
           "后台续传：收到新字节（有进展）失败步进归零")
checkEqual(DownloadResumePolicy.nextFailureStep(current: 0, madeProgress: false, maxFailureSteps: 2), 1,
           "后台续传：无进展失败步进 +1 进入下一降级档")
checkEqual(DownloadResumePolicy.nextFailureStep(current: 2, madeProgress: false, maxFailureSteps: 2), 3,
           "后台续传：步进不超过 max+1")

// 熄屏挂起 → 回前台：失败步进未被消耗，仍从既有字节按源能力续传。
do {
    var failureStep = 0
    var existing: Int64 = 4096
    let suspended = DownloadResumePolicy.shouldSuspendOnInterruption(appActive: false)
    if !suspended { failureStep = DownloadResumePolicy.nextFailureStep(current: failureStep, madeProgress: false, maxFailureSteps: 2) }
    checkEqual(failureStep, 0, "后台续传场景：熄屏挂起不消耗失败步进")
    checkEqual(rangePolicy.mode(stage: failureStep, existing: existing), .range,
               "后台续传场景：回前台支持 Range 的源从断点 Range 续传")
    checkEqual(giteePolicy.mode(stage: failureStep, existing: existing), .plainSkip,
               "后台续传场景：回前台忽略 Range 的源丢前缀续写")
    // 续传收到新字节 → 重置步进；随后一次真失败 → 进入下一档（从 0 重下）。
    failureStep = DownloadResumePolicy.nextFailureStep(current: 1, madeProgress: true, maxFailureSteps: 2)
    existing = 8192
    checkEqual(failureStep, 0, "后台续传场景：有进展后步进归零")
    checkEqual(rangePolicy.mode(stage: 0, existing: existing), .range,
               "后台续传场景：继续用 Range 从最新断点续传")
    failureStep = DownloadResumePolicy.nextFailureStep(current: 0, madeProgress: false, maxFailureSteps: 2)
    checkEqual(failureStep, 1, "后台续传场景：前台真失败进入第 1 档")
    checkEqual(rangePolicy.mode(stage: failureStep, existing: existing), .plainSkip,
               "后台续传场景：前台失败自动降级到丢前缀续写")
}

// MARK: - 9. 0.2.5：版本号与 Release 一致，且更新提示能查到新版

do {
    let repoRoot = CommandLine.arguments.count > 1
        ? CommandLine.arguments[1]
        : fm.currentDirectoryPath
    func readText(_ rel: String) -> String? {
        try? String(contentsOfFile: repoRoot + "/" + rel, encoding: .utf8)
    }
    checkEqual(AppVersion.marketing, "0.2.5", "版本一致：AppVersion.marketing 为 0.2.5")
    checkEqual(AppVersion.build, "14", "版本一致：AppVersion.build 为 14")
    if let project = readText("project.yml") {
        check(project.contains("CFBundleShortVersionString: \"\(AppVersion.marketing)\""),
              "版本一致：project.yml CFBundleShortVersionString = \(AppVersion.marketing)")
        check(project.contains("CFBundleVersion: \"\(AppVersion.build)\""),
              "版本一致：project.yml CFBundleVersion = \(AppVersion.build)")
    } else {
        check(false, "版本一致：可读取 project.yml", "路径 \(repoRoot)/project.yml 不存在")
    }
    if let readme = readText("README.md") {
        check(readme.contains("当前版本 **\(AppVersion.marketing)**"),
              "版本一致：README 当前版本为 \(AppVersion.marketing)")
        check(readme.contains("| `v\(AppVersion.marketing)` |"),
              "版本一致：README Release 表含 v\(AppVersion.marketing)")
    } else {
        check(false, "版本一致：可读取 README.md")
    }

    // 更新提示能查到新版：用实际版本号对照一份“仓库已有下一版”的 Release 列表。
    let newerJSON = """
    [{"tag_name":"v0.2.4","assets":[{"name":"ViceRadio-unsigned-0.2.4.ipa"}]},
     {"tag_name":"v0.2.6","assets":[{"name":"ViceRadio-unsigned-0.2.6.ipa"}]}]
    """
    let newerData = Data(newerJSON.utf8)
    let found = AppUpdateFeed.latest(fromReleasesData: newerData,
                                     currentVersion: AppVersion.marketing)
    checkEqual(found?.version ?? "", "0.2.6", "版本一致：当前版本启动检查能查到仓库更新版 0.2.6")
    checkEqual(found?.downloadURL.absoluteString ?? "",
               "https://gitee.com/PandaQ1996/ViceRadio/releases/download/v0.2.6/ViceRadio-unsigned-0.2.6.ipa",
               "版本一致：更新提示下载按钮指向 Gitee 直链")
    check(AppUpdateFeed.latest(fromReleasesData: newerData,
                               currentVersion: AppVersion.marketing) != nil,
          "版本一致：更新提示可展示新版（prompt 非空）")
    let sameJSON = """
    [{"tag_name":"v\(AppVersion.marketing)","assets":[{"name":"ViceRadio-unsigned-\(AppVersion.marketing).ipa"}]}]
    """
    check(AppUpdateFeed.latest(fromReleasesData: Data(sameJSON.utf8),
                               currentVersion: AppVersion.marketing) == nil,
          "版本一致：仓库与当前版本一致时不弹更新提示")

    // 0.2.5 手动检查更新结果文案。
    let upToDate = AppUpdateFeed.manualResultMessage(info: nil, reachable: true,
                                                     current: AppVersion.marketing)
    check(upToDate.contains("已是最新版本") && upToDate.contains(AppVersion.marketing),
          "检查更新：手动检查到最新时提示已是最新版本")
    let failMsg = AppUpdateFeed.manualResultMessage(info: nil, reachable: false,
                                                    current: AppVersion.marketing)
    check(failMsg.contains("检查更新失败"), "检查更新：手动检查网络失败时给出失败文案")
    let newMsg = AppUpdateFeed.manualResultMessage(info: found, reachable: true,
                                                   current: AppVersion.marketing)
    check(newMsg.contains("发现新版本 0.2.6") && newMsg.contains("Gitee 直链"),
          "检查更新：手动检查到新版时提示版本与下载方式")
} catch {
    failed += 1
    print("[FAIL] 版本一致性测试异常：\(error)")
}

_ = try? fm.removeItem(at: testRoot)
print("关键路径自动化测试：通过 \(passed) 项，失败 \(failed) 项")
if failed > 0 {
    exit(1)
}
