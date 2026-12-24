import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Stable owner without forwarding StorageSpaceModel.objectWillChange to
/// the entire Settings form. StorageSpaceSections still observes its model.
@MainActor
private final class SettingsStorageOwner:ObservableObject {
    let model=StorageSpaceModel()
}

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var appLocale
    #if os(macOS)
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    #endif
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageOwner = SettingsStorageOwner()
    private var storageModel:StorageSpaceModel {storageOwner.model}
    @State private var pendingStorageDeletion: StorageItem?
    @State private var automaticCacheLimitMB: Int?
    @State private var showsDisclaimer = false
    #if os(iOS)
    @StateObject private var musicBedPreview = MusicHapticBedPreview()
    @Environment(\.scenePhase) private var hapticPreviewScene
    #endif
    #if os(macOS)
    @StateObject private var customSourcesPresentation = CustomSourcesPresentation()
    @StateObject private var fileImporter = FilePicker()
    #endif

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses

    }

    private var usesMainColumn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    var body: some View {
        // Login and custom-source sheets hang off this plain container, not the Form:
        // a sheet on the Form is rebuilt when iOS snapshots the app on the way to
        // the background, which reset a QR login the user was scanning elsewhere.
        VStack(spacing: 0) {
            settingsForm
                .accessibilityIdentifier("settingsForm")
        }
        #if os(macOS)
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
        #endif
        #if os(iOS)
        .onDisappear { musicBedPreview.stop() }
        .onReceive(PlayerService.shared.$isPlaying) { playing in
            if playing { musicBedPreview.stop() }
        }
        .onChange(of: hapticPreviewScene) { phase in
            if phase != .active { musicBedPreview.stop() }
        }
        #endif
        #if os(macOS)
        .modifier(CustomSourcesPresenter(presentation: customSourcesPresentation))
        #endif
    }

    private var appearancePicker: some View {
        #if os(iOS)
        HStack {
            Text("主题颜色").hapticSettingsInk()
            Spacer(minLength: 8)
            Picker("主题颜色", selection: $settings.appearance) {
                ForEach(AppAppearance.allCases) { appearance in
                    Text(verbatim: appearance.displayName(locale:appLocale)).tag(appearance)
                }
            }
            .labelsHidden().pickerStyle(.menu)
            .hapticSettingsInk(.button)
            .accessibilityIdentifier("coda-appearance-picker")
            .id(appLocale.identifier)
        }
        #else
        Picker("主题", selection: $settings.appearance) {
            ForEach(AppAppearance.allCases) { appearance in
                Text(verbatim: appearance.displayName(locale:appLocale)).tag(appearance)
            }
        }
        #endif
    }

    #if os(iOS)
    /// A native system URL action opens HTTPS links in the configured browser.
    private func musicAboutLink(_ title: String, name: String, url: String) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            Text(title)
            Spacer(minLength: Theme.Spacing.small)
            if let destination = URL(string: url) {
                Button {
                    UIApplication.shared.open(destination)
                } label: {
                    Text(name)
                        .bold()
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
                .accessibilityAddTraits(.isLink)
            }
        }
    }

    private func animatedEntryVisibility(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { visible in
            withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)) {
                value.wrappedValue = visible
            }
        })
    }
    #endif

    private var settingsForm: some View {
        Form {
            Group {
                #if os(macOS)
                MusicAccountsSection(presentation: accountsPresentation)

                AutoMixSettingsSection()
                #endif

                #if os(macOS)
                CustomSourcesSection(presentation: customSourcesPresentation)
                #endif

                #if os(macOS)
                Section("外观") {
                    appearancePicker
                    Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                    if settings.showDesktopLyrics {
                        Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                    }
                    Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                // On iPhone the sheet's openDestination closes settings first.
                StorageSpaceSections(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                                     automaticLimitMB: automaticCacheLimitMB) {
                    openDestination(.downloaded)
                }

                #if os(macOS)
                Section("通用") {
                    NavigationLink(value: Destination.shortcuts) {
                        Label("快捷键", systemImage: "keyboard")
                    }
                    .pageFormNavigationRow().appPageControlMotion()
                }
                #endif

                #if os(macOS)
                if account.provider == .netease { SyncSettingsSection() }
                if usesMainColumn {
                    AboutSections(licensesRoute: Destination.openSourceLicenses, showsDisclaimer: $showsDisclaimer)
                } else {
                    AboutSections(licensesRoute: SettingsPage.licenses, showsDisclaimer: $showsDisclaimer)
                }
                #endif
                #if os(iOS)
                Section("显示与语言") {
                    appearancePicker
                    HStack(spacing:12) {
                        Text("语言").hapticSettingsInk()
                        Spacer(minLength:8)
                        Picker("语言",selection:$settings.appLanguage) {
                            ForEach(HapticAppLanguage.allCases) { language in
                                Text(verbatim:language == .system ? HapticL10n.raw("跟随系统",locale:appLocale) : language.displayName).tag(language)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu)
                        .hapticSettingsInk(.button)
                        .accessibilityIdentifier("haptic-app-language")
                    }
                }

                Section("触感反馈") {
                    Toggle(isOn: $settings.musicReactiveHaptics) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("音乐触感反馈").hapticSettingsInk()
                            PreviewProtocolLineText("音高决定力度，音符节奏决定点按快慢", textStyle: .caption1, ink: .secondary)
                        }
                    }
                    .accessibilityLabel("音乐触感反馈")
                    .accessibilityIdentifier("musicReactiveHaptics")
                    Group {
                        MusicPointModeRows(mode: $settings.musicReactiveHapticsMode, bedEnabled: settings.musicBedEnabled)
                        Toggle(isOn: $settings.musicBedEnabled) { Text("律动触感").hapticSettingsInk() }
                            .accessibilityIdentifier("musicBedEnabled")
                        MusicBedStrengthCards(strength: $settings.musicBedStrength) { strength in
                            guard settings.musicReactiveHaptics else { return }
                            if PlayerService.shared.isPlaying {
                                musicBedPreview.stop()
                            } else {
                                try? musicBedPreview.play(strength: strength)
                            }
                        }
                        .accessibilityIdentifier("musicBedStrength")
                        Toggle(isOn: $settings.lyricOnsetCalibration) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                                Text("歌词起音校准").hapticSettingsInk()
                                PreviewProtocolLineText("参考完整的本地音频校准歌词触感，不更改歌词显示。", textStyle: .caption1, ink: .secondary)
                            }
                        }
                        .accessibilityIdentifier("lyricOnsetCalibration")
                    }
                    .disabled(!settings.musicReactiveHaptics)
                    .onChange(of: settings.musicReactiveHaptics) { enabled in
                        if !enabled { musicBedPreview.stop() }
                    }
                }

                Section("模型与歌词对齐") {
                    NavigationLink(value:Destination.hapticSettings(.lyricsPairing)) {
                        Label("歌词与封面配对", systemImage: "text.magnifyingglass")
                    }
                    .accessibilityIdentifier("previewLyricsPairing").hapticSettingsNavigation()
                    NavigationLink(value:Destination.hapticSettings(.modelManagement)) {
                        Label("模型管理", systemImage: "shippingbox")
                    }
                    .accessibilityIdentifier("musicModelDownload").hapticSettingsNavigation()
                    NavigationLink(value:Destination.hapticSettings(.alignmentLogs)) {
                        Label("歌词对齐日志",systemImage:"doc.text.magnifyingglass")
                    }
                    .accessibilityIdentifier("musicAlignmentLog").hapticSettingsNavigation()
                }

                Section("其他") {
                    Toggle(isOn: $settings.keepNowPlayingAwake) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("播放页常亮").hapticSettingsInk()
                            PreviewProtocolLineText("停留在播放页时屏幕不会自动锁定", textStyle: .caption1, ink: .secondary)
                        }
                    }
                    .accessibilityLabel("播放页常亮")
                    .accessibilityHint("停留在播放页时屏幕不会自动锁定")
                    Toggle(isOn: $settings.mixWithOtherApps) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("允许与其他应用同时播放").hapticSettingsInk()
                            PreviewProtocolLineText("锁屏、控制中心与车载将不显示播放的歌曲", textStyle: .caption1, ink: .secondary)
                        }
                    }
                    .accessibilityLabel("允许与其他应用同时播放")
                    .accessibilityHint("锁屏、控制中心与车载将不显示播放的歌曲")
                }

                #endif

            }
            .pageFormRows()
        }
        #if os(iOS)
        .hapticSettingsForm(rootTitle: true)
        #else
        .pageFormStyle()
        #endif
        #if os(macOS)
        .filePickerHost(fileImporter)
        #endif
        .storageSpaceHost(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                          automaticLimitMB: $automaticCacheLimitMB)
        .sheet(isPresented: $showsDisclaimer) {
            DisclaimerView().appPageDestinationMotion(forceLocal: true)
        }
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .licenses:
                OpenSourceLicensesView()
                    .appPageDestinationMotion()

            }
        }
    }

}

