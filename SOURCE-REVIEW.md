# Music Haptic Engine 1.0.21 — 源码审阅及完整性核查 / Source review and integrity checks

**版本 / Version:** 1.0.21 (Build 21)  
**发布者署名 / Publisher credits:** 粗糙的鹿包（Clumsy Fawn）与 ChatGPT（AI 开发与文档协作 / AI development and documentation collaboration）  
**日期 / Review date:** 2026-12-24

这是从 1.0.21 源码复制的独立清理版，保留实际应用源码、Xcode 工程、Swift Package、运行资源、必要第三方库及离线测试源码。原项目、已构建的原始 IPA 和模型 ZIP 都不被修改。This is an independent sanitized copy; it is not a replacement binary and is not published or uploaded to GitHub.

## 1. 构建 / Build

**BUILD SUCCEEDED.** 使用 Xcode iOS 27.3 SDK、Release 配置和 generic/platform=iOS 对清理后的源码进行本地无签名构建，退出状态 0。产物 Info.plist 核对：CFBundleIdentifier = com.lubao.musichapticspreview、CFBundleShortVersionString = 1.0.21、CFBundleVersion = 21、CFBundleDisplayName = 触感引擎、CADisableMinimumFrameDurationOnPhone = true。Unsigned native Release build completed successfully. The built product was inspected; no device deployment, signing or new IPA publication was performed. No real-device frame-time or full automated test-suite claim is made.

The source-review copy removes optional legacy signer credentials and unused assets, and has local signing-team defaults cleared. Consequently its own build/signature hash may differ from the original release IPA. The README's IPA digest identifies the actual original release asset, not an expected reproducible build hash.

## 2. README 六语言 / Six complete language editions

- 中文、English、日本語、한국어、Español、Français；各完整全文（含双截图和两种模型 ZIP 文件名），所有原章节逐段保留，新增下载文件完整性校验。English default GitHub landing page README.md is an exact copy of README.en.md.
- Every README has identical six-language navigation links, 13 SHA-256 fingerprints (11 individual model/config/dictionary + 2 downloads), model filenames, actual paths, signing/rights descriptions, and credits.
- Navigation uses ordinary relative Markdown links, inspired by [n9gc/auto-readme-i18n-switcher](https://github.com/n9gc/auto-readme-i18n-switcher); no auto-publish workflow, external switcher dependency, or GitHub write permission is required.
- 双下载指纹已从本机的实际原文件重新计算，一致如下 / both digests recalculated from the original files and match:

| File | Exact bytes | SHA-256 |
| --- | ---: | --- |
| HapticEngine-1.0.21.ipa | 22,105,429 | 6ceb88434ccd0cb8d318e537794129a6e04d6be9653c06c80676eba5c0b333db |
| 触感引擎Models.zip / HapticEngine-Models.zip | 1,598,407,264 | aa3b146f665886ac02317f9c013d6a86d2fbb03bb0f72e06e7dcff053beef7d5 |

Both local model archive filenames were independently hashed and have identical content digests; upload status is not asserted. Neither download asset is included in this source archive. See also DOWNLOAD-SHA256SUMS.txt. Signing or repacking changes the expected checksum. A hash is not a code signature or redistribution license.

## 3. 隐私与发布安全清理 / Privacy and release-safety sanitation

Removed or sanitized in this separate copy:

- Private development records, prior version-specific regression reports/logs, unrelated historic archives, editor/agent configuration, and Git/Xcode user-specific data.
- Apple development-team identifiers, hard-coded remote signer service credentials and default endpoint. Legacy Qishui remote-signer operations now require an explicitly supplied trusted HTTPS endpoint and credential in local developer environment variables (MHE_QISHUI_SIGNER_URL and MHE_QISHUI_SIGNER_TOKEN); absent configuration fails closed. Offline mocked tests use a reserved invalid DNS host and synthetic token. Local core audio/haptic/model functions were retained.
- Ten dedicated live/account tests and three remaining environment-gated real-network test functions; offline test code, public metadata and synthetic protocol vectors retained. No actual private account was accessed or tested. No automatic publishing actions, no device-deploy or screen-recording helper scripts.
- The 48 old SodaM listening-mode PNG assets whose separate redistribution terms were not established, and two unused legacy image sets. The existing code's native system-icon fallback is retained. Existing attribution/NOTICE records were not erased.
- No user music, commercial songs or lyrics, model weights or model ZIP, release IPA, signature provisioning profiles, private keys, developer accounts or private diagnostic logs are included. Eight short existing test signals (3-second broadband noise and 6-second sweeps) were numerically checked without playback; the ninth audio file is a short silent status resource. They are not user recordings or bundled demonstration songs.
- Source is scanned for known high-confidence credential patterns (PEM private keys, GitHub/OpenAI/AWS token patterns, prior machine/private-network identifiers, developer email and hard-coded signing-team values), and for prohibited file types and user-specific data folders; no such match remains in the audited copy. Static public protocol constants, public RSA keys, sample URLs, and clearly synthetic mock values remain as required for compilation/test behavior. This is a source-level audit, not a guarantee against every conceivable secret.

The .gitignore has extra exclusions for local model weights, model archives, signing files and local logs, reducing risk of accidental inclusion when a repository is initialized. The draft has no Git metadata or publishing workflow.

## 4. 截图 / Screenshots

Two explicitly supplied images are included under docs/screenshots. The original IMG_8431.HEIC (home) and IMG_8432.HEIC (settings) are preserved byte-for-byte, with browser PNG copies at the original 1260 × 2736 resolution; PNG textual and EXIF metadata was removed without changing IDAT pixel data. All six README files use relative images and localized captions. The originals are retained at the user’s request; quick metadata checks found no explicit GPS-latitude/longitude or serial-number tag indicators. The screenshots visibly contain track metadata and album artwork supplied by the publisher for interface demonstration, not standalone covers or audio. Rights to the depicted album artwork are not independently verified; confirm applicable screenshot display rights before public publication. See docs/screenshots/SHA256SUMS.txt.

## 5. 许可证 / Licenses

Existing LICENSE, COPYING and ThirdPartyNotices are preserved. The ONNX Runtime framework identifies version 1.22.0. Microsoft official v1.22.0 tag LICENSE and ThirdPartyNotices were downloaded without modification and included. The exact binary build provenance and all third-party assets/dependency authorization should still be verified before public release.

**模型权重的再分发许可尚未全部核实。** Kim Vocal 2 has an affirmative public author response about use, including commercial use, but a specific license applicable to mirroring the exact artifact in this project was not established. UVR 9482, SOFA weights/configurations and the English dictionary lack verified exact-artifact redistribution permissions for this package. No model weight is included. See [MODEL-LICENSE-REVIEW.md](ThirdPartyNotices/MODEL-LICENSE-REVIEW.md) for source links and model-by-model status. The publisher should verify rights before uploading the model archive to Release.

---

未上传 GitHub 或其他发布站点，Release 上传由发布者自行处理 / No GitHub or other publication was performed; the publisher handles Release uploads.
