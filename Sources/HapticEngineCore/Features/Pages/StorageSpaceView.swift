import Combine
import SwiftUI
import UIKit

/// Storage sections shown inline in Settings. Dialogs and lifecycle work are
/// hosted on the Form by `storageSpaceHost`, since iOS dismisses Section-hosted
/// presentations when the List re-renders.
@MainActor
struct StorageSpaceSections: View {
    @Environment(\.appThemePalette) private var appThemePalette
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
        [.cache(.imageCache), .appData(.temporary)]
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
                    AppStorageCompositionBar(snapshot: model.snapshot)
                }
                .padding(.vertical, Theme.Spacing.tight)

                LabeledContent {
                    Text(model.snapshot.map { format($0.appBytes) } ?? "—")
                        .font(Theme.Typography.body.weight(.semibold)).monospacedDigit()
                } label: {
                    // Identical leading frame and spacing as HapticSettingsLabelStyle.
                    // Only the native symbol layers move; text baseline is untouched.
                    HStack(spacing:12) {
                        Image(systemName:"internaldrive")
                            .foregroundStyle(appThemePalette.accent)
                            .frame(width:24)
                            .appPageStorageSymbolMotion()
                        Text(model.snapshot?.partial == true ? HapticL10n.string("已统计的触感引擎占用") : HapticL10n.string("触感引擎占用"))
                            .hapticSettingsInk(.rowText,phaseOffset:0.12)
                    }
                }

                // The read-only legend and detail rows use the identical
                // mutually exclusive six-band snapshot, in the same order.
                ForEach(AppStorageCompositionBar.bandLabels.indices, id: \.self) { index in
                    HStack(spacing: Theme.Spacing.control) {
                        Image(systemName: AppStorageCompositionBar.bandIcons[index])
                            .foregroundStyle(appThemePalette.accent)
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


                if let message = model.message ?? (model.snapshot?.partial == true ? HapticL10n.string( "部分存储信息不可用") : nil) {
                    Text(message).font(Theme.Typography.caption).foregroundStyle(.secondary).appPageElementMotion(.rowText).accessibilityAddTraits(.updatesFrequently)
                }
            } header: {
                Text("存储空间")
            } footer: {
            }
        }
    }

    private var busy: Bool { model.isLoading || model.isClearing }
    private var deviceName: String {
        return "触感引擎"
    }
    private func size(_ category: StorageCategory) -> String {
        guard let snapshot = model.snapshot, !snapshot.unavailableCategories.contains(category) else { return "—" }
        return format(snapshot[category])
    }
    private func format(_ bytes: Int64) -> String {
        if bytes == 0 { return "0KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    // A reload keeps the previous valid reading in the same slot.
    private var capacityPhase: Int {
        return model.snapshot == nil ? 0 : 1
    }

    private var capacityReadout: some View {
        ZStack(alignment: .trailing) {
            Group {
                if let snapshot = model.snapshot {
                    if snapshot.partial {
                        Text("已统计 \(format(snapshot.appBytes))")
                    } else {
                        Text("已用 \(format(snapshot.appBytes))")
                    }
                } else {
                    calculatingCapacity
                }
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
            Label(item.title, systemImage: item.icon)
            Spacer()
            Text(size.map(format) ?? "—").monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }
}

/// Non-publishing owner of refresh admission. No lifecycle change writes
/// into the enclosing Form's SwiftUI state or cancels its native transition.
@MainActor
private final class StorageRefreshCoordinator: ObservableObject {
    private var gate=ForegroundRefreshGate()
    private var pending:Task<Void,Never>?
    private var generation=0
    private var visible=false
    func appeared(_ model:StorageSpaceModel) {
        visible=true
        schedule(model)
    }
    func disappeared() {
        visible=false
        gate.invalidated()
        generation &+= 1
    }
    func backgrounded() {
        gate.backgrounded()
        generation &+= 1
    }
    func invalidated(_ model:StorageSpaceModel) {
        gate.invalidated()
        generation &+= 1
        schedule(model)
    }
    func schedule(_ model:StorageSpaceModel) {
        guard pending == nil,visible,gate.shouldRefresh(active:UIApplication.shared.applicationState == .active) else{return}
        let ticket=generation
        let quiet=gate.hasRefreshed || model.snapshot != nil
        pending=Task { [weak self] in
            if quiet {try? await Task.sleep(for:.milliseconds(450))}
            guard let self else{return}
            defer {
                self.pending=nil
                if self.generation != ticket {self.schedule(model)}
            }
            guard !Task.isCancelled,self.visible,self.generation == ticket,
                  UIApplication.shared.applicationState == .active,!model.isClearing else{return}
            await model.reload(clearMessage:!quiet,quiet:quiet)
            guard !Task.isCancelled,self.generation==ticket else{return}
            self.gate.completed()
        }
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
    @StateObject private var refresh=StorageRefreshCoordinator()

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
            .onAppear {refresh.appeared(model)}
            .onDisappear {refresh.disappeared()}
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
                refresh.backgrounded()
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
                refresh.schedule(model)
            }
            .onReceive(NotificationCenter.default.publisher(for:.hapticEngineStorageFootprintDidChange).receive(on:RunLoop.main)) { _ in
                refresh.invalidated(model)
            }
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
            HapticL10n.string( "在线播放缓存")
        case .appData(let kind): kind.title
        }
    }

    var detail: String {
        switch self {
        case .cache(.imageCache): HapticL10n.string( "浏览时加载的封面与图片。删除后保留已下载歌曲的封面。")
        case .cache:
            HapticL10n.string( "删除在线播放缓存和模型生成的人声、伴奏。保留已对齐的歌词、本地歌曲和手动下载。")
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

        case .networkCache: HapticL10n.string( "网络缓存")
        case .analysis: HapticL10n.string( "音频分析")
        case .models: HapticL10n.string( "人声分离模型")
        case .localModels: HapticL10n.string( "模型文件")
        case .diagnostics: HapticL10n.string( "诊断记录")


        case .application: HapticL10n.string( "应用本体")
        case .other: HapticL10n.string( "设置与其他")
        }
    }

    var detail: String {
        switch self {
        case .temporary: HapticL10n.string( "模型和音频处理产生的临时文件，可按需清理。")

        case .networkCache: HapticL10n.string( "系统保存的接口响应。删除后部分页面首次加载会稍慢。")
        case .analysis: HapticL10n.string( "本地音频分析及处理数据，删除后需要时重新生成。")
        case .models: HapticL10n.string( "已停用的增强过渡曾下载的模型文件，可放心删除。")
        case .localModels: HapticL10n.string( "本机的人声分离、歌词对齐模型及配套文件。")
        case .diagnostics: HapticL10n.string( "本地播放、模型处理与触感诊断，仅用于排查问题。")


        case .application: HapticL10n.string( "触感引擎程序本身，卸载应用后释放。")
        case .other: HapticL10n.string( "偏好设置、播放队列与系统生成的启动快照。")
        }
    }

    var icon: String {
        switch self {
        case .temporary: "clock.arrow.circlepath"

        case .networkCache: "network"
        case .analysis: "waveform"
        case .models, .localModels: "cpu"
        case .diagnostics: "stethoscope"


        case .application: "app"
        case .other: "gearshape"
        }
    }
}
