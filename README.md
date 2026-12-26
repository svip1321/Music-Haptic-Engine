# Music Haptic Engine

[🇨🇳 简体中文](README.zh.md) · [🇬🇧 English](README.en.md) · [🇯🇵 日本語](README.ja.md) · [🇰🇷 한국어](README.ko.md) · [🇪🇸 Español](README.es.md) · [🇫🇷 Français](README.fr.md)

> Let music be felt, not just heard.
>
> Version: 1.0.42 (Build 42) | Publisher credits: 粗糙的鹿包 (Clumsy Fawn) and ChatGPT (AI development and documentation collaboration)

> On cold launch, the home grid waits for the first visible local covers to be decoded; colored placeholders are used only for recordings without artwork. Valid source word timestamps may reconcile an underreported line duration when corroborated by the next line, without changing any original word times. Full-screen lyrics retain only the stationary rightmost touch lock; the More button and its menu are removed. Automatic matching, network recovery and manual matching retain their existing behavior.

> Automatic metadata matching proceeds one recording at a time without waiting for visual transitions. Only the actively matching cover shows a theme-colored native progress ring, sharing the cover transform with smooth retargeted reveal/hide. No per-frame SwiftUI updates or fixed refresh-rate setting; taps and long presses remain independent.

> Automatic lyric matching prefers QQ Music, then genuine original word/group timings from other matching sources, then NetEase line-synchronized lyrics. Artwork is matched independently, trying usable images from QQ, NetEase and reliable fallbacks; manual matching is unchanged. Valid zero-duration Japanese closures and timed groups no longer lose original-coverage status; grouped haptic accents follow observed vocal attacks.
>
> Music Haptic Engine is a technical demonstration of the music-haptics implementation, tactile experience, interactive controls and integration (iOS display name: 触感引擎). The graphical interface uses local audio as the medium for experiencing and testing haptics. Commercial recordings, lyrics, artwork and model weights are not bundled. These sources are for review and development.


In **Settings → Display & Language → Theme Color**, choose Smoky Purple (default `#907DB6`), Red (`#EC4949`), Soft Jade, Mist Blue or Dusty Rose. The swatch appears before each name, with a check next to the selected option. The selection is saved, works independently of light/dark appearance, and updates theme-bound controls and storage-band colors without restarting playback. Album-art fluid backgrounds and semantic status colors remain independent.


The Home Screen icon follows the selected color through bundled alternate Icon Composer icons; the original white glyph, glass layers and system-controlled clear/tinted appearance are retained. For local playback, upcoming and previous track covers are prepared in advance and system Now Playing metadata always includes a cover or neutral placeholder.

## App screenshots

| Home: local audio and haptic interaction controls | Settings: display and language, haptic feedback (Japanese interface in this screenshot) |
| --- | --- |
| <a href="docs/screenshots/home.png"><img src="docs/screenshots/home.png" width="300" alt="Home"></a> | <a href="docs/screenshots/settings.png"><img src="docs/screenshots/settings.png" width="300" alt="Settings"></a> |

Original HEIC files supplied by the publisher: [IMG_8431.HEIC](docs/screenshots/original/IMG_8431.HEIC) · [IMG_8432.HEIC](docs/screenshots/original/IMG_8432.HEIC)

The screenshots demonstrate the app interface. Visible album artwork and track names belong to their respective rights holders; no separate covers or commercial music are included. Confirm the applicable display rights before public redistribution of screenshots.

## 1. What problem does the project solve?

The core of Music Haptic Engine is not music platform aggregation, but **transforming the music that is playing into tactile feedback that reflects pitch, intensity, rhythm, pronunciation timing, and the layers of vocals and accompaniment**.

- Without models, haptics are driven by the PCM signal of locally played audio and any existing timing information in the lyrics.
- With the correct vocal separation model, vocals can be isolated from the recording, vocals and accompaniment can be analyzed in layers, and tracks can be generated for singing mode.
- With a SOFA alignment model, known lyrics can be aligned with the actual pronunciation, calibrating lyric haptics per character or pronunciation unit rather than forcibly marking units without acoustic evidence as aligned.
- Haptic output is scheduled through Apple Core Haptics and follows the actual playback time, rather than generating vibrations based on scrolling lyrics or visual animations.

