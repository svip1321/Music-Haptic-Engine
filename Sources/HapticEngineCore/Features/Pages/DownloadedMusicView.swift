import SwiftUI
import Combine

/// Projection only: the real manager remains authoritative for every read
/// and action. Publish a revision only when data shown by this page changes,
/// not when an unrelated background job changes its internal transport state.
@MainActor
final class DownloadLibraryPageRefresh:ObservableObject {
    private struct Collection:Equatable {
        let id:String
        let name:String
        let tracks:[Track]
    }
    private struct Snapshot:Equatable {
        let downloaded:[Track]
        let collections:[Collection]
        let manual:[ManualLocalCacheRow]
        let pendingCount:Int
        let ready:Bool
        let error:String?
    }
    @Published private(set) var revision:UInt=0
    private let manualOnly:Bool
    private var last:Snapshot
    private var subscriptions=Set<AnyCancellable>()
    private var queued=false

    init(manualOnly:Bool=false) {
        self.manualOnly=manualOnly
        last=Self.read(manualOnly:manualOnly)
        // The manager publishes willChange before it updates its derived
        // indexes. Coalesce to the end of this turn and read the real values.
        DownloadManager.shared.objectWillChange.sink { [weak self] _ in self?.schedule() }
            .store(in:&subscriptions)
        AccountStore.shared.$sessionRevision.sink { [weak self] _ in self?.schedule() }.store(in:&subscriptions)
        AccountStore.shared.$profile.sink { [weak self] _ in self?.schedule() }.store(in:&subscriptions)
    }
    private static func read(manualOnly:Bool)->Snapshot {
        let d=DownloadManager.shared
        return .init(downloaded:manualOnly ? [] : d.downloadedTracks.map(\.track),
                     collections:manualOnly ? [] : d.collections.map { .init(id:$0.id,name:$0.name,tracks:$0.tracks) },
                     manual:d.explicitLocalCaches,
                     pendingCount:manualOnly ? 0 : d.pendingJobs.count,
                     ready:manualOnly ? false : d.isReady,error:manualOnly ? nil : d.errorMessage)
    }
    private func schedule() {
        guard !queued else{return};queued=true
        DispatchQueue.main.async { [weak self] in
            guard let self else{return}
            self.queued=false
            let next=Self.read(manualOnly:self.manualOnly)
            guard next != self.last else{return}
            self.last=next;self.revision &+= 1
        }
    }
}

/// A music-library page, sharing the liked songs panel on iPad.
/// Only explicitly retained downloads belong here; automatic caches stay private.
struct DownloadedMusicView: View {
    @State private var refreshGate = PanelRefreshGate()
    var collectionID: String?
    private let downloads = DownloadManager.shared
    @StateObject private var pageRefresh=DownloadLibraryPageRefresh()
    private let player = PlayerService.shared
    @Environment(\.openDestination) private var openDestination
    private var trackLayout = MusicLibraryTrackLayout()
    @State private var filter = ""
    @State private var sort: MusicLibrarySort = .original
    @State private var isSelecting = false
    @State private var selectedIDs: Set<Int> = []
    @State private var confirmRemoval = false
    @State private var pendingRemoval: Set<Int> = []
    @State private var isRemoving = false
    #if os(iOS)
    @ObservedObject private var localMusic = LocalMusicLibrary.shared
    @Environment(\.scenePhase) private var downloadScenePhase
    private struct CoverRequest: Identifiable {
        let id = UUID()
        let scope: String
        let source: CloudCoverSource
    }
    @State private var coverRequest: CoverRequest?
    @State private var coverRevision: URL?
    private var coverScope: String {
        collectionID.map { "downloads:collection:" + $0 } ?? "downloads:all"
    }
    #endif

    init(collectionID: String? = nil) {
        self.collectionID = collectionID
    }

