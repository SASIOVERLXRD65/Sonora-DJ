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