The project is designed for local music files and local models. Basic playback does not require all four language models. Public lyric and artwork lookup are optional auxiliary features.

## 2. Quick start

1. Install an IPA that is suitable for your device and properly signed. Open the app for the first time and read its terms of use.
2. Open the built-in Files app on your iPhone → Browse → **On My iPhone → 触感引擎**.
3. Put legally obtained local music into the “音乐” folder. Alternatively, return to the app and long-press an empty slot on the home page to import music.
4. Return to the app. The music directory will be scanned and available songs shown. An empty library displays eight placeholders by default, but imports are not limited to eight songs.
5. Tap a song to play it. Go to Settings → Haptic Feedback, enable music haptics, and select the vocal, accompaniment, and rhythmic haptic controls you want. Rhythmic intensity can be set to Low, Medium, or High.
6. If you need vocal separation or per-character alignment, first install the relevant models in the “model” folder, then go to Settings → Model Management to check your files and perform self-tests.
7. Long-press a song on the home page to manually match lyrics or artwork, generate Kim vocal and accompaniment tracks, or run model alignment. Even if lyrics or artwork already exist, you can manually match them again.

Please note: the original music and lyrics must be files you have the right to use. The project does not distribute commercial test songs and does not recommend publishing personally purchased songs together with the source code.