    private var collection: DownloadCollection? { downloads.collections.first { $0.id == collectionID } }
    private var tracks: [Track] { downloads.downloadedSongs(in: collectionID) }
    private var pendingCount: Int { downloads.pendingJobs.count }
    private var showsEmptyDownloads: Bool {
        #if os(iOS)
        return collectionID != nil || (localMusic.tracks.isEmpty && downloads.explicitLocalCaches.isEmpty)
        #else
        return true
        #endif
    }

    var body: some View {
        #if os(iOS)
        let title = collection?.name ?? HapticL10n.string( "本地歌曲")
        #else
        let title = collection?.name ?? HapticL10n.string( "已下载")
        #endif
        #if os(iOS)
        let scope = coverScope
        let _ = coverRevision
        let customCover = CloudCoverStorage.existing(scope)
        #else
        let customCover: URL? = nil
        #endif
        let downloaded = tracks
        let displayed = trackLayout.usesPanel ? sort.tracks(downloaded, matching: filter) : downloaded
        let downloadsLoading = !downloads.isReady && downloads.errorMessage == nil
        let visible = downloadsLoading ? [] : displayed
        #if os(iOS)
        // The footer uses the app-owned Files library; saved download collections don't.
        let imported: [Track] = collectionID == nil ? localMusic.tracks : []
        #else
        let imported: [Track] = []
        #endif
        let headerTracks = downloaded + imported
        let pageQueue = visible + imported
        let headerLoading = downloadsLoading && pageQueue.isEmpty
        TrackListScrollView(trackIDs: visible.map(\.id)) {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if headerLoading {
                    MusicLibraryHeaderSkeleton(showsSaveButton: false)
                } else if isSelecting {
                    selectionHeader(tracks: displayed)
                } else if trackLayout.usesPanel {
                    MusicLibraryHeader(title: title,
                                       icon: "arrow.down.circle.fill", tracks: headerTracks,
                                       filter: $filter, sort: $sort, selectDownloads: {
                                           selectedIDs = []
                                           isSelecting = true
                                       }, canSelectDownloads: !downloaded.isEmpty,
                                       canPlayTracks: !pageQueue.isEmpty,
                                       downloadTaskCount: pendingCount, openDownloadTasks: {
                                           openDestination(.downloadTasks)
                                       }, customArtworkURL: customCover) {
                        player.play(tracks: pageQueue, source: .none)
                    }
                    #if os(iOS)
                    .environment(\.openCloudCoverSource, { source in
                        coverRequest = CoverRequest(scope: scope, source: source)
                    })
                    .environment(\.editableCoverAccessibilityLabel, Text("\(title)封面"))
                    #endif
                } else { header(tracks: displayed, playQueue: pageQueue) }

                if !downloads.isReady, downloads.errorMessage == nil {
                    MusicLibraryLoadingView()
                } else if let error = downloads.errorMessage, displayed.isEmpty {
                    EmptyStateView(icon: "exclamationmark.triangle", title: "无法读取下载", subtitle: LocalizedStringKey(error))
                        .frame(minHeight: 300)
                } else if displayed.isEmpty && showsEmptyDownloads {
                    EmptyStateView(icon: "arrow.down.circle", title: "还没有下载歌曲")
                        .frame(minHeight: 300)
                }
            }
        } rows: { layout in
            TrackListView(tracks: visible, style: trackLayout.usesPanel ? .likedMusic : .full,
                          showsLikeButton: !trackLayout.usesPanel, showsAlbumSubtitle: trackLayout.usesPanel,
                          columns: trackLayout.columns, source: .none, selection: isSelecting ? $selectedIDs : nil,
                          layout: layout)
                #if os(iOS)
                .environment(\.fullSongContextPreview, !isSelecting)
                #endif
                .disabled(isRemoving)
                .musicLibraryTrackPanel(trackLayout.usesPanel)
        } footer: {
            #if os(iOS)
            if collectionID == nil && !isSelecting {
                LocalMusicSection(library: localMusic, cachedRows: downloads.explicitLocalCaches, playCached: { row, rows in
                    player.playExplicitLocalCaches(rows, startAt: row)
                }, removeCached: { row in
                    Task { await downloads.removeExplicitLocalCache(row) }
                })
                    .task {
                        await downloads.start()
                        await downloads.backfillDownloadedDisplay()
                    }
            }
            #endif
            PlayerClearanceSpacer()
        }
        .loadingCrossfade(headerLoading)
        .phoneCoverFlow(title: title, tracks: pageQueue, isLoading: headerLoading,
                        cover: nil, source: .none, context: nil)
        // NavigationStack keeps its previous page behind this destination.
        // Give the music page a surface so transparent scroll content cannot
        // show the previous list through a saved-collection page.
        .modifier(DownloadedCollectionBackground(isSavedCollection: collectionID != nil,
                                                 artwork: customCover?.absoluteString ?? tracks.first?.album.picUrl))
        .musicLibraryNavigationTitle(title, enabled: trackLayout.usesPanel)
        #if os(iOS)
        .navigationBarTitleDisplayMode(trackLayout.usesPanel || collectionID != nil ? .inline : .large)
        // A round trip to Files may be shorter than the normal cache interval.
        .onChange(of: downloadScenePhase) { phase in
            if phase == .background { refreshGate.invalidate() }
        }
        .sheet(item: $coverRequest) { request in
            CloudCoverEditor(scope: request.scope, initialSource: request.source) { url in
                guard coverScope == request.scope else { return }
                coverRevision = url
            }
        }
        #endif
        .panelRefresh(key: "downloads") { force in
            #if os(iOS)
            if force, collectionID == nil { await localMusic.refresh() }
            #endif
            await downloads.start()
            guard let ticket = refreshGate.begin(key: "downloads", lifetime: 60, force: force) else { return }
            await downloads.refreshLibrary()
            refreshGate.finish(ticket, success: true)
        }
        .toolbar {
            if !trackLayout.usesPanel || isSelecting {
                ToolbarItem(placement: .primaryAction) {
                    Button(isSelecting ? HapticL10n.string( "完成") : HapticL10n.string( "选择")) {
                        selectedIDs = []
                        isSelecting.toggle()
                    }
                    .disabled(isRemoving || (!isSelecting && displayed.isEmpty))
                    .accessibilityIdentifier("select-downloads").appPageControlMotion()
                }
            }
        }
        .onChange(of: displayed.map(\.id)) { ids in
            selectedIDs.formIntersection(ids)
            if ids.isEmpty { isSelecting = false }
        }
        .alert("移除所选的 \(pendingRemoval.count) 首下载？", isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeSelection() }
            Button("取消", role: .cancel) {}
        } message: { Text("歌曲仍会保留在歌单中。") }
    }

    private func selectionHeader(tracks: [Track]) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            Text("已选择 \(selectedIDs.count) 首")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            let ids = Set(tracks.map(\.id))
            let allSelected = !ids.isEmpty && ids.isSubset(of: selectedIDs)
            Button(allSelected ? HapticL10n.string( "取消全选") : HapticL10n.string( "全选")) {
                selectedIDs = allSelected ? [] : ids
            }
            .keyboardShortcut("a", modifiers: .command)
            .accessibilityIdentifier("select-all-downloads").appPageControlMotion()
            Button("移除下载", role: .destructive) {
                pendingRemoval = selectedIDs.intersection(ids)
                confirmRemoval = true
            }
            .disabled(selectedIDs.isEmpty)
            .accessibilityIdentifier("remove-selected-downloads").appPageControlMotion()
        }
        .font(Theme.Typography.body.weight(.medium))
        .buttonStyle(.borderless)
        .disabled(isRemoving)
        .padding(.horizontal, Theme.Layout.contentInset)
        .pageHeaderTopPadding(Theme.Spacing.control)
    }

    private func removeSelection() {
        let ids = pendingRemoval
        guard !ids.isEmpty else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: ids)
            selectedIDs.subtract(ids)
            pendingRemoval = []
            if !succeeded { ToastCenter.shared.show(HapticL10n.string( "部分下载未能移除，请重试")) }
        }
    }

    private func header(tracks: [Track], playQueue: [Track]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.small) {
                songCount(tracks: tracks)
                Spacer(minLength: 12)
                actionRow(tracks: playQueue)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                songCount(tracks: tracks)
                ViewThatFits(in: .horizontal) {
                    actionRow(tracks: playQueue)
                    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                        downloadQueueButton
                        playAllButton(tracks: playQueue)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.Layout.contentInset)
        .pageHeaderTopPadding(Theme.Spacing.control)
    }

    private func songCount(tracks: [Track]) -> some View {
        Text("已下载 \(tracks.count) 首")
            .font(Theme.Typography.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .appPageElementMotion(.detail)
    }

    private func actionRow(tracks: [Track]) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            downloadQueueButton
            playAllButton(tracks: tracks)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var downloadQueueButton: some View {
        DownloadTasksButton(count: pendingCount, compact: true) { openDestination(.downloadTasks) }
    }

    private func playAllButton(tracks: [Track]) -> some View {
        Button {
            player.play(tracks: tracks, source: .none)
        } label: {
            Label("播放全部", systemImage: "play.fill")
                .font(Theme.Typography.body.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, Theme.Spacing.component)
                .padding(.vertical, Theme.Spacing.small)
                .background(Theme.accentGradient, in: Capsule())
        }
        .buttonStyle(.pressable)
        .disabled(tracks.isEmpty).appPageControlMotion()
    }
}

