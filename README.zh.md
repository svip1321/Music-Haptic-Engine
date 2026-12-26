# Music Haptic Engine

[🇨🇳 简体中文](README.zh.md) · [🇬🇧 English](README.en.md) · [🇯🇵 日本語](README.ja.md) · [🇰🇷 한국어](README.ko.md) · [🇪🇸 Español](README.es.md) · [🇫🇷 Français](README.fr.md)

> 让音乐不只被听见，也能被感受到。
>
> 版本：1.0.42（Build 42）｜发布者署名：粗糙的鹿包（Clumsy Fawn）与 ChatGPT（AI 开发与文档协作）

> 冷启动先索引本地歌曲并解码首屏已保存的封面，再显示歌曲卡片；真正无封面的歌曲才使用色块。原始逐词时间戳完整但行时长略短时，依据下一行时间验证并修正行边界，不改动任何原始逐词时间戳。全屏歌词只保留固定在右端的防误触锁，删除三点按钮及其菜单；自动匹配菊花圈、网络恢复和手动匹配保持原有行为。

> 自动匹配逐首连续接力；仅真实进行匹配的封面显示主题色原生进度圈。圈层与封面共享运动，平滑显隐、快速结束不闪圈，无逐帧 SwiftUI 刷新或固定刷新率；不影响点击和长按。

> 自动歌词匹配优先 QQ 音乐，同录音匹配失败时优先其他来源的真实逐字/词组时间戳，再选网易云逐行歌词。封面独立按 QQ、网易云及可靠后备来源检查可用图片；手动匹配保持原样。零时长促音和词组不误判为缺少原始时间戳，词组点震按实际起音分析。
>
> Music Haptic Engine（iOS 显示名：触感引擎）是一项音乐触感引擎代码、触觉体验及交互控制的技术演示。图形界面以用户导入的本地音频作为体验和验证触感的载体。应用不附带商业歌曲、歌词、封面或模型权重。本源码供审阅与开发使用。


在 **设置 → 显示与语言 → 主题颜色** 中选择烟紫（默认 `#907DB6`）、红色（`#EC4949`）、浅翠绿、雾蓝或豆沙粉。每个词条前显示对应色块，当前项右侧显示勾选。配色独立于深浅模式持久保存，主题控件及六类存储色带即时更新，不重启播放；专辑封面流体背景和状态语义颜色独立保留。


桌面图标使用内置的 Icon Composer 替代图标跟随主题，保留原白色线条与玻璃层，系统透明/着色模式仍由 iOS 控制。提前准备待播及上一首的本地封面，锁屏系统媒体信息在同一次更新中提供封面，无封面时提供中性占位。

## 应用截图

| 主页：本地音频素材与触感体验交互控制 | 设置：显示与语言、触感反馈（截图为日文界面） |
| --- | --- |
| <a href="docs/screenshots/home.png"><img src="docs/screenshots/home.png" width="300" alt="主页"></a> | <a href="docs/screenshots/settings.png"><img src="docs/screenshots/settings.png" width="300" alt="设置"></a> |

原始 HEIC（用户提供的原图）： [IMG_8431.HEIC](docs/screenshots/original/IMG_8431.HEIC) · [IMG_8432.HEIC](docs/screenshots/original/IMG_8432.HEIC)

图片仅用于展示 App 界面，截图中可见的专辑封面与歌曲名称归原权利人，不随源码提供独立封面或商业音乐；公开分发截图前请核对相应展示授权。

## 1. 项目要解决什么问题

触感引擎的核心不是音乐平台聚合，而是**把正在播放的音乐转换为具有音高、力度、节奏、发音位置与人声/伴奏层次的触觉反馈**。

- 无模型时，利用本地播放音频的 PCM 信号及歌词已有的时间信息驱动触感。
- 有正确的人声分离模型时，可以从录音分出人声，分层理解人声和伴奏，并生成用于唱歌模式的轨道。
- 有 SOFA 对齐模型时，可以把已知歌词与实际发音对齐，逐字/逐发音校准歌词触感，不把没有声学证据的字强行标记成已对齐。
- 触感输出通过 Apple Core Haptics 调度，随播放器真实时间运行，而非根据歌词页面滚动或视觉动画生成震动。

本项目面向本地音乐文件和本地模型。基础播放无需安装四种模型；公开歌词与封面检索是可选辅助功能。

