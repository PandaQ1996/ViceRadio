# Vice Radio

让 iPad 成为 GTA VI 的双语字幕副屏。Vice Radio 通过麦克风识别游戏外放的电台节目、歌曲与警用通讯，同步显示英文原文与简体中文翻译。安装资源后即可离线使用。

支持 **iPadOS 16.6**（iPad mini 6 实测），无需连接主机，无需采集卡。

当前版本 **0.1.15(16)**，已发布 Release，提供 TrollStore 安装包。

## 功能

- **电台节目**：全部游戏电台节目识别，自动匹配电台标志与官方采样色板（按游戏轮盘图标底色定色），背景保证对比度；含 Thrillbilly Mud Club Radio 台标
- **歌曲与歌词**：识别曲名与歌手，同步双语歌词，歌曲自动对应所属电台
- **广告弱提示**：广告期间电台名半透明并显示「广告」标签，广告结束自动恢复
- **警用通讯**：调度员字幕显示，警徽按地点自动切换所属机构（187 个地名关键词映射）；警用字幕与电台统一显示上一句 / 当前句 / 下一句
- **频道筛选与识别源切换**：只看某个电台，或在基础包与警用库之间切换识别源
- **阅读模式**：沉浸 / 专注两种模式，分栏与居中布局，响应式适配分屏与小窗
- **外观**：电台主题色、预设主题与自定义背景色，首次使用引导
- **离线识别**：识别在设备端完成，不录音、不上传；麦克风采用 measurement 模式减少系统信号处理，保留原始声音提高指纹匹配率

## 资源包

- **应用内下载**：流式直写、断点续传，支持速度显示与暂停；链接过期自动换新链接续传，不重下已完成部分
- **外部文件导入**：可从「文件」导入已下载的资源包压缩包，警用包（约 2GB）导入与解压已真机验证成功
- 基础包含电台 / 歌曲 / NPC 三库，警用库为可选开关

## 工作原理

与听歌识曲类似：麦克风收听游戏外放，提取音频指纹，与设备上已安装的识别资源匹配，确定播放内容与位置，同步显示对应双语字幕。仅支持资源库已收录内容，不支持任意语音实时翻译。

## 反馈

应用内可发送诊断日志邮件，附带设备型号、系统版本与问题描述，便于定位修复。日志不含录音。

## 来源与致谢

本项目为独立开发的非官方辅助应用，识别技术与资源来自社区开源项目，在此致谢：

- **识别核心**：基于 [cuicui-V5/gtavi-radio-zh-android](https://github.com/cuicui-V5/gtavi-radio-zh-android) 的 C++ 指纹引擎移植适配到 iOS
- **识别资源包**：来自上述项目的 Releases（radio / music / npc / police 资源包）
- **字幕翻译**：来自 [liusihang/GTAVI-LocalizationPlus-Translations](https://github.com/liusihang/GTAVI-LocalizationPlus-Translations) 及社区贡献者的听写、翻译与校对
- **灵感来源**：[ViceFrequency](https://github.com/CedricChanning/ViceFrequency)（作者小红书 [@小蜗壳壳Cedric](https://xhslink.com/o/3DmQFz6EKCa)）。原项目仅支持 iPadOS 26 及以上，而我的设备停留在 iPadOS 16.6，无法安装使用，于是决定为旧系统另行开发一个适配版本。由于我并未实际体验过原项目，本应用的界面、功能与交互主要由 AI 依据其公开介绍生成，与原项目不存在代码层面的关联。
- **相关项目**：[liusihang/Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus)（Windows）
- 感谢 audfprint、ORBT、Zstandard 的开发者与贡献者
- 开发过程中 WorkBuddy（DeepSeek / Kimi）参与了代码复核与故障诊断，在此致谢

## 版权与声明

Vice Radio 与 Rockstar Games、Take-Two Interactive 无隶属关系，未获官方认可或赞助。Grand Theft Auto VI 及相关商标、游戏内容、电台标志、音乐与歌词归各自权利人所有。译文许可见上游项目声明（CC BY-SA 4.0 适用于贡献者原创译文）。

## 下一步计划

- 每周迭代一版，持续修复识别率与界面细节
- App Store 上架 / TestFlight 暂无计划，审核门槛较高，后续再评估