/// Secondary download controls follow the music pages' spacing and row styling.
struct DownloadTasksView: View {
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var confirmCancelAll = false

    private var displayedJobs: [DownloadJob] {
        let jobs = downloads.pendingJobs
        let cached=downloads.explicitlyCachedTrackIDs
        var seen: Set<Int> = []
        let completed = downloads.jobs.reversed().filter {
            $0.kind == .playbackCache && $0.status == .complete && !$0.owners.isEmpty
                && cached.contains($0.track.id)
                && seen.insert($0.track.id).inserted
        }
        return jobs.filter { $0.status.isWorking } + jobs.filter { !$0.status.isWorking } + Array(completed.prefix(30))
    }

    var body: some View {
        let displayed=displayedJobs
        let pending=downloads.pendingJobs
        return ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                HStack(spacing: Theme.Spacing.small) {
                    Text("任务：\(pending.count)")
                        .font(Theme.Typography.caption).foregroundStyle(.secondary)
                    Spacer()
                    taskButton("全部暂停", icon: "pause.fill", enabled: pending.contains { [.queued, .resolving, .downloading, .waitingNetwork].contains($0.status) }) {
                        Task { await downloads.pauseAll() }
                    }
                    taskButton("继续全部", icon: "play.fill", enabled: pending.contains { $0.status.canResume }) {
                        let count = downloads.pendingJobs.filter { $0.status.canResume }.count
                        MeteredDownloadCenter.shared.request(bulk: true, count: count, network: downloads.network) { metered in
                            Task { await downloads.resumeAll(allowsMetered: metered) }
                        }
                    }
                    Menu {
                        Button("重试失败任务") {
                            let count = downloads.pendingJobs.filter { [.failed, .unavailable].contains($0.status) }.count
                            MeteredDownloadCenter.shared.request(bulk: true, count: count, network: downloads.network) { metered in
                                Task { await downloads.resumeAll(failedOnly: true, allowsMetered: metered) }
                            }
                        }
                        Button("取消未完成任务", role: .destructive) { confirmCancelAll = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(Theme.Typography.body.weight(.semibold))
                            .frame(width: 30, height: 30)
                            .background(.primary.opacity(0.06), in: Circle())
                            .appPageNativeControlMotion("download-more")
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    #endif
                    .fixedSize()
                    .accessibilityLabel("更多下载操作")
                    .disabled(pending.isEmpty)
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .pageHeaderTopPadding(Theme.Spacing.control)

                if displayed.isEmpty {
                    EmptyStateView(icon: "arrow.down.circle", title: "暂无缓存或下载任务")
                        .frame(minHeight: 300)
                } else {
                    LazyVStack(spacing: Theme.Spacing.small) {
                        ForEach(displayed) { job in
                            DownloadTaskRow(job: job, manager: downloads, progress: downloads.progress)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.trackListInset)
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("缓存和下载任务")
        .task { await downloads.start() }
        .alert("取消未完成的下载？", isPresented: $confirmCancelAll) {
            Button("取消下载", role: .destructive) {
                Task { await downloads.cancelAll() }
            }
            Button("保留任务", role: .cancel) {}
        } message: { Text("已完成的下载会保留。") }
    }

    private func taskButton(_ title: LocalizedStringKey, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(Theme.Typography.body.weight(.medium))
                .padding(.horizontal, Theme.Spacing.component).padding(.vertical, Theme.Spacing.small)
                .background(.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled).appPageControlMotion()
    }
}

private struct DownloadTaskRow: View {
    let job: DownloadJob
    let manager: DownloadManager
    let progress: DownloadProgress
    @ObservedObject private var network=DownloadNetworkDisplay.shared
    @State private var isHovering = false
    @ScaledMetric(relativeTo: .body) private var artworkSize: CGFloat = 42
    private var isPlaybackCache: Bool { job.kind == .playbackCache }
    private var statusLabel: String {
        guard isPlaybackCache else { return job.status.label }
        switch job.status {
        case .complete: return HapticL10n.string( "已缓存")
        case .downloading, .resolving, .verifying: return HapticL10n.string( "缓存中…")
        case .failed, .unavailable: return HapticL10n.string( "缓存失败")
        default: return job.status.label
        }
    }
    private var waitsForWiFi: Bool {
        job.status == .waitingNetwork && network.value.connected && !network.value.permits(job)
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.control) {
            CachedAsyncImage(url: job.track.album.picUrl?.resizedImageURL(160), animated: false)
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                HStack(spacing: Theme.Spacing.small) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                        Text(job.track.name).font(Theme.Typography.body.weight(.medium)).lineLimit(1)
                        Text(job.track.artistNames).font(Theme.Typography.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    #if os(iOS)
                    ModelAlignmentRowBadge(track: job.track, fallback: job.status == .complete ? .verified : .none)
                    #endif
                    if job.status == .complete {
                        #if os(macOS)
                        VerifiedDownloadBadge().accessibilityHidden(true)
                        #endif
                    } else if job.status.canResume {
                        control(job.status == .paused ? "play.fill" : "arrow.clockwise", title: isPlaybackCache ? "继续缓存" : "继续下载") {
                            MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: manager.network, playbackCache: isPlaybackCache) { metered in
                                Task { await manager.resume(job.id, allowsMetered: metered) }
                            }
                        }
                    } else if [.queued, .resolving, .downloading].contains(job.status) {
                        control("pause.fill", title: isPlaybackCache ? "暂停缓存" : "暂停下载") { Task { await manager.pause(job.id) } }
                    }
                    if job.status != .complete {
                        control("xmark", title: isPlaybackCache ? "取消缓存" : "取消下载") { Task { await manager.cancel(job.id) } }
                    }
                }
                DownloadTaskByteReadout(job:job,progress:progress,
                                        statusLabel:waitsForWiFi ? HapticL10n.string("等待 Wi-Fi") : statusLabel)
                if let message = job.errorMessage {
                    Text(message).font(Theme.Typography.caption).foregroundStyle(.secondary)
                }
                if waitsForWiFi {
                    Button(isPlaybackCache ? "使用当前网络缓存" : "使用当前网络下载") { Task { await manager.resume(job.id, allowsMetered: true) } }
                        .font(Theme.Typography.caption).buttonStyle(.plain).foregroundStyle(Theme.accent)
                        .appPageControlMotion()
                }
            }
        }
        .padding(Theme.Spacing.control)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
            .fill(isHovering ? Color.primary.opacity(0.06) : .clear))
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
    }

    private func control(_ icon: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                #if os(macOS)
                .frame(width: 28, height: 28)
                #else
                .frame(width: 44, height: 44)
                #endif
                .appPageNativeControlMotion("download-task:\(icon)")
        }
        .buttonStyle(.pressable)
        .foregroundStyle(.secondary)
        .accessibilityLabel(title)
    }
}