#if os(iOS)
/// Read-only provenance and attributions. Native Form and navigation retain
/// Settings' static rows. Every external HTTPS link is opened by UIKit.
struct MusicTechnologyCreditsPage: View {
    var originalOnly = true
    private struct Entry: Identifiable {
        var id: String { title }
        let title: String
        let detail: String
        var original: Bool = false
        var sourceCredit: String? = nil
        var linkTitle: String? = nil
        var link: String? = nil
    }

    private struct CreditGroup: Identifiable {
        var id: String { title }
        let title: String
        let entries: [Entry]
    }

    private static let originalGroups: [CreditGroup] = [
        .init(title: "应用使用与版权协议", entries: Disclaimer.clauses.map {
            Entry(title: $0.title, detail: $0.body)
        }),
        .init(title: "原创技术 · 粗糙的鹿包", entries: [
            .init(title: "粗糙的鹿包", detail: "触感引擎的开发者。负责音乐触感反馈、歌声分离集成、歌词模型对齐、算法适配、部分页面与图标动效及相关交互设计。", linkTitle: "作者主页", link: "https://github.com/svip1321"),
            .init(title: "原创著作权声明", detail: "© 2026 粗糙的鹿包。本页紫色版权标注仅指本应用新增的原创程序代码、原创界面表达与技术文档；第三方技术或通用算法的权利归原权利人。适用 AGPL-3.0-or-later，保留原作者及贡献者版权。", linkTitle: "查看许可", link: "https://www.gnu.org/licenses/agpl-3.0.html"),
        ]),
        .init(title: "自研技术 · 音乐触感反馈", entries: [
            .init(title: "人声触觉", detail: "根据歌词、实际发音起点、音高与节奏生成点触感，随演唱变化调整力度及锐度。", original: true),
            .init(title: "伴奏触觉", detail: "分析伴奏中的节奏和瞬态变化，支持独立触感或与人声触感同时使用。", original: true),
            .init(title: "律动触感", detail: "以音频能量与旋律变化形成连续底层震动；支持弱、中、强三档，可与点触感叠加。", original: true),
            .init(title: "歌词起音校准", detail: "使用完整本地音频校准触感触发点，保持歌词原文与显示逻辑。", original: true),
            .init(title: "音高估计与节奏检测", detail: "采用周期差分、累积归一化、峰谷分析与发音起点检测。应用实现、参数曲线及调度代码为二次开发成果；通用数学方法不主张独占。", original: true),
            .init(title: "触感强度与锐度映射", detail: "把音高、能量、节奏和触感设置映射为力度、锐度与持续时间，支持瞬态点震及连续触感。映射代码及原创曲线由粗糙的鹿包开发。", original: true),
            .init(title: "多层同步与中断恢复", detail: "人声、伴奏及律动独立调度，按播放时钟同步；处理暂停、切歌、后台和设备音频变化。应用实现由粗糙的鹿包开发。", original: true),
        ]),
        .init(title: "自研技术 · 模型集成与歌词对齐", entries: [
            .init(title: "人声分离与轨道复用", detail: "在设备端分离人声及伴奏，复用同一歌曲已存在的人声轨道，避免重复推理。", original: true),
            .init(title: "时频转换与音源分离", detail: "针对所选模型适配短时傅里叶变换、窗函数、频谱推理、逆变换与重叠合成，新增设备端处理代码。MDX-Net 权重与通用算法另行署名。", original: true),
            .init(title: "发音映射和语言自适应", detail: "中文拼音、日语音拍、韩语音节、英语音素词典及混合语言分段路由。新增适配代码由粗糙的鹿包开发，原词典及模型另行署名。", original: true),
            .init(title: "多语言歌词精细对齐", detail: "支持中文、日语、韩语、英语及混合语言。按音素顺序、声学概率及起音概率进行动态规划，修正逐字、逐词时间。基础解码参考 SOFA（MIT），扩展校验为二次开发。", original: true),
            .init(title: "自适应补齐与连唱修复", detail: "针对漏字、连音、拖音及跨句边界冲突进行局部校验；保留已确认的时间信息，仍不确定的内容记录日志。", original: true),
            .init(title: "时间边界与均匀高亮", detail: "清晰发音优先精确定位；无法区分的连音利用前后确认锚点限定区间，必要时均匀推进高亮。邻字时间重叠时校正边界。", original: true),
            .init(title: "增量任务与证据日志", detail: "已确认字词保留，仅补齐未完成内容；记录音素证据、失败原因及最终采用时间。应用代码及界面由粗糙的鹿包开发。", original: true),
            .init(title: "本地推理与模型管理", detail: "模型完整性校验、语言路由、时间戳生成、增量补齐、日志及高亮联动由粗糙的鹿包开发。模型权重由用户单独导入，不随 IPA 内置。", original: true),
        ]),
        .init(title: "自研技术 · 页面与图标动效", entries: [
            .init(title: "底栏与导航图标动效", detail: "设计底部导航栏图标的独立弹簧式点按、按压反馈、回弹及自然错峰联动；保留系统原生导航与切页手势。", original: true),
            .init(title: "播放控制与小播放条动效", detail: "对播放、暂停、上一首、下一首及播放条联动设计独立视觉反馈、缩放与时序协调；不改变原播放控制逻辑。", original: true),
            .init(title: "封面与文字独立动效", detail: "设计封面、歌名、作者、副标题、图标及卡片的独立动画轨迹、错峰与统一触发时序。", original: true),
            .init(title: "页面元素联动与过渡优化", detail: "定制页面元素入场、回弹、可见区域限制与快速交互时序，保留系统原生 App Store 风格切页与手势衔接；不主张系统转场版权。", original: true),
            .init(title: "圆环、状态图标与按钮微交互", detail: "设计模型进度与完成圆环的流动及呼吸、唱歌状态标记、设置图标与按钮反馈，以及相关原创合成动画。", original: true),
            .init(title: "全屏歌词与锁定交互", detail: "设计歌词高亮推进、锁定图标翻转、相邻按钮收展、小白条同步及播放状态切换对应视觉反馈。", original: true),
            .init(title: "悬浮小窗与流畅度优化", detail: "设计小窗口缩放、拖拽、贴边与退出的交互反馈，优化图层合成、可见性及避免不必要重绘；不固定限制设备刷新率。", original: true),
        ]),
    ]

