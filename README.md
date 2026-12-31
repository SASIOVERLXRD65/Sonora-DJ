# Sonora DJ

独立原生 DJ 工作台，面向 iPad 优先、iPhone 同步适配。原 Sonora 播放器继续独立维护。

> 0.1 开发基线（不是已可安装的稳定版）。已迁入真实双轨 PCM 引擎、节拍检测、变速与搓碟底层、测试及许可证。新的独立原生入口提供双唱盘、本地 WAV 导入/分析、播放及交叉推子；尚未进行 Apple SDK 编译和真机验收。

## 路线
- P0：手动操作稳定，双轨独立时钟、CUE、Hot Cue、Loop、SYNC、EQ、滤波、变速/实际 BPM、实时触控，iPad 横屏完全沉浸。
- P1：精致原生拖放装入 A/B，目标高亮、弹性吸附、旧新封面移动渐隐渐显；适配设备刷新率；保持另一轨不间断。
- P2：已授权本地音乐导入（更多格式）、曲库分析、BPM 和调性、300/500/全库预分析。
- P3：网易云登录与收藏、歌单、推荐、搜索，只在服务允许解码混音或离线使用时接入音频；不绕过授权，不在仓库保存个人帐号、Cookie 或音乐文件。
- 手动充分验收后，再优化自动混音和接歌。

## 开发
Apple 构建用 Xcode 27.2。安装 XcodeGen 后，在仓库根目录执行 `xcodegen generate`；打开生成的 SonoraDJ.xcodeproj。主应用 bundle identifier：`Lxrd.SonoraDJ`，与 Sonora 独立。

## 来源与许可
DJ 核心源自 [Sonora / MeloX](https://github.com/SASIOVERLXRD65/MeloX/tree/79b912a7d8f7060d955392737f7b97c5ca105809)，最底层与灵感来自 [原 MeloX @youshen2](https://github.com/youshen2/MeloX)。原 GPLv3 许可证完整保留。AudioStreaming 和 Signalsmith 原许可及声明保留，HOW2DJ 参考 MIT 许可保留。此基线不包含原播放器的个人用户数据、音乐文件或认证凭据。

## Manual development preview

Local system-decodable audio (MP3, M4A, WAV; no protected media) is decoded to bounded 44.1kHz stereo PCM. Two decks have independent transport, seek, tempo-only sync, loops, cue, scratch, EQ/filter and faders. Cancelling one pending deck does not clear the prior track or the other deck. Real hardware validation is still required; favorites, drag-and-drop, key analysis and stems remain roadmap work.

## 2026-12-31 手动装盘与收藏同步

本分支为 Sonora / MeloX 的 GPLv3 衍生修改，保留上述作者、版权和第三方许可。账号读取、顺序去重与取消逻辑参考 [Sonora 5555c18](https://github.com/SASIOVERLXRD65/MeloX/tree/5555c18f2964b014c4c5bc08860993bbf84bd4d4) 的 LibraryStore、NeteaseAPI。App/MetadataClient.swift 由该版本 MeloXWatch/Networking/WatchNeteaseClient.swift 修改，仅供登录和元数据请求。对应源码、依赖和构建脚本随该分支公开，现有预览包不含本次修改。

- 直接点 A 或 B 的「装入」。文件选择器请求系统交付副本，后台暂存上限 256 MiB，时长 3 秒至 10 分钟。普通双声道 44.1 kHz PCM16 WAV 使用直接读入，其他编码交由系统解码。替换播放中的唱盘前先暂停该轨。取消准备、格式错误或文件不可读时保留已装轨道。
- 从「我的喜欢」扫码确认，默认读取收藏。每页 100 首，搜索仅覆盖已加载页。同步失败可重试，重新登录前退出当前账号。扫码需要另一台能使用网易云音乐的设备。会话凭据不写入偏好或日志。
- 歌曲显示「未准备」时，点「匹配文件」自行指定合法本地音频，再选 A 或 B。关联由用户确认，不按同名自动猜测。系统临时文件失效需重新匹配。退出账号清空收藏、登录和关联，不删除原文件。已装载的本地 PCM 可继续播放。没有云端音频下载、版权解锁或 DRM 转换。
- 使用 bash Tests/DJ/run.sh 生成非音乐脉冲并执行双轨、文件、模拟账号和分页回归。Apple 验收需另测 iPad 与 iPhone 文件提供器、云端占位文件、本地压缩格式、扫码和音频输出。仅使用获授权文件，勿在日志中附带个人信息。

## 2026-12-31  手动拖拽装盘

此开发分支继承上述 GPLv3 衍生来源与第三方声明。P1 仅改进手动装盘和验收，现有发布包仍对应原来的源码。未更改正式版本号。

1. 在混音台点「曲库」。默认进入「我的喜欢」，使用右上角账号菜单扫码。点未准备歌曲右侧的链接图标，指定自己有权使用的音频。也可在「本地文件」点 + 导入，无需账号。
2. 长按曲名或封面约 0.3 秒，将手指移至 A 或 B 的圆内松开。松开位置在圆外会取消。曲目菜单与 VoiceOver 的「装入 A」「装入 B」执行同一检查。只读取本地内嵌封面，缺图时显示波形标记。
3. 目标轨播放中、搓碟中或正在准备时不可替换。准备时可取消。另一轨可继续播放，并可同时使用交叉推子。匹配失效时重新关联文件。
4. 卡片移动来自 UIKit 触摸事件，唱盘命中使用当前窗口布局。SwiftUI 仅在落点和装盘状态变化时执行过渡，支持减少动态效果。屏幕实际刷新率取决于设备和系统。

开发验证使用 bash Tests/DJ/run.sh。Apple 验证先执行 xcodegen generate，再执行 bash Tests/UI/validate.sh。UI 用例通过「曲库」入口拖放模拟收藏和自行生成的 PCM 脉冲。模拟数据仅在模拟器 Debug 构建带指定测试参数时启用。开发分支的 GitHub 工作流仅手动验证，不签名、打包或发布。真机仍需检查文件提供器、扫码、嵌入封面、VoiceOver、双手同时拖动与刷新率。