**Model archive:** This version reuses the original model archive. No repeat download is needed if you already have it. Open [v1.0.21 Release (model archive)](https://github.com/svip1321/Music-Haptic-Engine/releases/tag/v1.0.21), select `HapticEngine-Models.zip` under Assets, verify the SHA-256 in Section 2.1, then extract and import as explained in Section 4. Use and redistribution of individual weights remain subject to their respective licenses.

### 2.1 Download integrity verification (SHA-256)

The SHA-256 digests of the two original download files below were recalculated on the development machine and match the fingerprints provided by the publisher. Complete the downloads, run the following commands in the containing directory, and compare the 64-character hexadecimal output character by character with the table (case does not matter). If a digest differs, do not install, extract, or import the file; obtain it again through a trusted publisher channel. SHA-256 establishes byte equality with a trusted reference, not code signing, author authentication, or permission to redistribute models; signing again or repacking changes the digest. The model archive is not distributed with this source package; the publisher is responsible for providing release assets. After extracting the model archive, also verify the individual model fingerprints in section 4.

| File | Exact bytes | SHA-256 |
| --- | ---: | --- |
| Music-Haptic-Engine-Demo-1.0.42.ipa | 36,277,399 | 0e6d9d951144fd68d1cfe10cc2782f5bf7d66e910e7dec407a4467a429b41f5d |
| 触感引擎Models.zip / HapticEngine-Models.zip | 1,598,407,264 | aa3b146f665886ac02317f9c013d6a86d2fbb03bb0f72e06e7dcff053beef7d5 |

The two model-archive filenames refer to identical file contents. If you download the ASCII-named HapticEngine-Models.zip, substitute that filename in the commands below; both use the same SHA-256. These checks verify file contents only; availability of release assets is determined by the files actually listed on the Releases page.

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

## 3. Files, runtime paths, and import requirements

### 3.1 The correct user-visible directory structure

In the iOS Files app:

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

The music folder name must be the Chinese “音乐”, while “model” must use lowercase English. Place models directly in model; do not leave an extra outer directory from the downloaded archive. Unused language models do not need to be installed. Extract files locally in the Files app and wait for copying to finish before running self-tests. Files in iCloud Drive that have not been downloaded are not yet in the app's Documents directory.

### 3.2 Internal iOS sandbox directories

The app has its own Bundle ID, com.lubao.musichapticspreview. After installation, iOS assigns it a container UUID; it does not use a fixed absolute path. Do not hardcode a UUID under /var/mobile/....

| Purpose | Relative location |
| --- | --- |
| User music | Documents/音乐 |
| User models | Documents/model |
| Player state and persistent app data | Library/Application Support/com.lubao.musichapticspreview/ |
| Rebuildable general cache | Library/Caches/com.lubao.musichapticspreview/ |
| Alignment results | Documents/lyric/aligned/ |
| Stem separation cache | Library/Caches/MusicSingingStems/ |
| Non-persistent temporary processing data | System-provided temporaryDirectory |

The actual file path implementations are in Core/Storage/HapticEnginePaths.swift, HapticEngineDirectories.swift, HapticEngineUserFolders.swift, and Core/HapticEngineIdentity.swift. Version 1.0.21 removed fallback reads from the old player state directory and temporary paths with old names. The app loads models exclusively from its own model directory and does not support model directories belonging to other apps. Legacy project identifiers are not runtime paths.

iOS file sharing is enabled by UIFileSharingEnabled and LSSupportsOpeningDocumentsInPlace in Info.plist. If the directory does not appear, open the app for the first time, return to Files, and check “On My iPhone” rather than iCloud Drive.

### 3.3 Music, lyrics, and artwork

The app supports mainstream local formats that the system can decode, such as MP3, FLAC, WAV, AAC/M4A, ALAC, AIFF, and CAF. Whether certain OGG, Opus, WMA, and APE containers work depends on actual system decoding capability; a file extension alone does not guarantee playback. Import lawful, complete source audio rather than mistaking incomplete downloads or encrypted containers for normal audio files.

Audio may contain native tags, embedded artwork, and embedded lyrics. An LRC file and image with the same base filename can be placed alongside the audio. Existing local lyrics and manual matches take priority; online automatic matching supplements missing content, and you can still long-press to match again. Automatic matches are verified by title, artist, version, duration, and other information. If the network interface fails, local data is retained and music is not downloaded automatically.

Existing timing information in LRC lyrics can serve as the initial alignment boundaries. Validated model output provides more granular per-character timing and haptics. Do not mix lyrics and vocal stems from different recordings simply by renaming files.

## 4. Installing and validating models

Models are not included in the IPA. The app recognizes a limited set of known model versions and verifies each file's size and SHA-256. Not just any renamed ONNX or CKPT file can be executed. Other recognized model files may be listed without being supported for inference. Obtain models matching the tables below along with the corresponding permissions. If a source provides a different version, do not rename it to disguise incompatibility.

### 4.1 Vocal separation models

| Model | Filename | Exact byte count | SHA-256 |
| --- | --- | ---: | --- |
| Kim Vocal 2 (default; designated model for singing-mode stems) | Kim_Vocal_2.onnx | 66,759,214 | ce74ef3b6a6024ce44211a07be9cf8bc6d87728cc852a68ab34eb8e58cde9c8b |
| UVR 9482 (optional separation model for alignment) | UVR_MDXNET_9482.onnx | 29,704,436 | f4f365207c56deb115bceedff3ad8fe98a751c745f9e370cecec6226b8b47184 |

Kim can generate verified vocals and accompaniment; 9482 is a separate vocal separation option. The separation model for lyric alignment can be selected independently, and switching models does not replace existing Kim singing stems. Weights must come from lawful sources. File inventories and validation come from MusicModelAssets.swift. For reference, see the UVR project: https://github.com/Anjok07/ultimatevocalremovergui .

### 4.2 SOFA pronunciation-level alignment models

Each language requires the matching ONNX model and JSON configuration. English additionally requires a separate pronunciation dictionary. The app checks the SHA-256 of the weights and configuration, the configuration fields, and the vocabulary. Its purpose is to align the pronunciations corresponding to known lyrics, not to serve as a general-purpose ASR system for transcribing or translating arbitrary music.

| Language | Weight file | Configuration file | Exact weight byte count |
| --- | --- | --- | ---: |
| Chinese zh | SOFA-zh.onnx | SOFA-zh-config.json | 406,668,551 |
| Japanese ja | SOFA-ja.onnx | SOFA-ja-config.json | 406,664,911 |
| Korean ko | SOFA-ko.onnx | SOFA-ko-config.json | 406,665,951 |
| English en | SOFA-en.onnx | SOFA-en-config.json | 406,660,751 |

| Language | Weight SHA-256 | Configuration SHA-256 |
| --- | --- | --- |
| zh | 5991ed32ab0e04078afe387fa44fe98f0b5c0aef7c0004da5f8afa86040e9bb4 | ac298de968d2ed72f3939077caa83d512ae2a2cb57620dc01e22a9a944003473 |
| ja | 9a8539e9544b490285ffdccf8f4ebd24b6ad7923f104d49bfca07b6f901acad6 | 8b86841adf2abbd90fd80f875485b46a80453a2ffacb7797399e4b716e3a68eb |
| ko | 25560f98ffdc9bfb1d7127e8342482b9500c7d059ae83b00faa5fdb7fa8d364f | bcd30a3d38d6e10a207d50d90a0363892600429eca8c0f4a1a14755927443ec5 |
| en | df6f21baf49e6486b42526aed344672f4a3731092534f1050a4dccc557b8ae01 | de1ae854ce2425fce52c41b3386d0a1b0497742a2d4e8b6b2a94521512f38d95 |

English dictionary SOFA-en-dictionary.txt: 3,377,531 bytes; SHA-256 is 1b2a52ac559169196cb7cdfd3edcfe3947d37ec6a28a6ec281abac838331439c. The configuration file must be the corresponding conversion output, not an arbitrary JSON file with the same name. Its parameters are described by schemaVersion, language, sampleRate, hopLength, scaleFactor, vocabularySize, phonemes, and related fields.

See the original SOFA project: https://github.com/qiuqiao/SOFA . Weight sources and their associated licenses are determined by the provider of each version. The upstream model's original format may not directly meet this project's ONNX model and vocabulary contract. The app's actual validation is defined by MusicModelRuntime.swift and MusicEnglishPronunciation.swift.

### 4.3 Self-tests, storage, and common errors

Go to Settings → Model Management → Check Local Files, then perform the local inference self-tests. Self-tests use synthetic numerical test inputs rather than playing songs. They verify whether the specified models can load and return basic inference output; they do not establish that all real music can be aligned accurately.

- Model not found: check the directory hierarchy, exact filename, and whether the file has been downloaded locally.
- Missing configuration/dictionary: check that all files required for the relevant language are present.
- File size or hash mismatch: check the version again; do not bypass validation.
- Model self-test failure: inspect diagnostics and verify the correct ONNX conversion version, runtime support, and file integrity.
- Separation and alignment depend heavily on memory, available storage, and device performance. Weights for all four languages total approximately 1.63 GB (plus the separation models, configuration, dictionary, and stem caches). Keep sufficient additional free space.
- Alignment interruption: tasks can be paused and resumed, and may resume from valid checkpoints when returning to the foreground. Confirmed timing results are not processed unnecessarily. Closing the app may stop a running task; inspect tasks and logs after reopening rather than assuming iOS can execute intensive inference unconditionally in the background.

## 5. How haptic feedback works and how to integrate the source code

### 5.1 Data flow

    Lawful local audio → Decoder/player PCM output
              ├── Audio itself → Energy, pitch, notes/rhythm, and spectral features
              ├── Lyric timeline → Original timing markers
              └── Optional Kim/UVR separation → Vocals/accompaniment
                             └── SOFA multilingual pronunciation alignment → Validated per-character markers
                      ↓
       MusicReactiveHaptics: Signal analysis, layer priorities, queues, timeline, and recovery
                      ↓
       Apple Core Haptics: Transient and continuous patterns, intensity, and sharpness output
                      ↓
             Actual player media clock, synchronized across pause/play/seeking/interruption

Music Haptic Engine has three independent effects:
- Vocal haptics: generate transient taps from actual lyric pronunciation and credible alignment markers; use local audio analysis to supplement onset calibration. Future model-confirmed markers take priority; unconfirmed units are not treated as acoustic evidence. A verified isolated vocal track can provide tap haptics even without SOFA alignment. Complete and credible source word timings are retained rather than rerunning alignment. Without valid timings or isolated vocals, the mixed-signal estimate remains a fallback, not equivalent to vocal isolation. When lyrics exist, constrain vocal taps to each original line's pronunciation-unit count, using acoustic evidence in the vocal track to locate onsets. Held notes, vibrato and pitch turns do not add taps. Without lyrics, follow independent vocal starts. Never fabricate a tap in silence or claim model-verified word timing for uncertain acoustic estimates.
- Accompaniment haptics: when an audio signal is available, analyze notes, changes, and rhythmic layers to generate taps related to the accompaniment or notes. Instrumental music does not rely on fabricated lyrics.
- Rhythmic haptics: continuous subtle tactile feedback that follows changes in musical energy, rhythm, and spectrum. Low, Medium, and High correspond to 0.40, 0.65, and 1.00, respectively. This is controlled separately from vocals and accompaniment, not merely repetitive vibrations at a fixed BPM.

The output is neither a vibration track embedded in the audio file itself nor a direct mapping from lyric animations to vibrations. The device motor's capabilities, output routes, audio session, and iOS foreground/background restrictions collectively determine the actual output.

### 5.2 Connecting your own player: specific source-code entry points

This repository is not a packaged standalone general-purpose SDK. The current implementation works with iOS playback and data structures. The following paths are relative to Sources/HapticEngineCore.

| Module | Main files | Purpose |
| --- | --- | --- |
| Core haptics | Core/Player/MusicReactiveHaptics.swift | Haptic intensity, modes, pitch/rhythm analysis, timeline/cursor, queues, Core Haptics engine, and recovery from errors |
| Playback integration | Core/Player/PlayerServiceIOS.swift | Connecting PCM, real-time media clock, lyric markers, actual playback state, settings, routing/interruption |
| Audio output | Core/Player/Streaming/AudioPlaybackDeck.swift and other player implementations | Audio decoding/rendering, sampleSink output; the player remains responsible for actual audio |
| Model entry points | Core/Player/MusicModelAssets.swift, MusicModelRuntime.swift | Known model inventory, file hashes, local inference self-tests |
| Song alignment | Core/Player/MusicSongModelAligner.swift, MusicAlignmentInference.swift, MusicLyricAlignmentWindow.swift | Vocal slicing, language-specific pronunciation, acoustic timing alignment, and boundary validation |
| Stem separation | Core/Player/MusicSingingStems.swift | Vocals/accompaniment, caching and recording/model fingerprints, resumption from checkpoints |
| Alignment data | Core/Player/MusicAlignmentSidecar.swift, MusicAlignmentJobs.swift, ModelAlignmentDiagnostics.swift | Saving results, incremental tasks, and diagnostics |
| Pronunciation assistance | MusicMandarinPronunciation.swift, MusicJapanesePronunciation.swift, MusicKoreanPronunciation.swift, MusicEnglishPronunciation.swift, MusicPronunciationAdaptation.swift, MusicRomanVocalization.swift | Multilingual pronunciation and input normalization |
| User configuration | Core/Storage/SettingsManager.swift, Features/Pages/SettingsView.swift | Haptics enablement, modes, rhythmic intensity, lyric calibration |
| Visualization | Features/Player/NowPlayingView.swift, AppleMusicLyricsColumn.swift, KaraokeLyricLine.swift | Lyric display and highlighting; visual effects must not serve as the haptic clock |

Specific steps for porting:

1. Use Swift, AVFoundation, and Core Haptics in your iOS app and check capabilitiesForHardware().supportsHaptics. Establish stable local audio playback or rendering output first.
2. Add the core files and their actual dependencies, including PCM consumers, data structures, clocks, pronunciation, and caching components, to your target. Do not copy just one class and claim the models and haptics can compile independently. Retain the necessary licenses.
3. Create and retain one MusicReactiveHaptics instance on the main actor, rather than recreating the engine whenever the SwiftUI body is evaluated. When attaching a new recording, call makeSampleSink(mediaClock:). The return value is @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void. Pass actual rendered PCM buffers and audio times to this sink. The mediaClock closure must return a MusicLyricHapticCursor.Media consistent with real media time, recording, and playback state; see the engine.sampleSink wiring in PlayerServiceIOS.
4. Configure setEnabled, setIntensity, setMode, and setMusicBedStrength. Call setPlaying based on actual player state (producing output, not buffering, and not seeking/scrubbing), rather than solely on the playback button's appearance. When changing songs or unloading audio, use detach() to clear the old PCM, lyric clock, and haptics.
5. When lyric timing already exists, submit the MusicLyricHapticMark collection corresponding to the recording and the lyrics offset through setLyricMarks(_:offset:instrumental:). Instrumental music/lyrics that are not applicable should be handled under the instrumental policy.
6. Optional vocal/lyric models: use MusicModelAssets to validate files, MusicModelRuntime to check local inference, and MusicSongModelAligner to match the recording and language. Once the model produces valid markers, update future haptic timing using setModelLyricMarks(_:offset:after:); do not replay past haptic taps. Onset calibration uses setCalibratedLyricMarks(_:after:).
7. Connect audio session interruptions and recovery, output route changes, and foreground/background lifecycle events; refer to PlayerServiceIOS calls such as setInterrupted, outputRouteDidChange, foregroundDidResume, recoverAfterOutputRouteIfPlaying, and prepareForegroundManualResume. Restore haptics only once actual playback resumes, without forcibly waking the motor to circumvent system management.
8. Real-device testing should cover at least first playback, instrumental music, missing lyrics, aligned lyrics, rapid song changes, pause/resume, seek, screen lock, headphone connection/disconnection, incoming calls, returning from background to foreground, and Low Power Mode. Avoid claiming no missed characters, zero latency, or zero dropped frames before real-device verification.

This describes the actual integration interfaces in this project, not a copy-and-paste SDK tutorial independent of dependencies. Adapt your own player types and media clock according to the actual source files. The ONNX C bridge and model files are optional additional integrations, not mandatory prerequisites for basic PCM-driven haptics.

### 5.3 Alignment quality, mixed languages, and reuse

The current implementation verifies results using recording and lyric fingerprints and caches intermediate vocal separation data; Kim singing stems and SOFA alignment status have independent indicators. Model alignment selects timings based on known pronunciation, acoustic evidence, and credible boundaries. Mixed languages receive pronunciation-layer adaptation without arbitrarily modifying the original displayed lyrics. Segments without a credible path keep their original timing or are marked indeterminate; results must not be fabricated as aligned simply to improve the completion rate. Independent stem output must be checked against the recording and separation model fingerprints to avoid using the wrong version of a song with the same name.

The two indicators next to the artist show stem generation and lyric alignment progress independently. Singing becomes available once the matching Kim vocal and accompaniment tracks have been verified and the local playback engine is ready. Lyric alignment is not required for singing.

## 6. Settings, diagnostics, and privacy

- Supports local playback and explicit imports by the user; the number of songs is not limited to the empty slots on the home page.
- Settings offer theme and language controls. Light and dark appearances can follow the system or be selected explicitly. The interface supports Simplified Chinese, Traditional Chinese, English, Japanese, Korean, French, German, Spanish, Portuguese, and Russian.
- Full-screen lyrics default to A mode (when a foreign-language original exists). When only a Chinese track exists, the available track is used. Manually switch among 文/A, bilingual, romanization, and other options that the actual song provides. Manual choices are retained.
- Lyric alignment logs record models, stages, reasons, evidence, successes and failures, timing sources, and line/character details. They support structured JSON export; historical raw fields, original lyrics, and timing data are not rewritten when the interface language changes.
- Vocal model inference and lyric alignment run locally. Online lyric/artwork matching sends the necessary query information to the corresponding service; being offline or encountering network failure does not mean local playback stops working. Do not upload unauthorized data or complete diagnostic logs containing private information.
- The storage indicator has six categories: local songs, audio processing cache, image cache, other caches, model files, and app data. Models and stems are often much larger than the IPA. Deleting caches is not the same as deleting the original audio; do not accidentally delete the model or music directory.
- The app does not force a 60Hz refresh-rate lock. Visuals use native presentation and Core Animation time interpolation, adapting to the display and system capability. Passing geometric and code regression tests does not prove 120Hz playback or zero dropped frames on a physical device. Thermal state, background operation, display refresh rate, and model computation can all affect the actual experience.

## 7. Building and developing

- Use macOS and Xcode. The current release is built using the iOS 27.3 SDK in Xcode with the Release configuration; device compatibility depends on the actual deployment target, system APIs, and feature availability.
- Open ios/MusicHapticEngine.xcworkspace and select the MusicHapticEngine scheme.
- The product is HapticEngine.app, and the Bundle ID is defined in Config/AppIdentity.xcconfig. Choose your own development signing and device; do not copy someone else's signing credentials.
- Build settings MHE_APP_NAME / MHE_BUNDLE_IDENTIFIER define the display name and bundle identifier. The app display name is 触感引擎; a development bundle ID may use a separate .dev suffix. Do not commit personal tokens, private credentials or device information.
- Sign and install the build as needed. An unsigned IPA produced by a Release build does not automatically receive Apple's signing services or permission to publish on the App Store.
- Models and songs are not Package or IPA build resources; users must import them according to Sections 3 and 4.
- Tests and [CHANGELOG.md](CHANGELOG.md) describe the regression coverage and verified build results. Actual device performance and model output still require independent verification.

This project contains the three main pages, local file import and playback, anonymous lyric and artwork matching, model processing, full-screen lyrics and fluid background. Model weights are imported separately. See the [source review report](SOURCE-REVIEW.md).

## 8. Original technology and copyright statement

**© 2026 粗糙的鹿包 / Clumsy Fawn**. The verified, newly added original program code, original graphic and interaction animation expressions, and original technical documentation in this project are subject to their respective copyright protections under applicable law. Project credits also acknowledge ChatGPT's AI development and documentation collaboration; this does not constitute a claim by ChatGPT to third-party rights or exclusive rights over the project, nor does it imply endorsement of the project by OpenAI. The original development contributions are listed below by importance to the project (limited to this project's new implementations; no exclusive rights to general algorithms, models, Apple system frameworks, or existing third-party implementations are claimed):