/// Per-job byte presentation. A transport event for another song does not
/// rebuild this readout, and a byte change does not re-render cover, badges,
/// text or controls of its own row.
private struct DownloadTaskBytes:Equatable {
    let received:Int64
    let expected:Int64
    init(_ value:DownloadProgress.Value) { received=value.received;expected=value.expected }
}
private struct DownloadTaskByteReadout:View {
    let job:DownloadJob
    let progress:DownloadProgress
    let statusLabel:String
    @State private var live:DownloadTaskBytes?
    init(job:DownloadJob,progress:DownloadProgress,statusLabel:String) {
        self.job=job;self.progress=progress;self.statusLabel=statusLabel
        _live=State(initialValue:progress.values[job.id].map(DownloadTaskBytes.init))
    }
    var body:some View {
        let received=live?.received ?? job.receivedBytes
        let expected=live?.expected ?? job.expectedBytes
        VStack(alignment:.leading,spacing:Theme.Spacing.small) {
            if [.downloading,.waitingNetwork,.paused].contains(job.status),expected>0 {
                ProgressView(value:min(1,Double(received)/Double(expected)))
                    .tint(Theme.accent).controlSize(.small)
            }
            HStack {
                Text(statusLabel)
                Spacer(minLength:8)
                if expected>0 {
                    Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))")
                        .monospacedDigit()
                }
            }.font(Theme.Typography.caption).foregroundStyle(.secondary)
        }
        .onReceive(progress.$values.map { $0[job.id].map(DownloadTaskBytes.init) }.removeDuplicates()) { next in
            if live != next {live=next}
        }
    }
}

