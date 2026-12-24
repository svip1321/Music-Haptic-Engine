import SwiftUI

/// A fixed-width row action: hover reveals it without moving the duration or title.
struct TrackDownloadButton: View {
    let track: Track
    var isVisible = true

    @ObservedObject private var state: TrackDownloadState
    @EnvironmentObject private var settings: SettingsManager
    @FocusState private var isFocused: Bool
    @State private var isSubmitting = false
    @State private var confirmRemoval = false
    @State private var isRemoving = false

    init(track: Track, isVisible: Bool = true) {
        self.track = track
        self.isVisible = isVisible
        _state = ObservedObject(wrappedValue: DownloadManager.shared.trackState(for: track.id))
    }

    private var downloads: DownloadManager { .shared }
    private var status: DownloadStatus? { state.status }
    private var isDownloaded: Bool { state.isDownloaded }
    private var isCached: Bool { state.isExplicitlyCached }
    private var isComplete: Bool { isDownloaded || isCached }
    private var cacheOperation: Bool { status == nil || state.isPlaybackCacheJob }
    private var canResume: Bool { status.map { $0.canResume && $0 != .waitingNetwork } ?? false }
    private var isActive: Bool { status?.isInProgress == true }
    private var showsControl: Bool { track.platformSong?.kugouCloud == nil && (isVisible || isFocused || status != nil || isSubmitting || isComplete) }
    private var title: String {
        if isActive || isSubmitting { return cacheOperation ? HapticL10n.string( "停止缓存") : HapticL10n.string( "停止下载") }
        if canResume { return cacheOperation ? HapticL10n.string( "继续缓存") : HapticL10n.string( "继续下载") }
        if isDownloaded { return HapticL10n.string( "已下载，可移除下载") }
        if isCached { return HapticL10n.string( "已缓存") }
        return HapticL10n.string( "缓存整首")
    }
    var body: some View {
        Button(action: activate) {
            TrackDownloadButtonIcon(isActive: isActive || isSubmitting, isComplete: isComplete && status == nil && !isSubmitting,
                                    showsFraction: isActive, progress: state.progress)
                .foregroundStyle(isDownloaded && status == nil && !isSubmitting ? Color.secondary : Theme.accent)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .focused($isFocused)
        .opacity(showsControl ? 1 : 0)
        .allowsHitTesting(showsControl)
        .accessibilityHidden(!showsControl)
        .disabled(isSubmitting || isRemoving)
        .accessibilityLabel(title)
        .accessibilityHint(track.name)
        .accessibilityIdentifier("track-download-\(track.id)")
        .help(title)
        .alert("要移除此下载吗？", isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeDownload() }
            Button("取消", role: .cancel) {}
        }
        .contextMenu {
            if let jobID = state.jobID, let status {
                if [.queued, .resolving, .downloading, .waitingNetwork].contains(status) {
                    Button(cacheOperation ? "暂停缓存" : "暂停下载") { Task { await downloads.pause(jobID) } }
                } else if canResume {
                    Button(cacheOperation ? "继续缓存" : "继续下载") {
                        MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: downloads.network, playbackCache: cacheOperation) { metered in
                            Task { await downloads.resume(jobID, allowsMetered: metered) }
                        }
                    }
                }
                Button(cacheOperation ? "停止缓存" : "停止下载") { Task { await downloads.cancel(jobID) } }
            }
        }.appPageControlMotion()
    }

    private func activate() {
        guard !isSubmitting, !isRemoving else { return }
        if !isActive, !canResume, isDownloaded {
            confirmRemoval = true
            return
        }
        if isCached && status == nil { return }
        let jobID = state.jobID
        if isActive, let jobID { submit { await downloads.cancel(jobID) }; return }
        MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: downloads.network, playbackCache: cacheOperation) { metered in
            submit {
                if let jobID { await downloads.resume(jobID, allowsMetered: metered) }
                else { await downloads.enqueuePlaybackCacheUsingSettings(track: track, allowsMetered: metered) }
            }
        }
    }

    private func submit(_ operation: @escaping () async -> Void) {
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            await operation()
        }
    }

    private func removeDownload() {
        guard !isRemoving else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: [track.id])
            if !succeeded { ToastCenter.shared.show(HapticL10n.string( "部分下载未能移除，请重试")) }
        }
    }
}

/// "下载" as a submenu of tiers; the tier the setting picks is marked default.
/// A choice applies to this download only and leaves the setting alone.
struct DownloadQualityMenu: View {
    var title: LocalizedStringKey = "下载"
    var systemImage = "arrow.down.circle"
    var showsIcon = true
    let action: (AudioQuality) -> Void
    @ObservedObject private var settings = SettingsManager.shared

    var body: some View {
        Menu {
            let preferred = DownloadManager.manualSettingsQuality(settings)
            ForEach(DownloadQuality.fixedChoices) { choice in
                if let quality = choice.fixedQuality {
                    Button(quality == preferred ? HapticL10n.string( "\(choice.displayName)（默认）") : choice.displayName) {
                        action(quality)
                    }
                }
            }
        } label: {
            if showsIcon { Label(title, systemImage: systemImage) } else { Text(title) }
        }.appPageControlMotion()
    }
}

/// The ring is the only part that follows the byte counter, so it observes the
/// per-track fraction on its own and leaves the button's body alone.
private struct TrackDownloadButtonIcon: View {
    let isActive: Bool
    let isComplete: Bool
    let showsFraction: Bool
    @ObservedObject var progress: TrackProgressState

    var body: some View {
        DownloadButtonIcon(isActive: isActive, isComplete: isComplete, progress: showsFraction ? progress.fraction : nil,
                           size: 16, symbolSize: 12, completedSymbol: "arrow.down.circle.fill")
    }
}