1. Musical haptic signal and rhythm mapping: PCM audio analysis and the implementation of mappings to haptic intensity, sharpness, note rhythm, energy peaks, and troughs; independent controls and multilayer combinations for vocal taps, accompaniment haptics, and continuous rhythmic haptics.
2. Pronunciation and haptic timing synchronization: per-pronunciation haptic markers, lyric onset calibration, timeline updates, pending transient event scheduling, unification of playback time and the haptic clock, and haptic strategies for songs without lyrics/instrumental music.
3. Haptic engine operation and recovery: audio output state gating, pause/resume, seek, audio interruptions, output route changes, foreground/background recovery, and lifecycle management for pending haptic event queues and confirmed markers.
4. Local model integration and alignment extensions: separation model version/hash verification, configuration integration for the four SOFA languages, multilingual pronunciation input adaptation, cross-line boundary validation, precise diagnostics for unconfirmed acoustic results, saving valid timing markers, and incremental processing.
5. Vocal/accompaniment stem caching and reuse: SHA-256 fingerprints for recordings and separation models, stem validation, independent alignment/separation states, file management, and checkpoint strategies.
6. New interfaces, icons, and interactions for the independent app: local library cards, theme palette, independent layer effects applied to existing icons, native ring/text interactions for three levels of rhythmic intensity, categorized storage visualization, multilingual UI, and app terms and diagnostics presentation.
7. Original project descriptions, regression tests, development documentation, and newly added source code; attribution is evidenced by actual file contents, version history, and change records.

