# ViceSubtitles

GTA6 电台 / 歌词 / 广告 / 新闻双语字幕 App（iPadOS 16.6 原生版骨架）。
麦克风聆听主机外放声音 -> 指纹识别当前内容与播放位置 -> 同步显示双语字幕。
同类产品 ViceFrequency 闭源不可用；识别核心计划移植开源安卓项目
cuicui-V5/gtavi-radio-zh-android 的 C++ 指纹引擎（已桥接接入，见下；
引擎源码来源与授权见 ViceSubtitles/Native/Engine/NOTICE，个人自用）。

## 目标与约束

- 设备：iPad mini 6，iPadOS 16.6；deployment target 16.0，iPad only
- Swift 5.9，只用 iPadOS 16.6 可用 API（ObservableObject，
  禁用 @Observable / Liquid Glass / ContentUnavailableView 等新 API）
- 零第三方依赖：SQLite 用系统 libsqlite3 C API，解压用系统 Compression 框架
- 安装：未签名 IPA + TrollStore（巨魔）永久签名；
  工程不配置签名证书/Team，构建关闭代码签名；
  不带自定义 entitlements、不申请特殊权限，避免 TrollStore 安装失败。
  麦克风权限说明与 `UIBackgroundModes = audio` 照常在 Info.plist 声明

## 构建

```sh
# 1. 生成 Xcode 工程（需要 XcodeGen）
xcodegen generate

# 2a. 本地调试：在 Xcode 打开 ViceSubtitles.xcodeproj，
#     临时改回 Automatic 签名并选 Team 后真机运行
# 2b. 打未签名 IPA（云端/命令行，CODE_SIGNING_ALLOWED=NO 已在 project.yml 设置）：
xcodebuild -project ViceSubtitles.xcodeproj -scheme ViceSubtitles \
  -configuration Release -sdk iphoneos \
  -derivedDataPath build build
# 将 build/Build/Products/Release-iphoneos/ViceSubtitles.app
# 放入 Payload/ 后 zip 改名为 ViceSubtitles.ipa，传到 iPad 用 TrollStore 安装
```

Info.plist 由 XcodeGen 按 `project.yml` 的 `info.properties` 生成，
不要手写 `ViceSubtitles/Info.plist`（会被覆盖）。

## 架构

```
AudioCapture (AVAudioEngine, 22050Hz 单声道 Float32, 环形缓冲, 4096 帧回调)
    -> RecognitionEngine.feed(pcm:sampleRate:)
        |- MockRecognitionEngine    演示引擎：定时轮播演示匹配事件
        '- NativeRecognitionEngine  真引擎：经 ObjC++ 桥调 C++ 指纹引擎
            (Native/VSEngineBridge + Native/Engine/ 上游核心源码)
    -> onMatch(RecognitionMatch: 库类型/contentID/电台/offset/置信度)
    -> SubtitleViewModel -> SubtitleStore(SQLite 按 library+trackN+offset 查行)
    -> ContentView 双语字幕（无字幕库时用内置 SampleSubtitles 演示）

ResourcePackManager: 下载 base_packs.zip -> ZipExtractor 解压
    -> Documents/ResourcePacks/base/（radio/music/npc 三库，递归定位容错层级）
    警用库为可选开关（二期，默认关）
```

## 文件清单

