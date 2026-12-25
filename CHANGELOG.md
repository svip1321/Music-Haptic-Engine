# Music Haptic Engine changelog

This log covers Music Haptic Engine itself. Historical upstream product releases are not releases of this application; see [upstream notices](ThirdPartyNotices/README.md).

## 1.0.29 - 2026-12-25 (Build 29; physical-device validation pending)
- 主题颜色首行，外观、语言随后；三行共享尾部字号、间距及箭头基准。
- 红色简名；琥珀橙更换为豆沙粉，旧选择迁移保留。
- 普通桌面图标底色跟随五种主题，Icon Composer 原白色线条、玻璃层保留；透明及着色模式由 iOS 控制。
- 锁屏下一首／上一首封面预热，标题和封面一次发布；无可用封面用中性占位，避免上一首的图片错误覆盖新歌曲。
- Align display/language selectors, replace amber with dusty rose, and persist migrated preferences; bundle original-glyph alternate icons and prepare system Now Playing artwork before track transitions.
- Unsigned Xcode Release and eleven simulator core regression tests passed. Actual lock-screen/frame timing and transparent icon appearance remain subject to real-device verification.
- IPA: 36,074,126 bytes. SHA-256: \`c6fef2583251ce27ca49cc2857bac5e144ed8a0b6dacab917ec46419d1ed6572\`.

## 1.0.28 - 2026-12-25 (local candidate)
- 区分真正后台与通知中心、控制中心的短暂失焦，避免返回时重复扫描歌曲、统计存储、重查每行模型缓存或重触发入场动画。
- Preserve visible motion through transient system overlays; defer actual background-only refresh and avoid duplicate library, storage and badge work.
- 流体背景原有配色、全屏歌词、播放条动画和模型功能保留；实际真机帧率仍需验证。
- 新增五种主题配色及左侧色块、右侧勾选；选择即时传递到主页、设置、协议、导航、存储色带和模型进度，无需重启。
- Added five persistent, live theme palettes with leading swatches and trailing selection checkmarks. Artwork backgrounds stay album-derived.
- Removed unreachable obsolete UI/debug implementations without changing retained controls or upstream attribution.
- Xcode Release and ten simulator logic regressions passed. Physical-device compositor performance remains unverified.
- IPA: 17,475,516 bytes. SHA-256: `7fb5a087d9d82645e58d68022fc457b68fbe9c17b81c4b4dc6f3cc17909251df`.

## 1.0.27 - 2026-12-25 (local candidate)
- 实体设备只使用系统音量，不叠加不可见的旧内部音量；修复 seek、快速切歌与暂停恢复时的增益状态，音频会话中断及硬件输出重置处理。
- Use system volume only on physical iOS devices; reconcile gain after decoder/seek transitions, hardware output and session interruption/reset recovery.
- 独立原子保存最近歌曲、播放位置与封面；即使旧队列无法恢复，也保留可验证的本地歌曲；冷启动保持暂停，手动封面优先。
- Atomic last-song/position checkpoint independent of full queue decoding; local artwork re-resolution and manual priority; remain paused on startup.
- Xcode Release and eight simulator logic tests passed. iPhone output and cold-start visual checks remain pending.
- IPA: 17,431,589 bytes. SHA-256: `e27ad6e1a3e125785877c8ba66630e1d5cd01b9cd70091fa1a201ec0b9a6899a`.

## 1.0.26 - 2026-12-25 (local candidate)
- 实际移除旧登录、账号、收藏、专辑管理、在线播放、平台远程签名及无用资源；保留主页、协议、设置、全屏歌词、流体背景、本地播放、歌词和封面匹配、触感及模型处理。
- Removed obsolete account, library-management, online-playback and remote-signing implementations and unused assets; retained local playback, anonymous lyric/artwork matching, haptics, model jobs, full-screen lyrics and fluid background.
- 累计包含 1.0.22–1.0.25 的诊断、六声道处理、菜单暂停/继续及演唱解耦修复。
- Xcode unsigned Release and five local simulator regression tests passed. Physical-device visual smoothness and model output still require testing.
- IPA: 17,408,717 bytes, 19.87% smaller than 1.0.25. SHA-256: `e5cacc6a1af8abcaa536683dd485a4944451ad3c5bdd15943497eed9fd29fc32`.

## 1.0.25 - 2026-12-24 (local candidate)
- 解耦 Kim 双轨演唱能力和歌词逐字对齐；录音、双轨、模型指纹及播放设备验证通过即可启用唱歌。补充演唱就绪诊断。
- Enable singing independently of lyric alignment when the verified local Kim pair is attached to the same recording and playback engine.
- Xcode unsigned Release and 20 readiness combinations passed; iPhone validation pending.
- IPA SHA-256: `64b0e2fe1346b592bbeff0f54f7ce0c1b4501fcc390f29514f512fffcd2e7789`.

## 1.0.24 - 2026-12-24 (local candidate)
- 切歌后仍按原歌曲的分轨任务显示暂停、暂停中与继续；断点安全恢复，避免重复触发。
- Song-specific separation pause/resume actions across context menus; 36 state combinations passed.
- IPA SHA-256: `0b03c4d782616c2a567749989953fa26d3e23ff55c251ef2357297d1febae219`.

## 1.0.23 - 2026-12-24 (local candidate)
- 支持多声道录音的模型专用立体声输入；正常播放保持原声道；原生长按菜单按歌曲操作和使用模型分组。
- Layout-aware downmix for model processing only; preserve normal multichannel playback; flatten model actions.
- Nine layouts and 2,319 numeric checks, six-channel FLAC decoding and three mixing regressions passed.
- IPA SHA-256: `7edcc2a84ecf2f8935f7123a024d4b82acbb5e89cbcb016cc3f74ce3fac228e8`.

## 1.0.22 - 2026-12-24 (local candidate)
- 提供真实分轨错误、音频格式、声道数、分段及缓存诊断，支持本机 JSON 日志导出。
- Preserve actual separation failures and bounded local diagnostics.
- IPA SHA-256: `ee633f4a6a18fd6cd28fb9ec9afa5715dfb91ddebf62a28dac5a1d84f5426794`.

## 1.0.21 - 2026-12-24 (public baseline)
- 独立的 Music Haptic Engine：本地文件、歌词和封面匹配、音乐触感、模型分轨与逐字对齐、浅色/深色主题、六语文档。
- Independent local music haptics, model processing, lyric and cover matching, light/dark appearance and six-language documentation.
- [Release v1.0.21](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21).