The above is not a patent claim, proof of software copyright registration, or transfer of rights over existing open-source code. HapticEngine has its own independent product and runtime identity, but the repository still includes code derived from and reused from existing open-source players. The copyrights, licenses, and required notices of their original authors/contributors are retained; third-party code is not labeled as our original creation.

### Open-source and third-party licenses

The current overall source license file LICENSE (GNU AGPL-3.0-or-later), COPYING, ThirdPartyNotices/, and other documents establish the licensing basis. Distributing source code, modified versions, or executables requires compliance with the applicable licensing conditions. Required original authorizations, copyrights, descriptions of changes, and license texts must not be removed. The existing player baseline includes Coda (Wow-CaiCai and contributors) and Kumone (missuo and contributors), among others; see the third-party license directory. This statement does not imply that their authors participated in the project's new haptic development or endorsed the project.

Apple Core Haptics, AVFoundation, SwiftUI, UIKit, and Metal are Apple platform technologies. ONNX Runtime is an external inference framework; the project uses the 1.22.0 XCFramework. This source review package includes Microsoft’s official v1.22.0 tag [LICENSE](ThirdPartyNotices/ONNXRuntime-1.22.0-LICENSE.txt) and [ThirdPartyNotices](ThirdPartyNotices/ONNXRuntime-1.22.0-ThirdPartyNotices.txt). Before publishing a public repository/binary, verify the exact binary’s provenance and all dependency permissions; calling something “open source” is not a substitute. See https://github.com/microsoft/onnxruntime .