struct TrackDownloadActions: View {
    let track: Track
    var showsIcons = false
    var permitsAction: () -> Bool = { true }
    @ObservedObject private var downloads = DownloadManager.shared

    private var job: DownloadJob? { downloads.pendingJobsByTrackID[track.id] }
    private var isCached: Bool { downloads.explicitlyCachedTrackIDs.contains(track.id) }

    var body: some View {
        if track.platformSong?.kugouCloud == nil { downloadBody }
    }

    @ViewBuilder private var downloadBody: some View {
        if let job, [.queued, .resolving, .downloading, .verifying, .waitingNetwork].contains(job.status) {
            if job.status != .verifying {
                Button { if permitsAction() { Task { await downloads.pause(job.id) } } } label: {
                    actionLabel(job.kind == .playbackCache ? "暂停缓存" : "暂停下载", systemImage: "pause")
                }
            }
            Button(role: .destructive) { if permitsAction() { Task { await downloads.cancel(job.id) } } } label: {
                actionLabel(job.kind == .playbackCache ? "取消缓存" : "取消下载", systemImage: "xmark")
            }
        } else if let job, job.status.canResume {
            Button { if permitsAction() { resume(job) } } label: {
                actionLabel(job.kind == .playbackCache ? "继续缓存" : "继续下载", systemImage: "play")
            }
        } else if downloads.isDownloaded(trackID: track.id) {
            Button(role: .destructive) { if permitsAction() { Task { await downloads.deleteLocalAudio(trackID: track.id) } } } label: {
                actionLabel("移除下载", systemImage: "trash")
            }
        } else {
            if isCached {
                Label("已缓存", systemImage: "checkmark.circle")
            } else {
                Button {
                    guard permitsAction() else { return }
                    MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: downloads.network, playbackCache: true) { metered in
                        Task { await downloads.enqueuePlaybackCacheUsingSettings(track: track, allowsMetered: metered) }
                    }
                } label: {
                    actionLabel("缓存整首", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    @ViewBuilder
    private func actionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        if showsIcons { Label(title, systemImage: systemImage) }
        else { Text(title) }
    }

    private func resume(_ job: DownloadJob) {
        MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: downloads.network,
                                             playbackCache: job.kind == .playbackCache) { metered in
            Task { await downloads.resume(job.id, allowsMetered: metered) }
        }
    }
}

/// Only the visible progress glyph subscribes to transfer bytes; the
/// native context menu and its actions never observe them.
private struct DownloadCollectionProgressIcon:View {
    let ids:Set<Int>
    let jobs:[DownloadJob]
    let saved:Set<Int>
    let active:Bool
    let complete:Bool
    let compact:Bool
    @ObservedObject private var progress=DownloadManager.shared.progress
    private var fraction:Double? {
        guard !ids.isEmpty else{return nil}
        let byID=Dictionary(jobs.map { ($0.track.id,$0) },uniquingKeysWith:{first,_ in first})
        let total=ids.reduce(0.0) { sum,id in
            sum+(byID[id].flatMap {progress.fraction(for:$0)} ?? (saved.contains(id) ? 1:0))
        }
        return total>0 ? total/Double(ids.count):nil
    }
    var body:some View {
        DownloadButtonIcon(isActive:active,isComplete:complete,progress:fraction,
                           size:compact ? 21:19,symbolSize:compact ? 16:14,completedSymbol:"checkmark")
    }
}

struct DownloadCollectionButton: View {
    let tracks: [Track]
    let owner: String
    let name: String
    var enabled = true
    var compact = false
    var menuPresentation = false
    @ObservedObject private var downloads = DownloadManager.shared
    @EnvironmentObject private var settings: SettingsManager
    @State private var isSubmitting = false
    @State private var confirmRemoval = false
    @State private var pendingRemoval: Set<Int> = []
    @State private var isRemoving = false

    private var collectionJobs: [DownloadJob] { downloads.jobs.filter { $0.owners.contains(owner) } }
    private var downloadedIDs: Set<Int> {
        downloads.downloadedTrackIDs.intersection(tracks.map(\.id))
    }
    private var finishedIDs: Set<Int> {
        downloadedIDs.union(downloads.explicitlyCachedTrackIDs.intersection(tracks.map(\.id)))
    }
    private var isComplete: Bool {
        !tracks.isEmpty && Set(tracks.map(\.id)).count == finishedIDs.count
    }
    private var isAllSaved: Bool {
        !tracks.isEmpty && Set(tracks.map(\.id)).count == downloadedIDs.count
    }
    private var collectionIsCache: Bool {
        !collectionJobs.contains { $0.kind != .playbackCache && $0.status != .complete }
    }
    private var removalTitle: String {
        owner.hasPrefix("album:") ? HapticL10n.string( "要移除此专辑的所有下载吗？") : HapticL10n.string( "要移除此歌单的所有下载吗？")
    }
    private var removalAction: String {
        owner.hasPrefix("album:") ? HapticL10n.string( "移除专辑下载") : HapticL10n.string( "移除歌单下载")
    }
    private var isActive: Bool { collectionJobs.contains { $0.status.isInProgress } }
    private var canResume: Bool { collectionJobs.contains { $0.status.canResume && $0.status != .waitingNetwork } }
    private var title: String {
        if isActive || isSubmitting { return collectionIsCache ? HapticL10n.string( "停止缓存") : HapticL10n.string( "停止下载") }
        if canResume { return collectionIsCache ? HapticL10n.string( "继续缓存") : HapticL10n.string( "继续下载") }
        if isAllSaved { return removalAction }
        if isComplete { return HapticL10n.string( "已缓存全部") }
        return HapticL10n.string( "缓存全部")
    }

    var body: some View {
        if !tracks.contains(where: { $0.platformSong?.kugouCloud != nil }) { downloadBody }
    }

    @ViewBuilder private var downloadBody: some View {
        actionButton
        if menuPresentation { auxiliaryActions }
    }

    private var actionButton: some View {
        Button(action: activate) {
            if menuPresentation {
                Label(title, systemImage: isActive ? "stop.circle" : (isComplete ? "checkmark.circle" : "arrow.down.circle"))
            } else {
                DownloadCollectionProgressIcon(ids:Set(tracks.map(\.id)),jobs:collectionJobs,
                                               saved:finishedIDs,active:isActive || isSubmitting,
                                               complete:isComplete && !canResume && !isActive,compact:compact)
                    .foregroundStyle(Theme.accent)
                    .frame(width: compact ? 38 : 34, height: compact ? 38 : 34)
                    .background(.primary.opacity(0.06), in: Circle())
                    .appPageControlMotion()
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(title)
        .accessibilityIdentifier("collection-download-\(owner)")
        .help(title)
        .disabled(isSubmitting || isRemoving || (!isActive && !canResume && (!enabled || tracks.isEmpty)))
        .alert(removalTitle, isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeDownloads() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("其他歌单中的相同歌曲也会移除下载。")
        }
        .contextMenu {
            if !menuPresentation { auxiliaryActions }
        }
    }

    @ViewBuilder
    private var auxiliaryActions: some View {
        if collectionJobs.contains(where: { [.queued, .resolving, .downloading, .waitingNetwork].contains($0.status) }) {
            Button(collectionIsCache ? "暂停缓存" : "暂停下载") {
                Task { await downloads.pauseCollection(owner)
                }
            }
        }
        if canResume && !menuPresentation {
            Button(collectionIsCache ? "继续缓存" : "继续下载") {
                let count = collectionJobs.filter { $0.status.canResume }.count
                MeteredDownloadCenter.shared.request(bulk: true, count: count, network: downloads.network, playbackCache: collectionIsCache) { metered in
                    Task { await downloads.resumeCollection(owner, allowsMetered: metered) }
                }
            }
        }
        if canResume || (isActive && !menuPresentation) {
            Button(collectionIsCache ? "停止缓存" : "停止下载") {
                Task { await downloads.cancelCollection(owner) }
            }
        }
        if !downloadedIDs.isEmpty && (!menuPresentation || !isAllSaved) {
            Button(removalAction, role: .destructive) { requestRemoval() }
        }
    }

    private func activate() {
        guard !isSubmitting, !isRemoving else { return }
        if !isActive && !canResume && isComplete {
            if isAllSaved { requestRemoval() }
            return
        }
        if isActive {
            isSubmitting = true
            Task {
                defer { isSubmitting = false }
                await downloads.cancelCollection(owner)
            }
            return
        }
        MeteredDownloadCenter.shared.request(bulk: true, count: tracks.count, network: downloads.network, playbackCache: collectionIsCache) { metered in
            isSubmitting = true
            Task {
                defer { isSubmitting = false }
                if canResume {
                    await downloads.resumeCollection(owner, allowsMetered: metered)
                    return
                }
                _ = await downloads.enqueuePlaybackCacheUsingSettings(tracks: tracks, owner: owner, name: name,
                                                                     allowsMetered: metered)
            }
        }
    }

    private func requestRemoval() {
        pendingRemoval = downloadedIDs
        guard !pendingRemoval.isEmpty else { return }
        confirmRemoval = true
    }

    private func removeDownloads() {
        let ids = pendingRemoval
        guard !ids.isEmpty, !isRemoving else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: ids)
            pendingRemoval = []
            if !succeeded { ToastCenter.shared.show(HapticL10n.string( "部分下载未能移除，请重试")) }
        }
    }
}


private struct DownloadedCollectionBackground: ViewModifier {
    let isSavedCollection: Bool
    let artwork: String?

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if isSavedCollection {
            content.musicLibraryFixedAlbumBackground()
        } else {
            content.musicLibraryArtworkBackground(artwork)
        }
        #else
        content.musicLibraryArtworkBackground(artwork)
        #endif
    }
}
