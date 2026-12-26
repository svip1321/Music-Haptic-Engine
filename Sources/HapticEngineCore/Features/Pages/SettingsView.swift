import SwiftUI
import UIKit

/// Stable owner without forwarding StorageSpaceModel.objectWillChange to
/// the entire Settings form. StorageSpaceSections still observes its model.
@MainActor
private final class SettingsStorageOwner:ObservableObject {
    let model=StorageSpaceModel()
}

struct SettingsView: View {
    @Environment(\.appThemePalette) private var appThemePalette
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var appLocale
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageOwner = SettingsStorageOwner()
    private var storageModel:StorageSpaceModel {storageOwner.model}
    @State private var pendingStorageDeletion: StorageItem?
    @State private var automaticCacheLimitMB: Int?
    @State private var showsDisclaimer = false
    @State private var showsThemePalette = false
    @StateObject private var themePaletteAnchor = ThemePaletteAnchorOwner()
    @ScaledMetric(relativeTo: .body) private var paletteRowHeight: CGFloat = 44
    @State private var themePaletteLayout = ThemePalettePopoverLayout.fallback
    @StateObject private var musicBedPreview = MusicHapticBedPreview()

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses

    }

    private var usesMainColumn: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    var body: some View {
        VStack(spacing: 0) {
            settingsForm
                .accessibilityIdentifier("settingsForm")
        }
        .onDisappear { musicBedPreview.stop() }
        .onReceive(PlayerService.shared.$isPlaying) { playing in
            if playing { musicBedPreview.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.willResignActiveNotification)) { _ in
            musicBedPreview.stop()
        }
    }

    /// All three trailing values share exactly the same baseline, type size,
    /// arrow width and trailing inset. Keeping the native menu presentation
    /// for appearance/language preserves original selection behavior.
    private func selectionValue(_ value:String, swatch:Color? = nil) -> some View {
        HStack(spacing: 7) {
            if let swatch {
                RoundedRectangle(cornerRadius:4)
                    .fill(swatch)
                    .frame(width:17,height:17)
                    .accessibilityHidden(true)
            }
            Text(verbatim:value)
                .font(.body)
                .lineLimit(1).minimumScaleFactor(0.72)
            Image(systemName:"chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .frame(width:12,alignment:.center)
        }
        .foregroundStyle(appThemePalette.accent)
        .padding(.trailing,12)
        .contentShape(Rectangle())
    }

    private var appearancePicker: some View {
        HStack(spacing:12) {
            Text(verbatim:HapticL10n.raw("外观",locale:appLocale)).hapticSettingsInk()
            Spacer(minLength:8)
            Menu {
                Picker(HapticL10n.raw("外观",locale:appLocale),selection:$settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(verbatim:appearance.displayName(locale:appLocale)).tag(appearance)
                    }
                }.pickerStyle(.inline)
            } label: {
                selectionValue(settings.appearance.displayName(locale:appLocale))
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .hapticSettingsInk(.button)
            .accessibilityIdentifier("haptic-engine-appearance-picker")
            .accessibilityLabel(Text(verbatim:HapticL10n.raw("外观",locale:appLocale)))
            .accessibilityValue(Text(verbatim:settings.appearance.displayName(locale:appLocale)))
        }
    }

    private var themePalettePicker: some View {
        HStack(spacing:12) {
            Text(verbatim:HapticL10n.raw("主题颜色",locale:appLocale)).hapticSettingsInk()
            Spacer(minLength:8)
            Button {
                let rowHeight = max(44, paletteRowHeight)
                let desiredHeight = rowHeight * CGFloat(AppThemePalette.allCases.count)
                    + CGFloat(max(0, AppThemePalette.allCases.count - 1)) + 16
                themePaletteLayout = themePaletteAnchor.placement(desiredHeight: desiredHeight)
                showsThemePalette = true
            } label: {
                selectionValue(HapticL10n.raw(settings.themePalette.title,locale:appLocale),
                               swatch:settings.themePalette.accent)
            }
            .buttonStyle(.plain)
            .hapticSettingsInk(.button)
            .accessibilityIdentifier("haptic-engine-theme-palette")
            .accessibilityLabel(Text(verbatim:HapticL10n.raw("主题颜色",locale:appLocale)))
            .accessibilityValue(Text(verbatim:HapticL10n.raw(settings.themePalette.title,locale:appLocale)))
            // The former fixed .top arrow forced the panel below the source
            // even when the source was near the bottom of the display.
            .background(ThemePaletteAnchorProbe(owner:themePaletteAnchor))
            .popover(isPresented:$showsThemePalette,arrowEdge:themePaletteLayout.arrowEdge) {
                if #available(iOS 16.4, *) {
                    themePaletteChoices.presentationCompactAdaptation(.popover)
                } else {
                    themePaletteChoices
                }
            }
        }
    }

    private func currentLanguageName(_ language:HapticAppLanguage) -> String {
        language == .system ? HapticL10n.raw("跟随系统",locale:appLocale) : language.displayName
    }
    private var languagePicker: some View {
        HStack(spacing:12) {
            Text(verbatim:HapticL10n.raw("语言",locale:appLocale)).hapticSettingsInk()
            Spacer(minLength:8)
            Menu {
                Picker(HapticL10n.raw("语言",locale:appLocale),selection:$settings.appLanguage) {
                    ForEach(HapticAppLanguage.allCases) { language in
                        Text(verbatim:currentLanguageName(language)).tag(language)
                    }
                }.pickerStyle(.inline)
            } label: {
                selectionValue(currentLanguageName(settings.appLanguage))
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .hapticSettingsInk(.button)
            .accessibilityIdentifier("haptic-app-language")
            .accessibilityLabel(Text(verbatim:HapticL10n.raw("语言",locale:appLocale)))
            .accessibilityValue(Text(verbatim:currentLanguageName(settings.appLanguage)))
        }
    }

    /// A system-presented popover guarantees the coloured swatch is on the
    /// leading edge and the selection checkmark on the trailing edge. The
    /// standard Picker menu otherwise moves icons to a platform-chosen edge.
    private var themePaletteChoices: some View {
        ScrollView(.vertical, showsIndicators:themePaletteLayout.scrolls) {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(AppThemePalette.allCases) { palette in
                Button {
                    settings.themePalette = palette
                    showsThemePalette = false
                } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(palette.accent)
                            .frame(width:22,height:22)
                            .accessibilityHidden(true)
                        Text(verbatim: HapticL10n.raw(palette.title,locale:appLocale))
                            .foregroundStyle(.primary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength: 12)
                        if settings.themePalette == palette {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight:max(44,paletteRowHeight))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("haptic-engine-theme-\(palette.rawValue)")
                .accessibilityAddTraits(settings.themePalette == palette ? .isSelected : [])
                if palette != AppThemePalette.allCases.last { Divider() }
            }
        }
          .padding(.horizontal, 16)
          .padding(.vertical, 8)
        }
        .frame(idealWidth: 252, maxWidth: 300)
        .frame(height: themePaletteLayout.height)
        .accessibilityIdentifier("haptic-engine-theme-options")
    }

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
                        .foregroundStyle(appThemePalette.accent)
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

    private var settingsForm: some View {
        Form {
            Group {



                // On iPhone the sheet's openDestination closes settings first.
                StorageSpaceSections(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                                     automaticLimitMB: automaticCacheLimitMB) {
                    openDestination(.localMusic)
                }


                Section("显示与语言") {
                    themePalettePicker
                    appearancePicker
                    languagePicker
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


            }
            .pageFormRows()
        }
        .hapticSettingsForm(rootTitle: true)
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

/// Read-only provenance and attributions. Native Form and navigation retain
/// Settings' static rows. Every external HTTPS link is opened by UIKit.
struct MusicTechnologyCreditsPage: View {
    @Environment(\.appThemePalette) private var appThemePalette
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
            .init(title: "独立人声轨触感分析", detail: "有歌词时以原始字词/发音数量为约束，以已校验的人声轨定位真实起音；可靠逐词或模型时间点优先。无歌词时仅跟随独立发声起点，连续拖音、颤音和转音不重复触感。静音不强制补震。信号分析与调度为本项目新增实现，Kim 模型仍依上游许可。", original: true),
            .init(title: "伴奏触觉", detail: "分析伴奏中的节奏和瞬态变化，支持独立触感或与人声触感同时使用。", original: true),
            .init(title: "律动触感", detail: "以音频能量与旋律变化形成连续底层震动；支持弱、中、强三档，可与点触感叠加。", original: true),
            .init(title: "歌词起音校准", detail: "使用完整本地音频校准触感触发点，保持歌词原文与显示逻辑。", original: true),
            .init(title: "音高估计与节奏检测", detail: "采用周期差分、累积归一化、峰谷分析与发音起点检测。应用实现、参数曲线及调度代码为二次开发成果；通用数学方法不主张独占。", original: true),
            .init(title: "触感强度与锐度映射", detail: "把音高、能量、节奏和触感设置映射为力度、锐度与持续时间，支持瞬态点震及连续触感。映射代码及原创曲线由粗糙的鹿包开发。", original: true),
            .init(title: "多层同步与中断恢复", detail: "人声、伴奏及律动独立调度，按播放时钟同步；处理暂停、切歌、后台和设备音频变化。应用实现由粗糙的鹿包开发。", original: true),
        ]),
        .init(title: "自研技术 · 模型集成与歌词对齐", entries: [
            .init(title: "人声分离与轨道复用", detail: "在设备端分离人声及伴奏，复用同一歌曲已存在的人声轨道，避免重复推理。", original: true),
            .init(title: "歌词源时间戳预检", detail: "检查原始歌词是否具有完整、有效的逐字或逐词时间戳。已有可靠时间戳时不重复执行歌词对齐模型，并独立保留人声分离功能；缺少或仅有逐行估算时仍允许对齐。", original: true),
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
        .tint(appThemePalette.accent)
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
                            .foregroundStyle(entry.sourceCredit == nil ? appThemePalette.accent : Color(uiColor: .systemBlue))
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
                    .foregroundStyle(appThemePalette.accent)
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

// MARK: - Native theme palette placement

/// Pure placement policy. Window coordinates are sampled only when the button
/// is pressed, so scrolling the form does not continuously update SwiftUI state.
/// Keep the full menu if either side fits; otherwise expose a scrollable viewport.
struct ThemePalettePopoverLayout: Equatable {
    enum Placement: Equatable { case above, below, automatic }
    let placement: Placement
    let height: CGFloat
    let scrolls: Bool
    var arrowEdge: Edge? {
        switch placement {
        case .above: return .bottom
        case .below: return .top
        case .automatic: return nil
        }
    }
    static let fallback = Self(placement:.automatic,height:240,scrolls:false)
    static func resolve(anchor:CGRect, visible:CGRect, desiredHeight:CGFloat, clearance:CGFloat = 24) -> Self {
        let wanted = max(44, desiredHeight)
        guard anchor.width > 0, anchor.height > 0, visible.height > 0,
              anchor.minY.isFinite, anchor.maxY.isFinite, visible.minY.isFinite, visible.maxY.isFinite,
              wanted.isFinite else {
            return Self(placement:.automatic,height:240,scrolls:true)
        }
        let above = max(0, min(anchor.minY,visible.maxY)-visible.minY-clearance)
        let below = max(0, visible.maxY-max(anchor.maxY,visible.minY)-clearance)
        let placement: Placement = below >= wanted ? .below : above >= wanted ? .above : above >= below ? .above : .below
        let available = placement == .above ? above : below
        return Self(placement:placement,height:max(44,min(wanted,available)),scrolls:available<wanted)
    }
}

@MainActor
private final class ThemePaletteAnchorOwner:ObservableObject {
    weak var view:UIView?
    func placement(desiredHeight:CGFloat) -> ThemePalettePopoverLayout {
        guard let view, let window=view.window, !view.bounds.isEmpty else {
            return ThemePalettePopoverLayout(placement:.automatic,height:min(desiredHeight,240),scrolls:desiredHeight>240)
        }
        let source=view.convert(view.bounds,to:window)
        var visible=window.safeAreaLayoutGuide.layoutFrame
        // Reserve the compact bottom playback/navigation region where present.
        // This is deliberately conservative near the bottom of the Settings form.
        if window.traitCollection.userInterfaceIdiom == .phone {
            visible.size.height=max(1,visible.height-min(104,visible.height*0.18))
        }
        return ThemePalettePopoverLayout.resolve(anchor:source,visible:visible,desiredHeight:desiredHeight)
    }
}

private struct ThemePaletteAnchorProbe:UIViewRepresentable {
    let owner:ThemePaletteAnchorOwner
    func makeUIView(context:Context)->UIView {
        let view=UIView(frame:.zero)
        view.isUserInteractionEnabled=false
        view.accessibilityElementsHidden=true
        owner.view=view
        return view
    }
    func updateUIView(_ view:UIView,context:Context) { owner.view=view }
}