Kim Vocal 2, UVR 9482, SOFA weights, pronunciation dictionaries, and other third-party models are not models originally created by us. Conversion or integration does not automatically confer copyright in the original models. Each model/dictionary requires a separate check of its original license and redistribution terms. Rights to external music, lyrics, artwork, and platform names belong to their respective rights holders; this project does not sublicense those rights.

The existing LICENSE, COPYING, and ThirdPartyNotices are retained; the official ONNX Runtime version-tag notices have been added, but the provenance and scope of rights for the exact binary still require review. Redistribution licenses for all listed model weights have not yet been individually verified; weights are not distributed in the source package or IPA. See the [model-weight license review](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) for the public evidence and unresolved points. Do not commit commercial music, platform accounts, keys, or private diagnostic data to a public GitHub repository.

## 9. Feedback and troubleshooting

When reporting an issue, please include the app version/Build, device OS version, whether haptics are enabled, actual music format (do not attach recordings you lack permission to distribute), model file validation results, the relevant reason in the alignment logs, reproduction steps, and a screen recording. For animation issues, specify the page, action (tap/scroll/back navigation/returning from the notification shade), theme, language, and whether music is playing or model work is running in the background. This helps identify problems in the code and actual playback state, rather than writing overfitted rules for a particular song.

---

