# Music Haptic Engine 更新日志 / Changelog

仅记录正式发布版本的实际功能与修复。 / Public releases and their actual changes.

## [1.0.29](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.29) - 2026-12-25 (Build 29)

### 功能与修复
- 分轨诊断记录真实失败阶段、音频格式、声道数、分段进度与缓存状态，支持本地 JSON 导出。
- 多声道输入按声道布局生成模型专用立体声，正常播放保留原始声道。
- 歌曲长按菜单采用分组布局，按歌曲管理分轨暂停、继续与断点恢复，防止重复生成。
- Kim 人声与伴奏分轨就绪后独立启用唱歌模式，不依赖逐字歌词对齐。
- 改善音频恢复、播放状态与实际音频输出同步；冷启动恢复上次歌曲、位置和封面，保持暂停。
- 优化前后台切换、通知中心和控制中心的动画与刷新策略；保留全屏歌词、流体背景及自适应刷新率。
- 五种实时主题配色（烟紫、红色、浅翠绿、雾蓝、豆沙粉），适配深浅模式、设置与二级界面；统一选择器对齐。
- 桌面图标底色随主题联动，保留原线条和玻璃图层；iOS 控制透明/着色外观。
- 锁屏封面预加载待播歌曲及上一首；歌名、歌手和封面同步更新，为无封面歌曲提供中性占位。
- 优化代码及资源体积、完整六语文档与导入说明；原模型包不重复分发，继续参阅 [v1.0.21 Release](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21)。

### Features and fixes
- Improved separation diagnostics and local JSON logs; layout-aware stereo downmix for model inference only, preserving original multichannel playback.
- Grouped song actions; per-track pause/resume and checkpoint recovery, preventing duplicate generation.
- Singing mode activates with verified Kim vocal/accompaniment stems independently of lyric alignment.
- Improved audio recovery and durable last-track, position and artwork restoration; remains paused at cold start.
- Improved lifecycle and animation recovery for background/foreground changes and system overlays; retained full-screen lyrics, fluid backgrounds and adaptive refresh.
- Five live theme palettes with consistent selector layout, light/dark appearance and secondary-page integration; alternate icon backgrounds follow the theme while preserving glyph and glass layers.
- Prefetch neighboring artwork, atomically update lock-screen metadata and use a neutral fallback when artwork is unavailable.
- Optimized code and resources; complete six-language documentation, with the existing model archive available via the linked original release.

**验证 / Verification:** Xcode iOS 27.3 SDK 无签名 Release 构建成功，11 项模拟器核心回归通过；实际设备动画帧时间、锁屏封面、透明图标及模型输出仍待独立验证。 Unsigned Release build and 11 simulator core tests passed; physical-device validation pending.

**IPA SHA-256:** `c6fef2583251ce27ca49cc2857bac5e144ed8a0b6dacab917ec46419d1ed6572`.

## [1.0.21](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21) - 2026-12-24 (Build 21)

- 首次正式发布。支持本地歌曲、歌词与封面匹配、音乐触感、模型分轨及逐字对齐、深浅外观、六语文档。
- First public release: local music, lyric and artwork matching, multi-layer haptics, local model separation and lyric alignment, light/dark appearance and six-language documentation.

**IPA SHA-256:** `6ceb88434ccd0cb8d318e537794129a6e04d6be9653c06c80676eba5c0b333db`.
