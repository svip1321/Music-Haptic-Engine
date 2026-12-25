# Music Haptic Engine 1.0.29 — 源码核查 / Source review

2026-12-25 · Build 29 · 粗糙的鹿包（Clumsy Fawn）与 ChatGPT

## 1.0.29 配色菜单、图标与锁屏封面
- 三个设置控件统一基准；5 个主题保留，红色简名、豆沙粉替代橙色，旧值可迁移。
- 检查编译包 CFBundleAlternateIcons 声明四个替代图标；五个 .icon 的原始 Pulse.png SHA-256 和图层定义完全一致，仅填充渐变变色。系统透明模式实机尚未验证。
- 封面预加载实际队列前三候选、上一首与当前歌曲；重复同曲保留媒体 artwork 对象，跨歌不携带上一首图。无法提供真实封面时发布本地占位，不是空 metadata；仅逻辑回归，不声称 iOS 实时帧率已实测。
- 11 项 simulator 核心测试通过，含配色持久化/迁移、图标映射及锁屏封面候选策略。

## 1.0.28 生命周期优化 / Lifecycle checks
- 真正后台才刷新目录和存储；短暂系统遮罩不触发文件扫描、播放器视觉时钟暂停、旧动画重复准入或 Metal 恢复重复呈现。
- 对原页、歌词、流体背景和播放条保留视觉状态。没有锁定固定刷新率；真机帧时间仍待验收。
- 删除实际不可达的旧收藏封面合成、无用关于页/旧群链接、Mac 调试窗口和旧曲库专用图标。保留已有真实上游来源、许可证及韩语音节尾音（coda 是语音学术语）。
- 五套主题配色由独立环境值传递，涉及原生 UIKit 图层着色的控件即时更新而不重建播放；淡/深配色测试及色带顺序测试通过。
- 十项模拟器逻辑回归通过，包括连续 50 轮遮罩及 50 轮真正后台逻辑测试。This tests lifecycle admission, not physical-device frame timing.

## 1.0.27 修复与回归 / Recovery fixes and regression
- 设备使用系统音量而非遗留内部增益。解码状态、seek 状态、音频会话中断及硬件输出恢复路径已核查；不改变系统音量或原录音。
- 本地最近播放快照独立写入，旧队列失效时只恢复本地歌曲，不恢复网络平台功能；封面保存后及时写入并重新定位容器缓存。
- Eight local simulator unit regressions passed, including volume policy, durable checkpoint roundtrip, corrupt queue recovery, remote metadata rejection, and existing local-only/model logic. Physical iPhone playback, hardware routes and cold-start cover display still need device validation.

## 1.0.26 基础清理 / Baseline cleanup
- 在独立源码副本使用 Xcode iOS 27.3 SDK 进行无签名 Release 编译，BUILD SUCCEEDED。Bundle ID 保持 com.lubao.musichapticspreview。
- 独立 iOS 模拟器运行 5 项回归，全部通过（本地队列、重复曲目与持久化、远程资产拒绝、六声道模型输入、独立演唱能力）。没有连接实体 iPhone；实际帧率、全屏歌词视觉和模型运行速度仍须真机验证。
- 保留全屏歌词、流体背景的真机渲染分支；仅为模拟器兼容性增加编译分支。保留刷新率自适应配置。
- Unsigned Release build and five local simulator regression tests succeeded. Physical-device haptics, animation timing and inference output remain unverified.

## 清理范围 / Cleanup scope
- 生产源码（Swift/C/Objective-C/headers）：423 → 232 files; 147,551 → 55,582 lines (62.33% reduction) compared with local 1.0.25.
- 删除无用登录、账号、收藏、专辑管理、在线播放与平台签名模块，以及不再使用的资源与平台功能。只保留主页、协议、设置及实际本地播放界面。保留歌词和封面匿名匹配、触感反馈、模型分轨和逐字对齐。
- 删除不参与 iOS 构建的 Catalyst 框架切片；保留设备/模拟器 ONNX Runtime 及其许可证。
- 部分底层通用播放器代码与历史法律声明保留；它们不代表本应用开放旧平台功能。旧版本原始项目和数据未改动。
- No model weights or user music are bundled. The remaining audio fixtures are existing synthetic test signals; a small silent status resource is used at runtime. The independent local playback admission tests reject remote assets.

## 完整性 / Integrity
| File | Bytes | SHA-256 |
| --- | ---: | --- |
| HapticEngine-1.0.29.ipa | 36,074,126 | c6fef2583251ce27ca49cc2857bac5e144ed8a0b6dacab917ec46419d1ed6572 |
| 触感引擎Models.zip / HapticEngine-Models.zip | 1,598,407,264 | aa3b146f665886ac02317f9c013d6a86d2fbb03bb0f72e06e7dcff053beef7d5 |

IPA ZIP integrity, identity, application version and high-refresh-rate setting checked. The model archive is not included; its previously verified matching aliases are documented only. Signing or repacking changes the checksum.

The seven README files retain all six language links, the supplied original HEIC screenshots and PNG copies, model fingerprints, attribution and licenses. Screenshot artwork and track names remain the rights holders' property.
 
## 许可证 / Licenses
LICENSE, COPYING and third-party notices retained. The exact redistribution permissions for individual Kim, UVR and SOFA weights/dictionaries have not all been verified. No weights are in this source archive or IPA. See [MODEL-LICENSE-REVIEW.md](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md). The public v1.0.21 baseline remains available. This Build 29 source update retains the earlier release; physical-device validation remains pending.