Developer profile: https://github.com/svip1321

## 10. Upstream projects, technical origins and licenses

These projects provide foundations or references for playback, interface, lyrics and model processing. Original author notices and applicable licenses are preserved. New haptics, model integration and interaction animations are distinguished from inherited and adapted work. Model code licensing does not authorize redistribution of weights.

**Interface contribution scope:** The newly designed Home, Settings, Agreement screens, theme, and coordinated motions are this project’s additions. The full-screen lyrics/player detail retains adapted upstream lyric rendering, player structure, and transitions. Retained controls, including the mini-player, also have upstream implementations or references; their actual provenance and licenses are credited without treating the newly designed screens as upstream originals.

| Project | Role / relationship | License or review status |
| --- | --- | --- |
| [Coda](https://github.com/Wow-CaiCai/Coda) | Inherited player code and retained playback controls (derived) | AGPL-3.0-or-later |
| [Kumone](https://github.com/missuo/kumone) | Upstream of derived foundation | LGPL-3.0 |
| [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) | iOS playback (integrated) | MIT |
| [MeloX](https://github.com/youshen2/MeloX) | Full-screen lyrics/player-detail rendering and transitions (adapted); retained control references | GPL-3.0-only |
| [BetterLyrics](https://github.com/jayfunc/BetterLyrics) | Fluid visual backgrounds (reference) | See upstream notices |
| [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper) | Lyric matching and decoding (integrated/reference) | Apache-2.0 |
| [Beans-Music](https://github.com/XIaodou0416/Beans-Music) | Anonymous lyric/artwork metadata protocols (adapted) | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) | Icons (reference/adapted) | ISC |
| [Kim Vocal 2](https://github.com/KimberleyJensen/kmdx-net_music-source-separation) | Vocal/accompaniment separation | Exact weight redistribution unverified |
| [Ultimate Vocal Remover (UVR)](https://github.com/Anjok07/ultimatevocalremovergui) | Separation model reference | MIT (GUI); Exact weight redistribution unverified |
| [SOFA](https://github.com/qiuqiao/SOFA) | Phoneme alignment | Exact weight redistribution unverified |
| [ONNX Runtime 1.22.0](https://github.com/microsoft/onnxruntime) | Local inference | MIT |
| [Apple Core Haptics](https://developer.apple.com/documentation/corehaptics) | System haptics framework | Apple SDK |

See the [third-party index](ThirdPartyNotices/README.md) for complete historical origins and notices, and the [model-weight license review](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) for the four language models. Historical notices do not describe the current app's features.

### To every open-source contributor

Every line of code shared with generosity can become the beginning of someone else's dream. Music Haptic Engine would not be here today without people we may never meet, who nevertheless choose to share their knowledge and passion with the world.

Thank you to every upstream project, every maintainer, and every contributor. Standing on the shoulders of those who came before us, we have been able to turn our love of music into warmth that can be felt at our fingertips.

May that spirit of open source continue to reach others, so music can be not only heard, but felt.
