# Vice Radio

让 iPad 成为 GTA VI 的双语字幕副屏。Vice Radio 通过麦克风识别游戏外放的电台节目、歌曲与警用通讯，同步显示英文原文与简体中文翻译。安装资源后即可离线使用。

支持 **iPadOS 16.6**（iPad mini 6 实测），无需连接主机，无需采集卡。

## 功能

- **电台节目**：全部游戏电台节目识别，自动匹配电台标志与专属主题色
- **歌曲与歌词**：识别曲名与歌手，同步双语歌词，歌曲自动对应所属电台
- **警用通讯**：案件通报、嫌疑人描述与追捕动态
- **阅读模式**：沉浸 / 专注两种模式，分栏与居中布局
- **外观**：电台主题色、预设主题与自定义背景色
- **离线识别**：资源包下载支持速度显示、暂停与断点续传，识别在设备端完成，不录音、不上传

## 工作原理

与听歌识曲类似：麦克风收听游戏外放，提取音频指纹，与设备上已安装的识别资源匹配，确定播放内容与位置，同步显示对应双语字幕。仅支持资源库已收录内容，不支持任意语音实时翻译。

## 来源与致谢

本项目为独立开发的非官方辅助应用，识别技术与资源来自社区开源项目，在此致谢：

- **识别核心**：基于 [cuicui-V5/gtavi-radio-zh-android](https://github.com/cuicui-V5/gtavi-radio-zh-android) 的 C++ 指纹引擎移植适配到 iOS
- **识别资源包**：来自上述项目的 Releases（radio / music / npc / police 资源包）
- **字幕翻译**：来自 [liusihang/GTAVI-LocalizationPlus-Translations](https://github.com/liusihang/GTAVI-LocalizationPlus-Translations) 及社区贡献者的听写、翻译与校对
- **灵感来源**：[ViceFrequency](https://github.com/CedricChanning/ViceFrequency)（作者小红书 [@小蜗壳壳Cedric](https://xhslink.com/o/3DmQFz6EKCa)）。原项目仅支持 iPadOS 26 及以上，而我的设备停留在 iPadOS 16.6，无法安装使用，于是决定为旧系统另行开发一个适配版本。由于我并未实际体验过原项目，本应用的界面、功能与交互主要由 AI 依据其公开介绍生成，与原项目不存在代码层面的关联。
- **相关项目**：[liusihang/Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus)（Windows）
- 感谢 audfprint、ORBT、Zstandard 的开发者与贡献者

## 版权与声明

Vice Radio 与 Rockstar Games、Take-Two Interactive 无隶属关系，未获官方认可或赞助。Grand Theft Auto VI 及相关商标、游戏内容、电台标志、音乐与歌词归各自权利人所有。译文许可见上游项目声明（CC BY-SA 4.0 适用于贡献者原创译文）。

## 下一步计划

- **V5**：支持 iPhone；加入应用内反馈入口，诊断日志可通过邮件发送，附带设备型号、系统版本与问题描述，便于收集修复
- 稳定后发布 Release 并开源
- 每周迭代一版，持续修复与优化
- App Store 上架 / TestFlight 暂无计划，审核门槛较高，后续再评估