    @Environment(\.colorScheme) private var scheme
    private var phoneLayout = PhonePageLayout()

    var body: some View {
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                AppTabRootTitleHeader(pageGapBelow: Theme.Spacing.section)
                LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(Self.originalGroups) { group in
                    VStack(alignment: .leading, spacing: 14) {
                        PreviewProtocolLineText(group.title, textStyle: .subheadline, weight: .semibold,
                                                ink: group.id == Self.originalGroups.first?.id ? .accent : .secondary)
                            .padding(.horizontal, 20)
                            .zIndex(1)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { Divider().padding(.vertical, 9) }
                                creditRow(entry)
                                    .padding(.vertical, 4)
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            Color.clear.hapticRoundedPanel(scheme:scheme)
                                .accessibilityHidden(true)
                                .allowsHitTesting(false)
                        }
                    }
                }
                PlayerClearanceSpacer()
            }
                .padding(.horizontal, phoneLayout.contentInset)
            }
            .appTabRootTitleLift()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .appTabRootNavigationTitle("协议")
        .appNavigationBarBackground()
        .nativeTabBarScrolling()
        .tint(Theme.accent)
        .accessibilityIdentifier("musicTechnologyCreditsPage")
    }

    @ViewBuilder
    private func creditRow(_ entry: Entry) -> some View {
        if let link = entry.link,
           let url = URL(string: link),
           url.scheme == "https" {
            Button {
                UIApplication.shared.open(url)
            } label: {
                creditContent(entry)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isLink)
            .accessibilityHint("在默认浏览器打开来源")
        } else {
            creditContent(entry)
        }
    }

    @ViewBuilder private func creditContent(_ entry: Entry) -> some View {
        if originalOnly {
            VStack(alignment: .leading, spacing: 6) {
                PreviewProtocolLineText(entry.title, textStyle: .body, weight: .semibold, ink: .primary)
                PreviewProtocolLineText(entry.title == "原创著作权声明"
                    ? "© 2026 粗糙的鹿包。本页紫色版权标注仅指 触感引擎新增的原创程序代码、原创界面表达与技术文档，适用项目的 AGPL-3.0-or-later 许可，不包含第三方模型、平台框架及通用算法。原始权利人的许可及版权继续保留。"
                    : entry.detail, textStyle: .subheadline, ink: .secondary)
                if entry.original {
                    PreviewProtocolLineText("原创实现及新增代码  © 2026 粗糙的鹿包", textStyle: .footnote, ink: .accent)
                }
                if let linkTitle = entry.linkTitle {
                    PreviewProtocolLineText(linkTitle, textStyle: .footnote, weight: .semibold, ink: .accent)
                }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        } else {
            standardCreditContent(entry)
        }
    }

    private func standardCreditContent(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(HapticL10n.raw(entry.title))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let linkTitle = entry.linkTitle {
                    HStack(spacing: 4) {
                        Text(HapticL10n.raw(linkTitle))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(entry.sourceCredit == nil ? Theme.accent : Color(uiColor: .systemBlue))
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
                }
            }
            Text(HapticL10n.raw(entry.detail))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if entry.original {
                Text("原创实现及新增代码  © 2026 粗糙的鹿包")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let sourceCredit = entry.sourceCredit {
                Text(sourceCredit + " · 版权归原权利人")
                    .font(.caption)
                    .foregroundStyle(Color(uiColor: .systemBlue))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
#endif