## 2. 快速开始

1. 安装适用于自己设备并已正确签名的 IPA，首次打开并阅读应用使用协议。
2. 打开 iPhone 自带「文件」App → 浏览 → **我的 iPhone → 触感引擎**。
3. 将合法取得的本地音乐放入「音乐」文件夹。也可以回到 App，在主页长按占位块导入音乐。
4. 返回 App，音乐目录会扫描并展示可用的歌曲；空库默认显示八个占位，导入后不限于八首。
5. 点一首歌曲播放。在设置 → 触感反馈中开启音乐触感反馈，确认需要的人声、伴奏、律动三种控制。律动强度可选择弱、中、强。
6. 若需要人声分轨或逐字校准，先将对应的模型安装到「model」文件夹，再在设置 → 模型管理检查文件并自检。
7. 长按主页歌曲，可进行手动匹配歌词、匹配封面、生成 Kim 人声与伴奏，以及模型对齐。已经有歌词或封面时，也可以重新手动匹配。

请注意：原始音乐和歌词必须是你有权使用的文件。项目不分发测试商业歌曲，也不建议将个人购买的歌曲随源码发布。

**模型包下载：** 本版沿用初次发布的模型包，不必重复下载。前往 [v1.0.21 Release（模型包下载）](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21)，在 Assets 中选择 `HapticEngine-Models.zip`，核对第 2.1 节 SHA-256 后解压并按第 4 节导入。具体权重使用与再分发须遵守各自许可。

### 2.1 下载文件 SHA-256 完整性校验

下表的两个原始下载文件已在开发机重新计算 SHA-256，结果与发布者提供的指纹一致。请先完整下载，到文件所在目录运行以下命令，将输出的 64 位十六进制字符串与表中值逐字符比较（大小写不影响）。如果不一致，不要安装、解压或导入，应从可信发布者渠道重新取得文件。SHA-256 证明与可信指纹对应的字节一致，不等同于代码签名、作者认证或模型再分发授权；重新签名或重新压缩会改变哈希。模型包不随本源码分发，发行文件由发布者负责提供。模型解压后还应核对第 4 节的单个模型指纹。

| 文件 | 精确字节数 | SHA-256 |
| --- | ---: | --- |
| Music-Haptic-Engine-Demo-1.0.42.ipa | 36,277,399 | 0e6d9d951144fd68d1cfe10cc2782f5bf7d66e910e7dec407a4467a429b41f5d |
| 触感引擎Models.zip / HapticEngine-Models.zip | 1,598,407,264 | aa3b146f665886ac02317f9c013d6a86d2fbb03bb0f72e06e7dcff053beef7d5 |

模型压缩包两个文件名对应完全相同的内容。若下载 ASCII 名称 HapticEngine-Models.zip，请在命令中将原中文文件名替换为此名称；两者使用同一个 SHA-256。这些校验仅用于确认文件内容，发行文件是否可用以 Releases 页面实际列出的文件为准。

**macOS:**

```sh
shasum -a 256 "Music-Haptic-Engine-Demo-1.0.42.ipa" "触感引擎Models.zip"
```

**Linux:**

```sh
sha256sum "Music-Haptic-Engine-Demo-1.0.42.ipa" "触感引擎Models.zip"
```

