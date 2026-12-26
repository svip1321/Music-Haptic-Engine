# Music Haptic Engine 更新日志 / Changelog

仅记录正式发布版本的实际功能与修复。 / Public releases and their actual changes.

## [1.0.42](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.42) - 2026-12-26 (Build 42)

### 功能与修复
- 修复首页封面点按切歌卡顿、白色半透明闪层与浅描边乱跳；封面、圆角、描边共享原生合成表面，保留原曲线与点击、长按交互。
- 修复两列卡片长短标题混排引起的错位；歌手信息、唱歌和歌词对齐状态图标使用稳定的行坐标与独立槽位，保留原生联动、呼吸和进度反馈。
- 优化切歌时音频引擎准备、旧音轨退役、音质读取与状态保存，减少主线程阻塞，保留原始音频声道、触感和播放控制。
- 修复从后台回前台及控制中心、通知中心返回时的画面跳变；减少重复刷新和过期动画重播，稳定设置页布局、滚动位置与主题选择弹窗，防止底部菜单被裁切。
- 修复全屏歌词底部唱歌、语言、歌词与设备路由图标位置跳变；唱歌滑杆采用原生合成并保留触摸和增益控制。右上防误触锁固定最右侧，保留锁扣开合及真实锁定，移除多余三点菜单。
- 修复切歌时流体背景闪黑：新 Metal 纹理准备完成前保留旧画面并连续融合，缺少封面时使用中性纹理。
- 冷启动先索引歌曲并解码首屏本地已保存封面，再显示卡片；真实无封面才出现色块，避免已有封面先闪占位。手动匹配结果优先，更新期间保留旧图至新图就绪。
- 自动歌词匹配优先 QQ 音乐，其次有效原始逐词或词组时间戳，最后网易云逐行歌词；封面独立优先 QQ、网易云及可用后备来源，保留手动匹配和已有结果。
- 自动匹配逐首连续进行，当前封面显示随主题及封面共同运动的原生菊花加载圈；首次允许网络、接入恢复或实际回前台后自动续匹配未完成项，无需重启。
- 准确识别原始逐字、逐词及短词组的完整时间戳，正确处理有效日语促音和源 YRC 行时长低报；完整歌词显示绿色呼吸圈并禁止重复对齐，Kim 人声分离仍独立可用，不改动原始词时间戳。
- 仅人声触感按歌词发音数约束，使用分离的人声轨道定位实际起音；词组可有多次发音，无歌词时按独立实际起音点震，不因持续音高变化或静音增加震动。
- 保留五种主题、系统透明图标、全屏歌词、流体背景及三页演示结构；App 名称、文件夹路径、原有手动匹配流程不变。

### Features and fixes
- Fix unnatural cover-switching motion, the extra translucent white press flash, and jumping hairline borders. Use one native compositing surface for artwork, corners and border while preserving the original timing curves, tap targets and long-press actions.
- Align paired home cards regardless of title length. Keep artist labels, singing and alignment badges in stable independent slots with native linked, breathing and progress feedback.
- Reduce main-thread work during switching by preparing audio, retiring old decks, inspecting audio quality and saving playback state asynchronously; preserve original channels, haptics and transport controls.
- Improve foreground recovery and notification/Control Center transitions by avoiding obsolete animation replays and redundant refreshes. Stabilize settings layout, scroll restoration and theme picker positioning to prevent bottom-edge clipping.
- Stabilize the full-screen lyric footer and audio-route presentation, with native singing-slider compositing and unchanged touch/gain control. Keep the anti-touch lock stationary at the far right and remove the redundant More menu.
- Prevent black flashes during fluid-background track changes by retaining the current Metal texture until the next is ready and blending continuously; use a neutral texture if artwork is missing.
- Decode existing first-screen local artwork before revealing the home cards on cold launch. Use a colored placeholder only when artwork is genuinely missing; preserve manual choices and the existing image until its replacement is decoded.
- Prioritize QQ Music for automatic lyrics, then genuine source word/group timing and finally NetEase line timing. Match artwork independently using QQ, NetEase and valid fallbacks while preserving manual and existing data.
- Match recordings serially without waiting for visual transitions. The active cover carries a native theme-colored spoke spinner; unfinished matching resumes after network permission, restored connectivity or a genuine foreground return.
- Recognize valid original word, character and group timings, including Japanese closures and corroborated underreported YRC line durations. Complete source timing shows the green breathing indicator and prevents redundant alignment while Kim vocal separation remains independently available.
- Constrain vocal haptics to lyric pronunciation counts and locate genuine attacks in the isolated vocal track. A timed phrase may contain several pronunciations; without lyrics, emit taps for distinct vocal attacks rather than sustained pitch changes or silence.
- Retain five themes, system clear icons, full-screen lyrics, fluid backgrounds and the three-page demonstration. App name, file paths and manual matching workflow remain unchanged.

**验证 / Verification:** Xcode iOS 27.3 SDK 无签名 Release 构建成功，54 项清洁核心回归及 4 项模拟器 UI 回归全部通过，额外两份真实原始逐词歌词识别验证通过。真实设备的刷新率、帧时间与模型运行速度仍受硬件和系统环境影响。 Unsigned Release build succeeded; 54 core, 4 simulator UI regressions and both original timed-lyrics checks passed. No claim of universal zero dropped frames.

**IPA SHA-256:** `0e6d9d951144fd68d1cfe10cc2782f5bf7d66e910e7dec407a4467a429b41f5d`.

原模型包沿用 [v1.0.21 Release](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21)，不重复分发。 / Reuse model archive from the original release; no additional weight redistribution.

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
