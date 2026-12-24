import Combine
import SwiftUI

/// Storage sections shown inline in Settings. Dialogs and lifecycle work are
/// hosted on the Form by `storageSpaceHost`, since iOS dismisses Section-hosted
/// presentations when the List re-renders.
@MainActor
struct StorageSpaceSections: View {
    @ObservedObject var model: StorageSpaceModel
    @Binding var pendingDeletion: StorageItem?
    var automaticLimitMB: Int?
    let onManageDownloads: () -> Void
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType

    // Settings presentation only: totals and storage/diagnostic behavior
    // still run through the same model.
    private var displayedStorageItems: [StorageItem] {
        #if os(iOS)
        [.cache(.imageCache), .appData(.temporary)]
        #else
        StorageItem.visible
        #endif
    }

    var body: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                    if dynamicType.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text(deviceName).font(Theme.Typography.cardTitle).appPageElementMotion(.rowText)
                            capacityReadout.appPageElementMotion(.button)
                        }
                    } else {
                        HStack {
                            Text(deviceName).font(Theme.Typography.cardTitle).appPageElementMotion(.rowText)
                            Spacer(minLength: Theme.Spacing.tight)
                            capacityReadout.lineLimit(1).minimumScaleFactor(0.76).appPageElementMotion(.button)
                        }
                    }
                    #if os(iOS)
                    AppStorageCompositionBar(snapshot: model.snapshot)
                    #else
                    StorageCapacityBar(capacity: model.snapshot?.device,
                                       appBytes: model.snapshot?.appBytes ?? 0,
                                       isMeasuring: capacityPhase == 0)
                    #endif
                }
                .padding(.vertical, Theme.Spacing.tight)

                LabeledContent {
                    Text(model.snapshot.map { format($0.appBytes) } ?? "—")
                        .font(Theme.Typography.body.weight(.semibold)).monospacedDigit()
                } label: {
                    #if os(iOS)
                    // Identical leading frame and spacing as HapticSettingsLabelStyle.
                    // Only the native symbol layers move; text baseline is untouched.
                    HStack(spacing:12) {
                        Image(systemName:"internaldrive")
                            .foregroundStyle(Theme.accent)
                            .frame(width:24)
                            .appPageStorageSymbolMotion()
                        Text(model.snapshot?.partial == true ? HapticL10n.string("已统计的触感引擎占用") : HapticL10n.string("触感引擎占用"))
                            .hapticSettingsInk(.rowText,phaseOffset:0.12)
                    }
                    #else
                    Label(model.snapshot?.partial == true ? HapticL10n.string( "已统计的触感引擎占用") : HapticL10n.string( "触感引擎占用"),
                          systemImage: "internaldrive")
                    #endif
                }

                #if os(iOS)
                // The read-only legend and detail rows use the identical
                // mutually exclusive six-band snapshot, in the same order.
                ForEach(AppStorageCompositionBar.bandLabels.indices, id: \.self) { index in
                    HStack(spacing: Theme.Spacing.control) {
                        Image(systemName: AppStorageCompositionBar.bandIcons[index])
                            .foregroundStyle(Theme.accent)
                            .frame(width: 24)
                            .appPageStorageSymbolMotion()
                        Text(AppStorageCompositionBar.bandLabels[index])
                            .appPageElementMotion(.rowText)
                        Spacer()
                        Text(model.snapshot.map { format($0.appStorageBands[index]) } ?? "—")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .appPageElementMotion(.rowText)
                    }
                    .accessibilityElement(children: .combine)
                }
                #else
                ForEach(displayedStorageItems, id: \.self) { item in itemRow(item) }
                #endif

                #if os(macOS)
                LabeledContent {
                    Picker("歌曲缓存上限", selection: $settings.audioCacheLimit) {
                        Text("512 MB").tag(Int64(512) << 20)
                        Text("2 GB").tag(Int64(2) << 30)
                        Text("8 GB").tag(Int64(8) << 30)
                        Text("不限").tag(Int64(0))
                    }
                    .labelsHidden()
                    .fixedSize().appPageControlMotion()
                } label: {
                    Label("歌曲缓存上限", systemImage: "slider.horizontal.3")
                }
                #endif

                if let message = model.message ?? (model.snapshot?.partial == true ? HapticL10n.string( "部分存储信息不可用") : nil) {
                    Text(message).font(Theme.Typography.caption).foregroundStyle(.secondary).appPageElementMotion(.rowText).accessibilityAddTraits(.updatesFrequently)
                }
            } header: {
                Text("存储空间")
            } footer: {
                #if os(macOS)
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    if let other = model.snapshot?.otherAccountDownloads, other > 0 {
                        Text("其他账号的下载占用 \(format(other))。")
                    }
                    Text("可删除的项目会在需要时重新获取或生成；最近 10 分钟内写入的歌曲与临时文件会暂时保留。账号资料在退出登录后删除，下载索引随已下载歌曲一同删除。")
                }
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                #endif
            }
        }
    }

    private var busy: Bool { model.isLoading || model.isClearing }
    private var deviceName: String {
        #if os(macOS)
        return "Mac"
        #else
        return "触感引擎"
        #endif
    }
    private func size(_ category: StorageCategory) -> String {
        guard let snapshot = model.snapshot, !snapshot.unavailableCategories.contains(category) else { return "—" }
        return format(snapshot[category])
    }
    private func format(_ bytes: Int64) -> String {
        #if os(iOS)
        if bytes == 0 { return "0KB" }
        #endif
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    // A reload keeps the previous valid reading in the same slot.
    private var capacityPhase: Int {
        #if os(iOS)
        return model.snapshot == nil ? 0 : 1
        #else
        if model.snapshot?.device != nil { return 1 }
        return model.snapshot == nil || model.isLoading ? 0 : 2
        #endif
    }

    private var capacityReadout: some View {
        ZStack(alignment: .trailing) {
            Group {
                #if os(iOS)
                if let snapshot = model.snapshot {
                    if snapshot.partial {
                        Text("已统计 \(format(snapshot.appBytes))")
                    } else {
                        Text("已用 \(format(snapshot.appBytes))")
                    }
                } else {
                    calculatingCapacity
                }
                #else
                if let capacity = model.snapshot?.device {
                    Text("已用 \(format(capacity.used))，共 \(format(capacity.total))")
                } else if capacityPhase == 0 {
                    calculatingCapacity
                } else {
                    Text("暂时无法读取设备容量")
                }
                #endif
            }
            .id(capacityPhase)
            .transition(.opacity)
        }
        .font(Theme.Typography.secondary)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: capacityPhase)
        .accessibilityIdentifier("storage-capacity-readout")
    }
    private var calculatingCapacity: some View {
        HStack(spacing: Theme.Spacing.tight) {
            ProgressView().controlSize(.mini).accessibilityHidden(true)
            Text("正在计算存储空间…")
        }
        .accessibilityElement(children: .combine)
    }

    private func bytes(_ item: StorageItem) -> Int64? {
        guard let snapshot = model.snapshot else { return nil }
        switch item {
        case .cache(let category):
            return snapshot.unavailableCategories.contains(category) ? nil : snapshot[category]
        case .appData(let kind):
            return snapshot.unavailableCategories.contains(.appData) ? nil : snapshot.appData[kind] ?? 0
        }
    }
    private func isClearing(_ item: StorageItem) -> Bool {
        switch item {
        case .cache(let category): model.clearingCategory == category
        case .appData(let kind): model.clearingAppData == kind
        }
    }
    private func itemRow(_ item: StorageItem) -> some View {
        let size = bytes(item)
        return HStack(alignment: .center, spacing: Theme.Spacing.control) {
            #if os(iOS)
            Label(item.title, systemImage: item.icon)
            Spacer()
            Text(size.map(format) ?? "—").monospacedDigit().foregroundStyle(.secondary)
            #else
            Label {
                VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.title)
                        Spacer()
                        Text(size.map(format) ?? "—").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Text(item.detail)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: item.icon)
            }
            #endif
            #if os(macOS)
            if item.isDeletable {
                if isClearing(item) {
                    ProgressView().controlSize(.small)
                } else {
                    Button("删除", role: .destructive) { pendingDeletion = item }
                        .buttonStyle(.borderless)
                        .disabled(busy || (size ?? 0) == 0)
                        .accessibilityLabel(Text("删除\(item.title)"))
                }
            }
            #endif
        }
        .accessibilityElement(children: .contain)
    }
}