**Windows PowerShell:**

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath "Music-Haptic-Engine-Demo-1.0.42.ipa", "触感引擎Models.zip"
```

## 3. 文件、运行路径与导入规范

### 3.1 唯一正确的用户可见目录

在 iOS 文件管理中：

    我的 iPhone/
      触感引擎/
        音乐/
          曲目.mp3
          曲目.lrc
          曲目.jpg
          其他目录/
            另一首.flac
        model/
          Kim_Vocal_2.onnx
          UVR_MDXNET_9482.onnx
          SOFA-zh.onnx
          SOFA-zh-config.json
          SOFA-ja.onnx
          SOFA-ja-config.json
          SOFA-ko.onnx
          SOFA-ko-config.json
          SOFA-en.onnx
          SOFA-en-config.json
          SOFA-en-dictionary.txt

「音乐」用中文，「model」用英文小写。模型直接放在 model 下，不要把整个下载压缩包外层的文件夹再套一层。没有使用的语言模型不必安装。请在文件 App 本地解压、等待拷贝完成后再自检；iCloud Drive 中未下载的文件并不等于已经放入 App 文稿。

### 3.2 iOS 沙盒内部目录

本应用独立 Bundle ID 为 com.lubao.musichapticspreview；安装后由系统分配容器 UUID，并不使用固定绝对路径，不应该硬编码 /var/mobile/... 下的 UUID。

| 用途 | 相对位置 |
| --- | --- |
| 用户音乐 | Documents/音乐 |
| 用户模型 | Documents/model |
| 播放器状态、应用持久数据 | Library/Application Support/com.lubao.musichapticspreview/ |
| 可重建的通用缓存 | Library/Caches/com.lubao.musichapticspreview/ |
| 对齐结果 | Documents/lyric/aligned/ |
| 分轨缓存 | Library/Caches/MusicSingingStems/ |
| 非持久临时处理数据 | 系统提供的 temporaryDirectory |

实际的文件路径实现位于 Core/Storage/HapticEnginePaths.swift、HapticEngineDirectories.swift、HapticEngineUserFolders.swift 和 Core/HapticEngineIdentity.swift。1.0.21 清除了旧播放器状态目录的回退读取和旧名称临时目录。App 只从自己的 model 目录加载模型，不兼容其他 App 的模型目录。

iOS 文件共享来自 Info.plist 中 UIFileSharingEnabled、LSSupportsOpeningDocumentsInPlace；如果尚未出现目录，请首次启动应用后返回文件 App，检查是否在「我的 iPhone」而不是 iCloud Drive 中。

### 3.3 音乐、歌词与封面

支持系统可解码的主流本地格式，例如 MP3、FLAC、WAV、AAC/M4A、ALAC、AIFF、CAF。某些 OGG、Opus、WMA、APE 容器是否可用依赖系统实际解码能力，不承诺仅凭扩展名即可播放。导入时保持源音频合法完整，避免误把下载未完成或加密容器当作普通音频。

音频可带原生标签和嵌入封面/歌词。相同基础文件名的 LRC 和图片可以一起放在音频旁。已有本地歌词和人工配对优先；在线自动配对为缺失内容补充，仍可长按重新匹配。自动配对按标题、歌手、版本、时长等验证，网络接口失败时保留本地数据，不自动下载音乐。

LRC 中的已有时间信息可以作为对齐的初始边界；模型输出经验证后用于更细粒度的逐字时间和触感。不能用纯粹改文件名的方法把不同录音的歌词和人声分轨混用。

## 4. 模型安装与验证

模型不在 IPA 内。程序会识别有限的已知模型版本，验证大小与 SHA-256；不是任意重命名的 ONNX/CKPT 都能执行。其他识别到的模型文件可以列出，但不代表支持推理。必须取得与下表匹配的模型及相应许可；如果来源提供了不同版本，不要以改文件名伪装兼容。

### 4.1 人声分离模型

| 模型 | 文件名 | 精确字节数 | SHA-256 |
| --- | --- | ---: | --- |
| Kim Vocal 2（默认，唱歌分轨指定使用） | Kim_Vocal_2.onnx | 66,759,214 | ce74ef3b6a6024ce44211a07be9cf8bc6d87728cc852a68ab34eb8e58cde9c8b |
| UVR 9482（可选对齐分离） | UVR_MDXNET_9482.onnx | 29,704,436 | f4f365207c56deb115bceedff3ad8fe98a751c745f9e370cecec6226b8b47184 |

Kim 可生成经核验的人声与伴奏；9482 为独立人声分离选择。歌词对齐的分离模型可单独选择，已有的 Kim 唱歌分轨不因切换而被替换。权重必须来源合法，文件清单与校验来自 MusicModelAssets.swift。可参阅 UVR 项目：https://github.com/Anjok07/ultimatevocalremovergui 。

### 4.2 SOFA 逐发音对齐模型

每种语言需要配套 ONNX 和 JSON 配置。英语额外需要独立发音词典。程序校验权重的 SHA-256、配置 SHA-256、配置字段及词表；用于识别已知歌词对应的发音对齐，不是听写或翻译任意音乐的通用 ASR。

| 语言 | 权重文件 | 配置文件 | 权重精确字节数 |
| --- | --- | --- | ---: |
| 中文 zh | SOFA-zh.onnx | SOFA-zh-config.json | 406,668,551 |
| 日语 ja | SOFA-ja.onnx | SOFA-ja-config.json | 406,664,911 |
| 韩语 ko | SOFA-ko.onnx | SOFA-ko-config.json | 406,665,951 |
| 英语 en | SOFA-en.onnx | SOFA-en-config.json | 406,660,751 |

| 语言 | 权重 SHA-256 | 配置 SHA-256 |
| --- | --- | --- |
| zh | 5991ed32ab0e04078afe387fa44fe98f0b5c0aef7c0004da5f8afa86040e9bb4 | ac298de968d2ed72f3939077caa83d512ae2a2cb57620dc01e22a9a944003473 |
| ja | 9a8539e9544b490285ffdccf8f4ebd24b6ad7923f104d49bfca07b6f901acad6 | 8b86841adf2abbd90fd80f875485b46a80453a2ffacb7797399e4b716e3a68eb |
| ko | 25560f98ffdc9bfb1d7127e8342482b9500c7d059ae83b00faa5fdb7fa8d364f | bcd30a3d38d6e10a207d50d90a0363892600429eca8c0f4a1a14755927443ec5 |
| en | df6f21baf49e6486b42526aed344672f4a3731092534f1050a4dccc557b8ae01 | de1ae854ce2425fce52c41b3386d0a1b0497742a2d4e8b6b2a94521512f38d95 |

英语词典 SOFA-en-dictionary.txt：3,377,531 字节，SHA-256 为 1b2a52ac559169196cb7cdfd3edcfe3947d37ec6a28a6ec281abac838331439c。配置文件必须为相应转换产物，不能用任何名称相同的 JSON 替代。参数由 schemaVersion、language、sampleRate、hopLength、scaleFactor、vocabularySize、phonemes 等描述。

参考 SOFA 原项目：https://github.com/qiuqiao/SOFA ；权重来源与相应许可证以各版本提供者为准。上游模型原格式不一定直接满足本项目的 ONNX 模型和词表契约。程序实际判定以 MusicModelRuntime.swift 和 MusicEnglishPronunciation.swift 为准。

### 4.3 自检、空间及常见错误

进入设置 → 模型管理 → 检查本地文件 → 分别执行本机推理自检。自检使用合成的数值测试输入，不播放歌曲；验证能否加载指定模型及基本推理输出，不等于已证明任意真实音乐都能准确对齐。

- 未找到模型：检查目录层级、精确文件名、文件是否已下载到本地。
- 缺少配置/词典：查看对应语言的必需文件是否同时存在。
- 文件大小或哈希不匹配：重新核对版本，不能绕过校验。
- 模型自检失败：查看诊断，核对正确的 ONNX 转换版本、运行时支持和文件完整性。
- 分离和对齐非常依赖内存、可用存储和设备性能。全四语权重约 1.63 GB（外加分离模型、配置、词典与分轨缓存）。建议保留额外充足空间。
- 对齐中断：允许暂停/继续，回前台按有效检查点继续；已确认的时间结果避免重复处理。关闭 App 可能使正在运行的任务停止，重新打开后检查任务及日志，不应承诺 iOS 无条件执行后台重推理。

## 5. 触感反馈的原理与源码接入

### 5.1 数据流

    合法本地音频 → 解码/播放器输出 PCM
              ├── 音频本身 → 能量、音高、音符/节奏与频谱特征
              ├── 歌词时间线 → 原始时间标记
              └── 可选 Kim/UVR 分离 → 人声/伴奏
                             └── SOFA 多语言发音对齐 → 校验逐字标记
                      ↓
       MusicReactiveHaptics：信号分析、层间优先级、队列、时间轴和恢复
                      ↓
       Apple Core Haptics：瞬态、连续模式、强度及锐度输出
                      ↓
             播放器真实媒体时钟，暂停/播放/拖动/中断统一同步

触感引擎的三种独立表现：
- 人声触感：依据实际歌词发音和可信对齐标记生成瞬态点震，利用本地音频分析补充起音校准。模型确认的未来标记优先；不会把未确认字直接当作声学证据。 人声分离完成后可直接分析已校验的独立人声轨，即使没有进行 SOFA 对齐也能产生点震；已有完整可信的逐字/逐词时间戳则沿用，不重复运行歌词对齐模型。无有效时间戳且无人声轨时仍采用混合信号的估算，不能等同于独立人声分析。 有歌词时以原始逐句发音单位数量约束点震，真实人声轨仅用于定位并校准实际起音；拖音、颤音和音高转变不增加次数。无歌词时跟随独立发声起点，纯静音不强制补震。普通逐行歌词在声学证据不足时保留不确定性，不冒充模型逐字确认。
- 伴奏触感：在有音频信号时分析音符、变化、节奏层次，生成与伴奏/音符有关的点震；纯音乐不依赖虚构歌词。
- 律动触感：连续细微触感，随音乐能量、节奏、频谱变化调整。三档弱/中/强分别为 0.40、0.65、1.00；与人声、伴奏控制分开，非简单固定 BPM 反复震动。

输出不是音频文件自身的震动轨，也不是把歌词动画直接映射成震动。系统马达的能力、路由、音频会话和 iOS 前后台限制共同决定实际输出。

### 5.2 接到自己的播放器：具体源码入口

本仓库不是已经打包好的独立通用 SDK，当前实现与 iOS 播放及数据结构协作。阅读位置均相对于 Sources/HapticEngineCore。

| 模块 | 主要文件 | 用途 |
| --- | --- | --- |
| 核心触感 | Core/Player/MusicReactiveHaptics.swift | 触感强度、模式、音高/节奏分析、时间线/游标、队列、Core Haptics 引擎、异常恢复 |
| 播放接入 | Core/Player/PlayerServiceIOS.swift | 挂接 PCM、实时媒体时钟、歌词标记、实际播放状态、设置、路由/中断 |
| 音频输出 | Core/Player/Streaming/AudioPlaybackDeck.swift 等播放器实现 | 音频解码/渲染、sampleSink 出口，播放器仍负责真正声音 |
| 模型入口 | Core/Player/MusicModelAssets.swift、MusicModelRuntime.swift | 已知模型清单、文件哈希、本地推理自检 |
| 歌曲对齐 | Core/Player/MusicSongModelAligner.swift、MusicAlignmentInference.swift、MusicLyricAlignmentWindow.swift | 人声切片、按语言发音、声学时间对齐、边界验证 |
| 分轨 | Core/Player/MusicSingingStems.swift | 人声/伴奏、缓存与录音/模型指纹、断点续算 |
| 对齐数据 | Core/Player/MusicAlignmentSidecar.swift、MusicAlignmentJobs.swift、ModelAlignmentDiagnostics.swift | 保存、增量任务、诊断 |
| 发音辅助 | MusicMandarinPronunciation.swift、MusicJapanesePronunciation.swift、MusicKoreanPronunciation.swift、MusicEnglishPronunciation.swift、MusicPronunciationAdaptation.swift、MusicRomanVocalization.swift | 多语言发音和输入归一化 |
| 用户配置 | Core/Storage/SettingsManager.swift、Features/Pages/SettingsView.swift | 触感启用、模式、律动强度、歌词校准 |
| 可视化 | Features/Player/NowPlayingView.swift、AppleMusicLyricsColumn.swift、KaraokeLyricLine.swift | 歌词展示与高亮，视觉不能成为触感时钟 |

具体移植步骤：

1. 在自己的 iOS App 中使用 Swift、AVFoundation 与 Core Haptics，并确认硬件 capabilitiesForHardware().supportsHaptics。先建立稳定的本地音频播放或渲染输出。
2. 将核心文件及它实际依赖的 PCM 消费者、数据结构、时钟、发音及缓存组件一起引入你的 target。不要只拷贝一个类后声称模型和触感可独立编译。保留必要许可证。
3. 在主 Actor 创建并持有一份 MusicReactiveHaptics，引擎生命周期不要跟着 SwiftUI body 每次重建。新录音挂入时调用 makeSampleSink(mediaClock:)；返回值是 @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void。将实际渲染的 PCM 缓冲和音频时间传给这个 sink。mediaClock 闭包须返回与真实媒体时间、录音和播放状态一致的 MusicLyricHapticCursor.Media，参考 PlayerServiceIOS 中 engine.sampleSink 的接线。
4. 设置 setEnabled、setIntensity、setMode、setMusicBedStrength；调用 setPlaying 时应依据真实播放器状态（正在输出、未缓冲、未 seek/拖动），不能只依据播放按钮外观。歌曲切换或卸载音频时使用 detach() 清理旧的 PCM、歌词时钟与触感。
5. 如果已有歌词时间，将对应录音的 MusicLyricHapticMark 集合及歌词 offset 通过 setLyricMarks(_:offset:instrumental:) 提交。纯音乐/不适用的歌词应按 instrumental 策略处理。
6. 可选人声/歌词模型：通过 MusicModelAssets 校验文件、MusicModelRuntime 检查本地推理、MusicSongModelAligner 执行录音和语言匹配；模型产生有效标记后，以 setModelLyricMarks(_:offset:after:) 更新未来触感时间，不能重播过去的点震。起音校准走 setCalibratedLyricMarks(_:after:)。
7. 连接音频会话的中断和恢复、输出路由变化以及前后台生命周期；参照 PlayerServiceIOS 的 setInterrupted、outputRouteDidChange、foregroundDidResume、recoverAfterOutputRouteIfPlaying 与 prepareForegroundManualResume 等调用。真实播放恢复再恢复触感，不通过强行唤醒马达绕开系统管理。
8. 实机测试至少覆盖：首次播放、纯音乐、无歌词、已对齐歌词、快速歌曲切换、暂停继续、seek、锁屏、耳机连接/断开、来电、后台回前台、低电量模式。避免在真机未验证前宣称零漏字、零延迟或零掉帧。

上述是本项目真实接口的接入说明，不是可直接复制粘贴且脱离依赖的 SDK 教程。应依据实际源文件调整自己的播放器类型及媒体时钟。模型 ONNX C 桥接和模型文件是可选的进一步集成，不是基础 PCM 触感的强制条件。

### 5.3 对齐质量、混合语言与复用

当前实现按录音和歌词指纹验证结果，对人声分离的中间数据进行缓存；Kim 唱歌轨道与 SOFA 对齐状态是独立标识。模型对齐按已知发音、声学证据、可信边界选择时间；混合语言采用发音层适配，不擅自修改原显示歌词。没有形成可信路径的片段使用原有时标或标记无法判断，不应为了好看的完成率捏造已对齐结果。独立音频分轨输出需校验录音指纹和分离模型指纹，避免误用同名不同版歌曲。

歌手名称后的两类状态分别显示分轨生成进度与歌词模型对齐进度。与当前录音匹配的 Kim 人声、伴奏双轨校验通过且本地播放引擎就绪后即可启用唱歌模式，不要求先完成歌词对齐。

## 6. 设置、诊断与隐私

- 支持本地播放及用户主动导入；歌曲数量不局限于主页空槽。
- 设置提供主题和语言，深浅色跟随系统或主动切换，界面包含简体/繁体中文、英文、日语、韩语、法语、德语、西班牙语、葡萄牙语、俄语。
- 全屏歌词默认 A 模式（有外语原文时），仅存在中文轨道时使用可用轨。可手动切换文/A/双语/罗马音等歌曲实际提供的选项。手动选择保留。
- 歌词对齐日志记录模型、阶段、原因、证据、成功与失败、时间来源及行/字信息，支持导出结构化 JSON；历史原始字段、原歌词和时间数据不会因界面语言改变而重写。
- 人声模型和歌词对齐均本地推理。网络配对歌词/封面时会发送必要的查询信息给对应服务；离线或网络失败不等于本地播放失效。请不要上传未经授权的数据或包含私人信息的完整诊断日志。
- 存储进度分为本地歌曲、音频处理缓存、图片缓存、其他缓存、模型文件、应用数据六类；模型和分轨往往远大于 IPA。删除缓存不等同删除原音频，不要误删 model 或音乐目录。
- 不强制锁定 60Hz；视觉采用原生展示和 Core Animation 时间插值，自适应屏幕与系统能力。代码几何/用例通过不能证明实机 120Hz 或零丢帧。系统热状态、后台、显示刷新率和模型运算均可能影响实际体验。

## 7. 编译与开发

- 使用 macOS 与 Xcode。当前发行版在 Xcode 的 iOS 27.3 SDK 环境以 Release 配置构建；设备兼容以实际部署目标、系统 API 和功能可用性为准。
- 打开 ios/MusicHapticEngine.xcworkspace，选 MusicHapticEngine Scheme。
- 产品为 HapticEngine.app，Bundle ID 由 Config/AppIdentity.xcconfig 定义。可选择自己的开发签名和设备，不要复制他人的签名凭据。
- 构建参数 MHE_APP_NAME / MHE_BUNDLE_IDENTIFIER 定义显示名称及 Bundle ID。本应用显示名为触感引擎；开发 Bundle ID 可使用独立 .dev。请不要提交个人令牌、私有凭证或设备信息。
- 编译后按需要签名、安装。Release 生成的未签名 IPA 不会自动取得 Apple 签名服务或 App Store 发布权限。
- 模型及歌曲不是 Package 或 IPA 编译资源，必须由使用者依据第 3、4 节导入。
- 回归测试位于 Tests，已验证的构建与测试结果集中记录于 [CHANGELOG.md](CHANGELOG.md)。实际设备性能与模型输出仍需独立验收。

本项目保留主页、协议和设置三个主页面，以及本地文件导入播放、匿名歌词与封面匹配、模型处理、全屏歌词和流体背景。模型权重由用户独立导入。详见 [源码核查记录](SOURCE-REVIEW.md)。

## 8. 原创技术与版权说明

**© 2026 粗糙的鹿包 / Clumsy Fawn**。本项目中的经证实新增原创程序代码、原创图形和交互动效表达、原创技术文档，依法享有相应著作权。项目署名同时记载 ChatGPT 的 AI 开发及文档协作，不将此表述为 ChatGPT 对第三方权利或本项目的独占权利，也不表示 OpenAI 对项目提供背书。以下按项目核心程度列出原创开发贡献（仅针对本项目新增实现，不据此主张通用算法、模型、Apple 系统框架或既有第三方实现的独占权利）：

1. 音乐触感信号与节奏映射：PCM 音频分析与触感强度、锐度、音符节奏、能量峰谷的映射实现；人声点震、伴奏触感、连续律动的独立控制与多层组合。
2. 发音与触感时间同步：逐发音触感标记、歌词起音校准、时间线更新、待执行瞬态调度、播放时间和触感时钟统一，以及无歌词/纯音乐的触感策略。
3. 触感引擎的运行与恢复：音频输出态门控、暂停/继续、seek、音频中断、输出路由变化、前后台恢复、待执行触感队列与已确认标记的生命周期管理。
4. 本地模型整合与对齐扩展：分离模型版本/哈希验证、SOFA 四语模型配置整合、多语言发音输入适配、跨行边界验证、未确认声学结果的精确诊断、有效时间标记保存及增量处理。
5. 人声/伴奏分轨的缓存与复用：录音与分离模型 SHA-256 指纹、分轨校验、独立对齐/分离状态、文件管理和检查点策略。
6. 独立应用的新界面、图标与交互：本地曲库卡片、主题颜色、原有图标上的独立分层效果、三档律动原生圆环/文字联动、存储分类可视化、多语言界面以及应用协议和诊断展示。
7. 原创项目说明、回归用例、开发文档与新增源码；以实际文件内容、版本历史和修改记录为归属证据。

以上并非专利声明、软件著作权登记证明或对已有开源代码的权利转移。HapticEngine 是独立产品和运行身份，目前仓库仍包含从已有开源播放器衍生及复用的源码。其原作者/贡献者的版权、许可和必要通知继续保留，不将第三方代码标为本方独创。

### 开源及第三方许可

当前源码整体许可文件 LICENSE（GNU AGPL-3.0-or-later）、COPYING、ThirdPartyNotices/ 等为许可依据；分发源码、修改版本、可执行文件时须遵循实际适用的许可条件。必要的原始授权、版权、修改说明及许可证不得因此被删除。原有播放器基线涉及 Coda（Wow-CaiCai 及贡献者）和 Kumone（missuo 及贡献者）等，参见第三方许可目录。该说明不意味着其作者参与本项目新增触感开发或对项目背书。

Apple Core Haptics、AVFoundation、SwiftUI、UIKit、Metal 等是 Apple 平台技术。ONNX Runtime 是外部推理框架；项目使用 1.22.0 XCFramework。本源码审阅包已补入 Microsoft 官方 v1.22.0 标签的 [LICENSE](ThirdPartyNotices/ONNXRuntime-1.22.0-LICENSE.txt) 与 [ThirdPartyNotices](ThirdPartyNotices/ONNXRuntime-1.22.0-ThirdPartyNotices.txt)，公开发布前仍须核实具体二进制来源及所有依赖的许可，不能只用“开源”二字替代。参考 https://github.com/microsoft/onnxruntime 。

Kim Vocal 2、UVR 9482、SOFA 权重、发音词典及其他第三方模型不属于本方原创模型；转换或接入不自动取得原模型版权。各模型/词典需分别核对原许可与再分发条件。外部音乐、歌词、封面和平台名称权利归各自权利人所有；本项目不转授使用权。

保留源码中已有的 LICENSE、COPYING 与 ThirdPartyNotices；ONNX Runtime 官方版本标签许可与通知已附，但具体二进制的来源及授权范围仍须审核。所有列举模型权重的再分发许可证均尚未逐个核实，不在源码包或 IPA 中分发权重。[模型权重许可核查记录](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) 说明了公开证据和未核实事项。禁止将商业音乐、平台账号、密钥或私人诊断数据提交到公开 GitHub 仓库。

## 9. 反馈与问题定位

提交问题时建议附上 App 版本/Build、设备系统版本、是否开启触感、实际音乐格式（不要附无权分发的录音）、模型文件校验结果、对齐日志中对应原因、操作步骤和录屏。动效问题请注明页面、操作（点按/滚动/返回/通知栏恢复）、主题、语言、是否有音乐正在播放或模型后台运行。这样有利于定位代码和真实播放状态，避免按某首歌专门写过拟合规则。

---

开发者主页：https://github.com/svip1321

## 10. 上游项目、技术来源与许可

以下项目为本项目的播放器、界面、歌词和模型处理提供了基础或参考。保留原作者与适用许可；新开发的触感、模型接入及交互动效与继承、改编部分分别说明。模型代码许可不等于权重再分发授权。

**界面贡献范围：** 本项目新设计的主页、设置、协议、主题及新增联动动效属于本项目新增实现；全屏歌词/播放详情保留了上游歌词渲染、播放器结构和过渡等改编。小播放条等保留控件也有上游实现或参考，按源码出处和许可注明，不将上游署名扩大为对本项目独立设计的权利主张。

| 项目 | 用途 / 关系 | 许可或核查状态 |
| --- | --- | --- |
| [Coda](https://github.com/Wow-CaiCai/Coda) | 原播放器代码基础及保留的播放控件（派生） | AGPL-3.0-or-later |
| [Kumone](https://github.com/missuo/kumone) | 派生基础的上游 | LGPL-3.0 |
| [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) | iOS 音频播放（集成） | MIT |
| [MeloX](https://github.com/youshen2/MeloX) | 全屏歌词/播放详情的歌词渲染与过渡（改编），另有保留控件参考 | GPL-3.0-only |
| [BetterLyrics](https://github.com/jayfunc/BetterLyrics) | 流体背景视觉（参考） | 参见上游通知 |
| [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper) | 歌词匹配与解码（集成/参考） | Apache-2.0 |
| [Beans-Music](https://github.com/XIaodou0416/Beans-Music) | 匿名词图元数据协议（改编） | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) | 图标（参考/改编） | ISC |
| [Kim Vocal 2](https://github.com/KimberleyJensen/kmdx-net_music-source-separation) | 人声与伴奏分离 | 精确模型权重再分发未核实 |
| [Ultimate Vocal Remover (UVR)](https://github.com/Anjok07/ultimatevocalremovergui) | 分离模型参考 | MIT (GUI); 精确模型权重再分发未核实 |
| [SOFA](https://github.com/qiuqiao/SOFA) | 逐发音对齐 | 精确模型权重再分发未核实 |
| [ONNX Runtime 1.22.0](https://github.com/microsoft/onnxruntime) | 本地推理 | MIT |
| [Apple Core Haptics](https://developer.apple.com/documentation/corehaptics) | 系统触感框架 | Apple SDK |

完整历史来源与许可见[第三方索引](ThirdPartyNotices/README.md)；四语模型的具体文件与权重再分发边界见[权重许可核查](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md)。历史记录不代表当前 App 提供的功能。

### 致每一位开源贡献者

每一行被无私分享的代码，都可能成为另一个梦想的起点。Music Haptic Engine 能够走到今天，离不开那些素未谋面、却愿意将自己的智慧与热爱分享给世界的人。

感谢每一个上游项目，感谢每一位维护者与贡献者。是你们让我们站在前人的肩膀上，将对音乐的热爱变成指尖能够感受到的温度。

愿这份开源精神继续传递，让音乐不止被听见，也能被感受到。
