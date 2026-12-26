# Music Haptic Engine 1.0.42 — 源码核查 / Source review

2026-12-26 · Build 42 · 粗糙的鹿包（Clumsy Fawn）与 ChatGPT

## 累计修复 / Cumulative verification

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

See [CHANGELOG.md](CHANGELOG.md) for the corresponding English release notes and official release history.

## 构建与回归 / Build and regression

- Xcode iOS 27.3 SDK 无签名 Release 构建成功；Bundle ID 保持 com.lubao.musichapticspreview。54 项清洁核心回归与 4 项实际模拟器 UI 回归全部通过。
- 模拟器验证覆盖两次冷启动实际封面像素、自动匹配接力与短按和长按、固定右侧锁的三次开合及完整源时间戳歌词的菜单状态。额外两份原始逐词歌词输入通过完整性识别测试；这些输入不包含在源码或 IPA 中。
- 原生动画仍按系统和硬件刷新率运行，未设置固定 60Hz。模拟器结果不等同于物理 iPhone 帧率或绝对零掉帧保证。
- Unsigned Release build succeeded; 54 core and 4 end-to-end simulator UI regressions passed, plus two checks using original word-timed lyrics. Physical-device frame timing, actual network authorization and model runtime are separate verification concerns.

## 源码范围 / Source scope

- 公开源码保留独立本地音频与音乐触感演示、原三页、全屏歌词、流体背景及模型接入。现有设备和模拟器 ONNX Runtime、归属及许可证保留。
- 无商业歌曲、私人歌词或模型权重随代码分发；测试音频只使用既有合成信号和静音资源。No model weights or private audio/lyrics are bundled.

## 完整性 / Integrity
| File | Bytes | SHA-256 |
| --- | ---: | --- |
| Music-Haptic-Engine-Demo-1.0.42.ipa | 36,277,399 | 0e6d9d951144fd68d1cfe10cc2782f5bf7d66e910e7dec407a4467a429b41f5d |
| 触感引擎Models.zip / HapticEngine-Models.zip | 1,598,407,264 | aa3b146f665886ac02317f9c013d6a86d2fbb03bb0f72e06e7dcff053beef7d5 |

IPA ZIP integrity, identity, application version and high-refresh-rate setting checked. The model archive is not included; its previously verified matching aliases are documented only. Signing or repacking changes the checksum.

The seven README files retain all six language links, the supplied original HEIC screenshots and PNG copies, model fingerprints, attribution and licenses. Screenshot artwork and track names remain the rights holders' property.
 
## 许可证 / Licenses
LICENSE, COPYING and third-party notices retained. The exact redistribution permissions for individual Kim, UVR and SOFA weights/dictionaries have not all been verified. No weights are in this source archive or IPA. See [MODEL-LICENSE-REVIEW.md](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md). The public v1.0.21 model archive remains referenced, without additional weight redistribution.