/// Hosts the storage deletion dialog and refresh work on the enclosing Form.
@MainActor
private struct StorageSpaceHost: ViewModifier {
    // This host only presents dialogs and invokes the model in callbacks.
    // The storage section owns visual updates; model publication must not
    // invalidate all the unrelated account, theme and model controls.
    let model: StorageSpaceModel
    @Binding var pendingDeletion: StorageItem?
    @Binding var automaticLimitMB: Int?
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @State private var footprintRevision = 0
    #endif

    func body(content: Content) -> some View {
        content
            .confirmationDialog(pendingDeletion.map { HapticL10n.string( "删除\($0.title)？") } ?? "",
                                isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                                titleVisibility: .visible, presenting: pendingDeletion) { item in
                Button("删除", role: .destructive) { Task { await model.clear(item) } }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text(item.detail)
            }
            .task(id: scenePhase) {
                if scenePhase == .active, !model.isClearing {
                    await model.reload()
                }
            }
            #if os(macOS)
            .onChange(of: settings.audioCacheLimit) { _, _ in
                Task { await model.reload() }
            }
            #else
            .onReceive(NotificationCenter.default.publisher(for: .codaStorageFootprintDidChange).receive(on: RunLoop.main)) { _ in
                if scenePhase == .active { footprintRevision &+= 1 }
            }
            .task(id: footprintRevision) {
                guard footprintRevision > 0, scenePhase == .active else { return }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard scenePhase == .active, !model.isClearing else { return }
                await model.reload(clearMessage: false)
            }
            #endif
    }
}

