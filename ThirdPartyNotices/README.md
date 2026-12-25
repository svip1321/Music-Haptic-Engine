# 开源来源、贡献者与许可 / Open-source provenance and licenses

本项目为 Music Haptic Engine，仅提供本地播放、公开歌词与封面匹配、音乐触感、本地模型处理和三个主页面及播放详情。以下区分当前保留的代码、技术参考与仅为保护原作者权利而保留的历史法律声明。感谢所有开源贡献者。

## 当前代码来源与技术参考 / Current sources and references

| 项目 / Project | 用途 / Relationship | 许可与原文 / License |
| --- | --- | --- |
| [Coda](https://github.com/Wow-CaiCai/Coda) | 派生播放器基础与保留的播放控件 / Inherited player foundation | AGPL-3.0-or-later, [LICENSE](../LICENSE) |
| [Kumone](https://github.com/missuo/kumone) | 派生基础的上游 / Upstream foundation | [LGPL-3.0](Kumone-LGPL-3.0.txt) |
| [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) | 本地音频解码与播放 / Local playback | [MIT notice](AudioStreaming.md) |
| [MeloX](https://github.com/youshen2/MeloX) | 全屏歌词、播放详情、歌词渲染、播放过渡及相关控件 / Lyrics and player details | [GPL-3.0-only notice](MeloX.md), [COPYING](../COPYING) |
| [BetterLyrics](https://github.com/jayfunc/BetterLyrics) | 流体背景与歌词视觉参考 / Visual reference | [Source notice](BetterLyrics.md) |
| [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper) | 匿名歌词与 KRC 解码 / Public lyrics and KRC | [Apache-2.0 notice](Lyricify-Lyrics-Helper.md) |
| [Beans-Music](https://github.com/XIaodou0416/Beans-Music) | 匿名词图元数据参考及保留法律出处 / Public metadata provenance | [MIT notice](Beans-Music.md) |
| [bodian-music-api](https://github.com/Mintcolour/bodian-music-api) | 公开歌词及搜索元数据 / Public lyrics and search | [AGPL-3.0 notice](Bodian.md) |
| QQ Music public protocol references | 公开歌词与封面匹配 / Public lyrics and artwork | [References and notices](QQMusicProtocolReferences.md) |
| [Lucide](https://github.com/lucide-icons/lucide) | 歌词相关图标 / Lyric controls | [ISC notice](Lucide.md) |
| [FFmpeg](https://github.com/FFmpeg/FFmpeg) | AudioStreaming 上游 MP4 重排参考 / MP4 restructuring reference | LGPL-2.1+, upstream notices |
| [ONNX Runtime 1.22.0](https://github.com/microsoft/onnxruntime) | 本地模型推理 / Local inference | [MIT](ONNXRuntime-1.22.0-LICENSE.txt), [Third-party notices](ONNXRuntime-1.22.0-ThirdPartyNotices.txt) |
| [Kim Vocal 2](https://github.com/KimberleyJensen/kmdx-net_music-source-separation), [UVR](https://github.com/Anjok07/ultimatevocalremovergui), [SOFA](https://github.com/qiuqiao/SOFA) | 分轨与逐发音对齐 / Separation and alignment | [模型权重许可核查 / Model license review](MODEL-LICENSE-REVIEW.md) |
| [Core Haptics](https://developer.apple.com/documentation/corehaptics) | 系统触感框架 / Apple SDK | Apple SDK |

新设计的主页、设置、协议、主题及新增联动动效属于本项目新增实现；上游全屏歌词/播放详情、播放器基础及实际保留控件按其源码出处和许可标注。

## 历史法律声明 / Historical legal notices

下列来源的旧功能不属于当前 App。仅保留原项目链接、版权和法律文本，不提供旧功能操作或接入说明。

- [Qishui-API、SodaM、libresoda、React 的历史法律声明](Qishui-API.md)。
- [NetEase 历史 MIT 版权声明](NeteasePlaybackLog.md)。
- 其他历史协议参考（仅出处）：[MakcRe/KuGouMusicApi](https://github.com/MakcRe/KuGouMusicApi)、[moli-lihuashi/Mineradio-Vision](https://github.com/moli-lihuashi/Mineradio-Vision)、[1970905901/kgka_Music_hl](https://github.com/1970905901/kgka_Music_hl)、[MeoProject/lx-music-api-server](https://github.com/MeoProject/lx-music-api-server)、[lyswhut/lx-music-mobile](https://github.com/lyswhut/lx-music-mobile)（Apache-2.0）、[jiajia2222/Moumusic](https://github.com/jiajia2222/Moumusic)（LGPL-3.0）、[chongya369/qqmusic-api-py](https://github.com/chongya369/qqmusic-api-py)、[zihe114514/qishui-reverse-report](https://github.com/zihe114514/qishui-reverse-report)、[Px-asen/Twilight-Echo-plugins](https://github.com/Px-asen/Twilight-Echo-plugins)、[Sparkle](https://github.com/sparkle-project/Sparkle)。这些不是当前 App 的功能或运行时依赖。
- 上游历史记录见 [v1.0.21 源码快照](https://github.com/svip1321/Music-Haptic-Engine/tree/v1.0.21)，当前版本仅保留实际项目说明和许可证。

## 许可证 / Licenses

完整 [LICENSE](../LICENSE)、[COPYING](../COPYING) 及本目录的第三方原始许可证均保留。继承、修改与组合的代码遵循其实际许可；代码许可并不自动授权模型权重、词典、音乐、歌词和封面的再分发。请参阅 [模型权重许可核查](MODEL-LICENSE-REVIEW.md)。
