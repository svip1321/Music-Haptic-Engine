# 模型权重再分发许可核查 / Model-weight redistribution review

检查日期 / Review date: 2026-12-24

**结论 / Conclusion:** 尚未取得或核实对本项目指定 SHA-256 的全部模型权重及其转换产物的完整再分发许可。当前源码及 IPA 均不包含模型权重或模型压缩包；既有模型附件列于 v1.0.21 Release，本次没有重复上传。模型文件指纹用于核对字节，不是权利证明。请在公开发布模型压缩包之前，逐项核实原始 checkpoint、转换后 ONNX、配套配置、发音词典及其训练数据/来源条款。The exact weight and converted-artifact redistribution terms have not all been established; no model weights or model archive are included. Do not treat a checksum or source-code license as authorization to mirror model assets.

## 具体证据与边界 / Evidence and limitations

| 文件 / File | 已查公开证据 / Public evidence reviewed | 本项目再分发状态 / Status |
| --- | --- | --- |
| Kim_Vocal_2.onnx | [Author discussion #3](https://github.com/KimberleyJensen/kmdx-net_music-source-separation/issues/3) contains an affirmative author response (2026-10-02) concerning use, including commercial use, to the original requester. [UVR repository](https://github.com/Anjok07/ultimatevocalremovergui) credits Kimberley Jensen and distinguishes model-specific terms. | 有积极作者声明，但尚未确认其覆盖本项目公开镜像、精确哈希文件和适用通知；不据此认定权重已取得 MIT 再分发许可。Positive use statement; exact-artifact redistribution grant for this project not established. |
| UVR_MDXNET_9482.onnx | [UVR README](https://github.com/Anjok07/ultimatevocalremovergui) describes MIT-licensed GUI code and requires checking each model's terms. [9482 redistribution discussion](https://github.com/Anjok07/ultimatevocalremovergui/discussions/2307) is a request for clarification, not a verified grant for this artifact. | 未核实权重再分发许可 / Not established for the exact weight. |
| SOFA-zh.onnx and config | [SOFA source and model sharing](https://github.com/qiuqiao/SOFA); [example Mandarin model discussion](https://github.com/qiuqiao/SOFA/discussions/40) explicitly specifies noncommercial/share-alike terms for that particular contributor model. | 该具体转换版原始 checkpoint 与权利链未核实；不能把其他模型的授权套用到这一份 / Exact converted checkpoint provenance and terms not established. |
| SOFA-ja.onnx and config | [Japanese model releases](https://github.com/colstone/SOFA_Models/releases) and [Japanese SOFA model discussion](https://github.com/qiuqiao/SOFA/discussions/49); published models differ in training data and use conditions. | 本项目所用精确转换产物许可未核实 / Not established for this converted artifact. |
| SOFA-ko.onnx and config | [SOFA pretrained model sharing](https://github.com/qiuqiao/SOFA/discussions/categories/pretrained-model-sharing) supplies candidate checkpoint references. | 精确原始 checkpoint 和再分发条款未核实 / Exact origin and redistribution terms not established. |
| SOFA-en.onnx and config | [English model discussion #31](https://github.com/qiuqiao/SOFA/discussions/31) discusses commercial output use for its own model; that does not by itself establish mirroring rights for this ONNX derivative. | 未确定本项目精确转换产物与授权范围 / Exact converted artifact and redistribution grant not established. |
| SOFA-en-dictionary.txt | Runtime requires the exact dictionary identified by size/hash in the README. | 原始词典来源和再分发条款未逐项核实 / Original dictionary provenance and redistribution terms not established. |

These public records are not a legal opinion and do not create a new license. Do not distribute the model ZIP until the applicable permissions and required notices have been identified for every file. The publisher-supplied ZIP hash has been independently rechecked on the development machine for both local filenames 触感引擎Models.zip and HapticEngine-Models.zip; they match. The model archive is not included in the source tree or IPA. The existing v1.0.21 Release lists the archive; this does not establish redistribution authorization.

## ONNX Runtime（不是模型权重 / not model weights）

The project includes the ONNX Runtime 1.22.0 XCFramework as a build dependency. Its framework Info.plist identifies version 1.22.0. The exact tag's official [LICENSE](https://github.com/microsoft/onnxruntime/blob/v1.22.0/LICENSE) and [ThirdPartyNotices.txt](https://github.com/microsoft/onnxruntime/blob/v1.22.0/ThirdPartyNotices.txt) were downloaded from the Microsoft repository and included verbatim:

- [ONNXRuntime-1.22.0-LICENSE.txt](ONNXRuntime-1.22.0-LICENSE.txt)
- [ONNXRuntime-1.22.0-ThirdPartyNotices.txt](ONNXRuntime-1.22.0-ThirdPartyNotices.txt)

Before public distribution, verify that the bundled binary matches the official artifact/build provenance, and review the complete dependency and asset notices. The tag documents alone do not prove a particular binary's provenance.

## Legacy artwork

The old SodaM listening-mode PNGs were excluded from this review copy because the upstream [NOTICE](https://github.com/sodahub-org/sodam/blob/a378433493a2d9a84e1c1934ac38bdf2847f4607/NOTICE.md) leaves the artwork subject to its particular source terms; exact asset-level permission was not established. Upstream source attribution and license notices remain.