| 文件 | 说明 |
|---|---|
| `project.yml` | XcodeGen 工程定义（bundle id、Info.plist、未签名构建） |
| `ViceSubtitles/App/ViceSubtitlesApp.swift` | App 入口 |
| `ViceSubtitles/App/AppSettings.swift` | 字号/深浅色/语言模式/主题色（UserDefaults 持久化） |
| `ViceSubtitles/App/SubtitleViewModel.swift` | 识别流水线编排与主界面状态 |
| `ViceSubtitles/Views/ContentView.swift` | 字幕主界面 |
| `ViceSubtitles/Views/SettingsView.swift` | 设置页 |
| `ViceSubtitles/Views/ResourcePackView.swift` | 资源包管理页（下载/解压进度） |
| `ViceSubtitles/Audio/AudioCapture.swift` | 麦克风采集、环形缓冲、权限、后台音频、打断恢复 |
| `ViceSubtitles/Recognition/RecognitionEngine.swift` | 引擎协议与匹配事件类型 |
| `ViceSubtitles/Recognition/MockRecognitionEngine.swift` | Mock 演示引擎 |
| `ViceSubtitles/Recognition/NativeRecognitionEngine.swift` | 真引擎：加载三库索引、worker 定时 step、快照映射匹配事件 |
| `ViceSubtitles/Native/VSEngineBridge.h/.mm` | ObjC++ 桥（对应上游 JNI 语义，24-double 快照结构化） |
| `ViceSubtitles/Native/Engine/` | 上游 C++ 引擎核心源码（原样复制，见 NOTICE） |
| `ViceSubtitles/ViceSubtitles-Bridging-Header.h` | Swift -> ObjC 桥入口 |
| `ViceSubtitles/Data/SubtitleStore.swift` | SQLite 字幕查询（libsqlite3 C API） |
| `ViceSubtitles/Data/SampleSubtitles.swift` | 内置演示字幕 |
| `ViceSubtitles/Resources/ResourcePackManager.swift` | 资源包下载/导入/警用库开关 |
| `ViceSubtitles/Resources/ZipExtractor.swift` | 零依赖 ZIP 解压（Compression 框架） |

## 引擎对齐状态与待真机/CI 验证点

已对齐（研读报告 hidden_files/upstream-research.md）：ObjC++ 桥对应
上游 JNI 17 方法语义；configure minVotes=9/margin=1.55；step 节拍
420ms；字幕库真实 schema tracks + cue(n,a,b,src,zh,speaker)，
警用 canon_id schema 二期预留；base_packs.zip 下载地址为上游
GitHub Releases packs-v1.0.0（141.1 MiB，解压约 203 MB）；
采集 22050Hz 单声道，引擎内部重采样 11025Hz。

资源包与引擎已实测（2026-12-20，云电脑 Linux）：
base_packs.zip 直链下载成功（147,961,270 B）；zip 顶层为
{radio,music,npc}/ 三目录共 9 条目、全 deflate、无 ZIP64/加密，
不含 conversations.bin（NPC 上下文降级为预期）；三库 fp_index.bin
文件头与 manifest 一致且大小自洽；sqlite schema 与代码预期一致，
tracks/cue 行数 radio 5056/33397、music 798/32172、npc 35485/82134；
cue.speaker 三库全为 NULL（说话人中文名映射暂无数据可触发，
待未来资源包/警用包）；radio station_zh 4959/5056 为空字符串，
代码已按缺失回落 station_en。C++ 引擎 Linux 编译运行通过：
真实三库加载 + 噪声输入不误锁；合成索引端到端匹配 1.68s 锁定、
位置准确、step 约 14.5ms（合成小库）；真实三库搜索态 step
首步约 3.2s（含 mmap 冷页）、节流后约 250–600ms（共享 CPU 环境，
真机需复测）。修复上游 spectral_denoiser.hpp 缺 <cstdint>。

仍需真机/CI 验证（本地无 Xcode，未编译运行 Swift/ObjC++）：

1. **CI 编译**：xcodegen 生成工程后 .cpp/.mm 是否全部进 target、
   bridging header 与 Swift 调用签名、gnu++20/libz/libsqlite3 链接。
2. **资源包真机导入**：App 内下载 141 MiB + ZipExtractor 解压
   （内存峰值：整包入内存 + 最大单文件 76 MB）需真机确认。
3. **麦克风通路标定**：silenceDb=-70/micGain=2.5 为上游安卓默认值，
   iOS AGC（.default mode）vs .measurement 对识别率的影响需 A/B；
   外放音量/距离仍是识别率主因。
4. **性能/发热**：极限高敏多视图并行在 iPad mini 6 上的 step_ms 与
   throttle 触发情况，必要时降 sensitivity。
5. **同步体验**：一期无位置插值/单调钳位（420ms 节拍刷新），
   字幕切换延迟与抖动需真机评估；非 LOCKED 时上层保留上一行。
6. **台标图**：资源包是否含电台台标、命名规则，替换主界面占位。