extension View {
    func storageSpaceHost(model: StorageSpaceModel, pendingDeletion: Binding<StorageItem?>,
                          automaticLimitMB: Binding<Int?>) -> some View {
        modifier(StorageSpaceHost(model: model, pendingDeletion: pendingDeletion, automaticLimitMB: automaticLimitMB))
    }
}

extension StorageItem {
    var title: String {
        switch self {
        case .cache(.imageCache): HapticL10n.string( "图片缓存")
        case .cache:
            #if os(iOS)
            HapticL10n.string( "在线播放缓存")
            #else
            HapticL10n.string( "歌曲缓存")
            #endif
        case .appData(let kind): kind.title
        }
    }

    var detail: String {
        switch self {
        case .cache(.imageCache): HapticL10n.string( "浏览时加载的封面与图片。删除后保留已下载歌曲的封面。")
        case .cache:
            #if os(iOS)
            HapticL10n.string( "删除在线播放缓存和模型生成的人声、伴奏。保留已对齐的歌词、本地歌曲和手动下载。")
            #else
            HapticL10n.string( "暂存最近播放的歌曲，包括汽水音乐解密后的音频，不含已下载音乐。")
            #endif
        case .appData(let kind): kind.detail
        }
    }

    var icon: String {
        switch self {
        case .cache(.imageCache): "photo.on.rectangle"
        case .cache: "music.note"
        case .appData(let kind): kind.icon
        }
    }
}

extension AppDataKind {
    var title: String {
        switch self {
        case .temporary: HapticL10n.string( "临时文件")
        case .library: HapticL10n.string( "歌单与曲库快照")
        case .networkCache: HapticL10n.string( "网络缓存")
        case .analysis: HapticL10n.string( "音频分析")
        case .models: HapticL10n.string( "人声分离模型")
        case .localModels: HapticL10n.string( "模型文件")
        case .diagnostics: HapticL10n.string( "诊断记录")
        case .offlineIndex: HapticL10n.string( "下载索引")
        case .account: HapticL10n.string( "账号资料")
        case .application: HapticL10n.string( "应用本体")
        case .other: HapticL10n.string( "设置与其他")
        }
    }

    var detail: String {
        switch self {
        case .temporary: HapticL10n.string( "未完成或中断的网络下载、上传等临时文件，可放心删除。")
        case .library: HapticL10n.string( "已打开歌单与平台曲库目录的本地副本，用于加快加载和离线浏览。删除后联网时重新获取。")
        case .networkCache: HapticL10n.string( "系统保存的接口响应。删除后部分页面首次加载会稍慢。")
        case .analysis: HapticL10n.string( "自动混音为播放过的歌曲计算的节拍与响度分析。删除后在需要时重新分析。")
        case .models: HapticL10n.string( "已停用的增强过渡曾下载的模型文件，可放心删除。")
        case .localModels: HapticL10n.string( "本机的人声分离、歌词对齐模型及配套文件。")
        case .diagnostics: HapticL10n.string( "播放过渡采样、调试记录与登录诊断，仅用于排查问题。")
        case .offlineIndex: HapticL10n.string( "已下载歌曲的索引、歌词与封面，删除下载时一并移除。")
        case .account: HapticL10n.string( "登录凭据、账号信息与设备标识，退出登录后删除。")
        case .application: HapticL10n.string( "Music 程序本身，卸载应用后释放。")
        case .other: HapticL10n.string( "偏好设置、播放队列与系统生成的启动快照。")
        }
    }

    var icon: String {
        switch self {
        case .temporary: "clock.arrow.circlepath"
        case .library: "music.note.list"
        case .networkCache: "network"
        case .analysis: "waveform"
        case .models, .localModels: "cpu"
        case .diagnostics: "stethoscope"
        case .offlineIndex: "list.bullet.rectangle"
        case .account: "person.crop.circle"
        case .application: "app"
        case .other: "gearshape"
        }
    }
}
