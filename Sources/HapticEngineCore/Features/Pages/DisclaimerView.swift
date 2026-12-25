import SwiftUI

/// Full disclaimer text. Bump `version` whenever the terms change in substance:
/// every user is asked to accept again on next launch.
enum Disclaimer {
    static let version = 4
    static let acceptedVersionKey = "hapticEngine.usageAgreement.acceptedVersion"

    struct Clause: Identifiable {
        let id: Int
        let title: String
        let body: String
    }

    static let summary = "欢迎使用触感引擎。使用前请阅读本应用的使用与版权协议。点按“同意并继续”后进入本地音乐预览。"
    static let clauses: [Clause] = [
        Clause(id: 1, title: "应用用途", body: "触感引擎由粗糙的鹿包开发，用于通过本地音乐体验音高、节奏、人声、伴奏和律动触感，以及本地模型分离和逐字歌词对齐。不需要音乐平台账号。"),
        Clause(id: 2, title: "应用版权", body: "© 2026 粗糙的鹿包。对本应用新增的原创程序代码、视觉设计、交互动效、触感实现和技术文档依法享有相应著作权；非原创部分的权利及许可归原权利人。"),
        Clause(id: 3, title: "原创技术版权", body: "自研触感映射、强度与锐度曲线、多层触感调度、模型整合与歌词对齐扩展，以及原创页面与图标动效的新增实现由粗糙的鹿包开发。不主张第三方模型、系统框架、通用算法或原始资料的独占权利。"),
        Clause(id: 4, title: "本地音乐及模型", body: "请仅导入有权使用的音频、歌词、封面和模型。权利归各自权利人，模型的使用及再分发以对应许可为准。本应用的使用许可不授予这些第三方内容的版权。"),
        Clause(id: 5, title: "设备及数据", body: "音频播放、可用的歌词及模型分析在设备端处理，相关结果存于本机。触感体验受设备、系统与设置影响；如感到不适，可关闭触感。"),
        Clause(id: 6, title: "开源许可", body: "本应用适用 GNU AGPL-3.0-or-later；使用、修改、再分发须遵循适用许可。完整许可证、上游及第三方版权声明保留在分发材料中。该协议不限制开源许可依法授予的权利。"),
        Clause(id: 7, title: "无担保", body: "软件按现状提供，不保证始终无错误、无中断或适合任何特定用途。请自行备份本地音乐、歌词、模型及重要分析结果。")
    ]
}

/// Disclaimer page. With `onAgree`/`onDecline` it is the first-launch gate;
/// without them it is a read-only page with a close button.
struct DisclaimerView: View {
    @Environment(\.appThemePalette) private var appThemePalette
    var onAgree: (() -> Void)? = nil
    var onDecline: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var appLocale
    @State private var showsDeclineNotice = false

    private var isGate: Bool { onAgree != nil }

    var body: some View {
        let _ = appLocale
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "exclamationmark.shield")
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(appThemePalette.accent)
                            .accessibilityHidden(true)
                        Text("使用与版权协议")
                            .font(.system(size: 28, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(HapticL10n.raw(Disclaimer.summary,locale:appLocale))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Disclaimer.clauses) { clause in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim:"\(clause.id). \(HapticL10n.raw(clause.title,locale:appLocale))")
                                .font(.headline)
                            Text(HapticL10n.raw(clause.body,locale:appLocale))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
        }
        .interactiveDismissDisabled(isGate)
        .alert("需要同意使用与版权协议", isPresented: $showsDeclineNotice) {
            Button("返回阅读", role: .cancel) {}
        } message: {
            Text("同意后才能使用触感引擎。如不同意，请暂不使用。")
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let onAgree {
            VStack(spacing: 10) {
                Button(action: onAgree) {
                    Text("同意并继续")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(appThemePalette.accent).appPageControlMotion()
                Button("不同意") {
                    if let onDecline { onDecline() } else { showsDeclineNotice = true }
                }
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.secondary).appPageControlMotion()
            }
        } else {
            Button {
                dismiss()
            } label: {
                Text("关闭")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .buttonStyle(.bordered).appPageControlMotion()
        }
    }
}
