import SwiftUI
import Combine

enum TrackRowStyle {
    /// Artwork + album column (playlists, search, daily).
    case full
    /// Track number, no artwork (album pages).
    case albumTrack
    /// Compact with artwork, no album column (artist hot songs, panels).
    case compact
    /// Spacious rows in the iPad liked music panel.
    case likedMusic

    var desktopRowHeight: CGFloat { Theme.Layout.trackRowHeight }
}

enum RecommendationContext {
    case daily
    case radar
}

/// Song rows need playback identity and indicator state, never the playback clock.
@MainActor
private final class TrackRowPlaybackState: ObservableObject {
    struct Snapshot: Equatable {
        var trackID: Int?
        var isPlaying: Bool
        var showNowPlaying: Bool
    }

    struct RowSnapshot: Equatable {
        var isCurrent: Bool
        var isPlaying: Bool
        var showNowPlaying: Bool
    }

    static func project(_ snapshot: Snapshot, ids: [Int]) -> RowSnapshot {
        let current = snapshot.trackID.map { ids.contains($0) } ?? false
        // Neither playback status nor player presentation affects unrelated
        // cells. Their snapshot is always the same, including song changes.
        return .init(isCurrent: current, isPlaying: current && snapshot.isPlaying,
                     showNowPlaying: current && snapshot.showNowPlaying)
    }

    static let shared = TrackRowPlaybackState()
    @Published private(set) var snapshot: Snapshot
    private var subscription: AnyCancellable?

    private init() {
        let player = PlayerService.shared
        snapshot = Snapshot(trackID: player.currentTrack?.id, isPlaying: player.isPlaying,
                            showNowPlaying: player.showNowPlaying)
        subscription = Publishers.CombineLatest3(
            player.$currentTrack.map { $0?.id }.removeDuplicates(),
            player.$isPlaying.removeDuplicates(),
            player.$showNowPlaying.removeDuplicates()
        )
        .map { Snapshot(trackID: $0.0, isPlaying: $0.1, showNowPlaying: $0.2) }
        .removeDuplicates()
        .sink { [weak self] in self?.snapshot = $0 }
    }
}

// MARK: - Row

private struct DenseTrackRowsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Song rows use the compact home metrics.
    var denseTrackRows: Bool {
        get { self[DenseTrackRowsKey.self] }
        set { self[DenseTrackRowsKey.self] = newValue }
    }
}

private struct TrackVersionsKey: EnvironmentKey {
    static let defaultValue: [Int: [AggregateSearch.Hit<Track>]] = [:]
}
extension EnvironmentValues {
    /// The platforms offering each listed song, the listed one first.
    var trackVersions: [Int: [AggregateSearch.Hit<Track>]] {
        get { self[TrackVersionsKey.self] }
        set { self[TrackVersionsKey.self] = newValue }
    }
}

private struct ShowsTrackPlatformMarksKey: EnvironmentKey {
    static let defaultValue = true
}
extension EnvironmentValues {
    /// Whether rows mark the platforms in `trackVersions`; the versions still
    /// drive the playing state and the version menu when hidden.
    var showsTrackPlatformMarks: Bool {
        get { self[ShowsTrackPlatformMarksKey.self] }
        set { self[ShowsTrackPlatformMarksKey.self] = newValue }
    }
}

struct TrackRow: View {
    @Environment(\.appSongRowTap) private var appSongRowTap
    #if os(iOS)
    @Environment(\.cloudManualLyricsAction) private var cloudManualLyricsAction
    @Environment(\.fullSongContextPreview) private var fullSongContextPreview
    @Environment(\.keepsSongMenuPreview) private var keepsSongMenuPreview
    @Environment(\.songMenuSession) private var songMenuSession
    @State private var manualArtwork: String?
    @State private var manualArtworkRevision = 0
    private var cloudCoverAccount: String? {
        guard cloudManualLyricsAction != nil else { return nil }
        return AggregateMode.shared.userID(of: track.provider)
    }
    private var rowArtworkAddress: String? { manualArtwork ?? track.album.picUrl }

    #endif
    /// Shared with the home chart header to keep its disclosure on the rank centerline.
    static let chartRankColumnWidth: CGFloat = 52

    let track: Track
    let index: Int
    var style: TrackRowStyle = .full
    var showsLikeButton = true
    var highlightsTopRanks = false
    var chartRank: Int?
    var chartGrowthRatio: Double?
    var previousChartRank: Int?
    var showsDuration = true
    var showsTrailingActions = true
    var showsAlbumSubtitle = false
    var playability: TrackPlayability = .playable
    /// Extra trailing text (e.g. play count for recents).
    var trailingText: String?
    /// Set when the row lives inside a user's own playlist (enables 删除).
    var removableFromPlaylistID: Int?
    var onRemoved: (() -> Void)?
    var onRecommendationReduced: ((Track) -> Void)?
    var onDeleteFromCloud: ((Track) -> Void)?
    let onPlay: () -> Void

    private let player = PlayerService.shared
    @State private var rowPlayback: TrackRowPlaybackState.RowSnapshot?
    private var playbackIDs: [Int] { [track.id] + versions.map { $0.item.id } }
    private var playbackPresentation: TrackRowPlaybackState.RowSnapshot {
        rowPlayback ?? TrackRowPlaybackState.project(TrackRowPlaybackState.shared.snapshot, ids: playbackIDs)
    }
    private func updatePlaybackPresentation(_ snapshot: TrackRowPlaybackState.Snapshot) {
        let next = TrackRowPlaybackState.project(snapshot, ids: playbackIDs)
        if next != rowPlayback { rowPlayback = next }
    }
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openDestination) private var openDestination
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var compactArtworkSize: CGFloat = Theme.Layout.trackArtworkSize
    @ScaledMetric(relativeTo: .body) private var compactRowHeight: CGFloat = Theme.Layout.trackRowHeight
    @ScaledMetric(relativeTo: .body) private var denseArtworkSize: CGFloat = Theme.Layout.denseTrackArtworkSize
    @ScaledMetric(relativeTo: .body) private var denseRowHeight: CGFloat = Theme.Layout.denseTrackRowHeight
    @Environment(\.denseTrackRows) private var denseRows
    @Environment(\.trackVersions) private var trackVersions
    @Environment(\.showsTrackPlatformMarks) private var showsPlatformMarks
    @ScaledMetric(relativeTo: .body) private var compactAlbumRowHeight: CGFloat = 50
    // Native cells retain this view graph when rebound to another song. Scope
    // transient state and asynchronous completions to the song they belong to.
    @State private var hoveredTrackID: Int?
    #if os(iOS)
    @State private var addToPlaylistTrack: Track?
    @State private var pendingSongRemoval: SongRemoval?
    @State private var menuAlignmentTarget: Track?
    private struct SongRemoval {
        let owner: MusicAlignmentTrackKey
        let name: String
        let playlistID: Int
        let trackID: Int
    }
    @State private var showModelLanguagePicker = false
    @State private var isCorrectingModelLanguage = false
    private let modelAlignmentStatus = MusicAlignmentJobs.shared.display
    @State private var menuSnapshot: AlignmentMenuSnapshot?
    private var displayedMenuSnapshot: AlignmentMenuSnapshot {
        menuSnapshot ?? modelAlignmentStatus.menuSnapshot(MusicAlignmentTrackKey(track))
    }

    /// The song whose row is showing the tap highlight (cell-reuse safe).
    @State private var tapHighlightTrackID: Int?
    @State private var tapHighlightTask: Task<Void, Never>?
    #endif
    @State private var reducingRecommendationIDs: Set<Int> = []
    /// Only this track's download state, so another row's transfer cannot
    /// re-evaluate this body four times a second.
    @ObservedObject private var downloadState: TrackDownloadState

    init(track: Track, index: Int, style: TrackRowStyle = .full, playability: TrackPlayability = .playable,
         highlightsTopRanks: Bool = false, showsDuration: Bool = true, showsTrailingActions: Bool = true, showsLikeButton: Bool = true, showsAlbumSubtitle: Bool = false,
         chartRank: Int? = nil, previousChartRank: Int? = nil, chartGrowthRatio: Double? = nil,
         trailingText: String? = nil, removableFromPlaylistID: Int? = nil, onRemoved: (() -> Void)? = nil,
         onRecommendationReduced: ((Track) -> Void)? = nil, onDeleteFromCloud: ((Track) -> Void)? = nil, onPlay: @escaping () -> Void) {
        self.chartGrowthRatio = chartGrowthRatio
        self.chartRank = chartRank
        self.previousChartRank = previousChartRank
        self.onDeleteFromCloud = onDeleteFromCloud
        self.track = track
        self.index = index
        self.style = style
        self.showsTrailingActions = showsTrailingActions
        self.showsDuration = showsDuration
        self.highlightsTopRanks = highlightsTopRanks
        self.showsLikeButton = showsLikeButton
        self.showsAlbumSubtitle = showsAlbumSubtitle
        self.playability = playability
        self.trailingText = trailingText
        self.removableFromPlaylistID = removableFromPlaylistID
        self.onRemoved = onRemoved
        self.onRecommendationReduced = onRecommendationReduced
        self.onPlay = onPlay
        _downloadState = ObservedObject(wrappedValue: DownloadManager.shared.trackState(for: track.id))
    }

    private var versions: [AggregateSearch.Hit<Track>] { trackVersions[track.id] ?? [] }
    private var isCurrent: Bool { playbackPresentation.isCurrent }
    private var isHovering: Bool { hoveredTrackID == track.id }
    private var isReducingRecommendation: Bool { reducingRecommendationIDs.contains(track.id) }
    private var isOffline: Bool { downloadState.isOffline }
    private var isPlayable: Bool { playability == .playable || isOffline }
    private var needsNetwork: Bool { downloadState.needsNetwork }
    private var showsArtwork: Bool {
        #if os(iOS)
        return true
        #else
        return style != .albumTrack
        #endif
    }

    private var hidesLeadingIndex: Bool {
        if chartRank != nil { return true }
        #if os(iOS)
        return !highlightsTopRanks
        #else
        return !highlightsTopRanks
        #endif
    }

    private var isCompact: Bool { true }

    private var trackRowSurface: some View {
        HStack(spacing: Theme.Spacing.control) {
            if !hidesLeadingIndex {
                leadingIndicator.appPageControlMotion(.rowText)
            }

            if showsArtwork {
                artwork
            }

            VStack(alignment: .leading, spacing: denseRows ? Theme.Spacing.micro : Theme.Spacing.tight) {
                songTitle
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .appPageNativePairLine(0,key:"song:\(track.name):\(track.subtitle ?? ""):\(isCurrent):\(style)")
                HStack(spacing: Theme.Spacing.tight + 2) {
                    if showsPlatformMarks {
                        PlatformMarkRow(providers:versions.map(\.provider),size:14)
                            .appPageNativePairLine(1,key:"song-platforms:\(versions.map(\.provider))")
                    }
                    if showsAlbumSubtitle, !track.album.name.isEmpty {
                        Text("\(track.artistNames)\(!isCompact && style == .likedMusic ? " · " : " - ")\(track.album.name)")
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .appPageNativePairLine(1,key:"artist-album:\(track.artistNames):\(track.album.name)")
                    } else {
                        artistLinks.appPageNativePairLine(1,key:"artist:\(track.artistNames)")
                    }
                }
            }
            .appPageElementMotion(.rowText, pairedText: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            if style == .full && !isCompact {
                if track.album.id != 0, !track.album.name.isEmpty {
                    Button {
                        openDestination(.album(track.album.id))
                    } label: {
                        Text(track.album.name)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开专辑：\(track.album.name)")
                    .frame(maxWidth: 220, alignment: .leading)
                    .appPageControlMotion(.rowText)
                } else {
                    Text(track.album.name)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 220, alignment: .leading)
                }
            }

            if let reason = playability.reason, !isOffline {
                Text(reason)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                    .appPageControlMotion(.rowText)
            }

            if let trailingText {
                Text(trailingText)
                    .font(Theme.Typography.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .appPageControlMotion(.rowText)
            }

            if showsTrailingActions {
                likeAndDuration
                    .appPageElementMotion(.rowText,allowed:!newControlsEnabled)
                    .padding(.leading, Theme.Spacing.control)
            } else {
                #if os(iOS)
                ModelAlignmentRowBadge(track: track)
                    .appPageElementMotion(.rowText)
                #endif
            }
        }
        .padding(.horizontal, Theme.Layout.trackRowHorizontalInset)
        .padding(.vertical, denseRows ? Theme.Spacing.tight : Theme.Spacing.small)
        // Keep the row and its virtual scroll extent in agreement (#3).
        .frame(height: rowHeight)
        .opacity(isPlayable && !needsNetwork ? 1 : 0.45)
    }

    var body: some View {
        trackRowSurface
        #if os(iOS)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                .fill(.primary.opacity(tapHighlightTrackID == track.id ? 0.08 : 0))
        )
        #endif
        .contentShape(Rectangle())
        .onReceive(TrackRowPlaybackState.shared.$snapshot) { updatePlaybackPresentation($0) }
        .onChange(of: playbackIDs) { _ in
            updatePlaybackPresentation(TrackRowPlaybackState.shared.snapshot)
        }
        .scrollAwareHover { hovering in
            // Scrolling moves many rows beneath the pointer. Avoid starting a
            // new implicit animation for every row crossed during a scroll.
            hoveredTrackID = hovering ? track.id : nil
        }
        #if os(macOS)
        .onTapGesture(count: 2) {
            playSelectedTrack()
        }
        #else
        .onTapGesture {
            appSongRowTap()
            flashTapHighlight()
            playSelectedTrack()
        }
        #endif
        #if os(iOS)
        .onReceive(modelAlignmentStatus.menuPublisher(MusicAlignmentTrackKey(track))) { next in
            if menuSnapshot != next { menuSnapshot = next }
        }
        .modifier(TrackContextPreview(useNativeLift: fullSongContextPreview || cloudManualLyricsAction != nil,
                                      previewHeight: rowHeight,
                                      preview: { keepsSongMenuPreview && !fullSongContextPreview && cloudManualLyricsAction == nil
                                          ? AnyView(trackRowSurface) : AnyView(songContextPreview) },
                                      keepsLiftBackdrop: keepsSongMenuPreview,
                                      songOwner: MusicAlignmentTrackKey(track), songMenuSession: songMenuSession) {
            contextMenuItems
        })
        // An iOS context interaction cannot be reused across provider/track
        // identities, even when the containing list rebinds a row instance.
        .id(MusicAlignmentTrackKey(track))
        .onReceive(NotificationCenter.default.publisher(for: .manualTrackArtworkChanged)) { _ in
            if cloudManualLyricsAction != nil { manualArtworkRevision &+= 1 }
        }
        .task(id: CloudSongArtworkIdentity(id: track.id, provider: track.provider, account: cloudCoverAccount, revision: manualArtworkRevision)) {
            manualArtwork = nil
            guard let account = cloudCoverAccount else { return }
            let cover = await ManualTrackArtwork.saved(for: track, cloudAccount: account)
            if !Task.isCancelled, cloudCoverAccount == account { manualArtwork = cover?.absoluteString }
        }
        #else
        .contextMenu { contextMenuItems }
        #endif
        #if os(iOS)
        .sheet(item: $addToPlaylistTrack) { selectedTrack in
            AddToPlaylistSheet(track: selectedTrack)
        }
        .alert("确认从歌单中删除？", isPresented: Binding(
            get: { pendingSongRemoval != nil },
            set: { if !$0 { pendingSongRemoval = nil } }
        ), presenting: pendingSongRemoval) { request in
            Button("从歌单中删除", role: .destructive) {
                guard request.owner == MusicAlignmentTrackKey(track) else { return }
                removeFromSongMenu(playlistID: request.playlistID, trackID: request.trackID)
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text("将「\(request.name)」从这个歌单移除。")
        }
        .confirmationDialog(isCorrectingModelLanguage ? "更正对齐语言" : "逐字对齐歌词与触感",
                            isPresented: $showModelLanguagePicker, titleVisibility: .visible) {
            if !isCorrectingModelLanguage {
                Button("自动识别语言") { commitSongMenuAlignment(language: nil) }
            }
            ForEach([MusicSOFALanguage.ja, .ko, .en, .zh]) { language in
                Button(language.label) { commitSongMenuAlignment(language: language) }
            }
            Button("取消", role: .cancel) {}
        }
        #endif
        .onChange(of: track.id) { _ in
            hoveredTrackID = nil
            #if os(iOS)
            addToPlaylistTrack = nil
            pendingSongRemoval = nil
            menuAlignmentTarget = nil
            showModelLanguagePicker = false
            tapHighlightTask?.cancel()
            tapHighlightTask = nil
            tapHighlightTrackID = nil
            #endif
        }
    }

    #if os(iOS)
    /// Table-cell style select-then-fade, since the row is a tap gesture and
    /// has no pressed state of its own.
    private func flashTapHighlight() {
        let id = track.id
        tapHighlightTask?.cancel()
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { tapHighlightTrackID = id }
        tapHighlightTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            withAnimation(.easeOut(duration: 0.4)) {
                if tapHighlightTrackID == id { tapHighlightTrackID = nil }
            }
        }
    }
    #endif

    private func playSelectedTrack() {
        if needsNetwork { ToastCenter.shared.show(HapticL10n.string( "此歌曲需要联网播放")) }
        else if isPlayable { onPlay() }
    }

    @ViewBuilder
    private var artwork: some View {
        #if os(iOS)
        Button {
            appSongRowTap()
            onPlay()
        } label: {
            artworkImage.appPageElementMotion(.rowArtwork)
        }
        .buttonStyle(PressableButtonStyle(pressScale: 0.92))
        .disabled(!isPlayable)
        .accessibilityLabel("播放：\(track.name)")
        #else
        if track.album.id != 0, !track.album.name.isEmpty {
            Button {
                openDestination(.album(track.album.id))
            } label: {
                artworkImage
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开专辑：\(track.album.name)")
        } else {
            artworkImage
        }
        #endif
    }

    #if os(iOS)
    private var songContextPreview: some View {
        HStack(spacing: Theme.Spacing.control) {
            if showsArtwork { artworkImage }
            VStack(alignment: .leading, spacing: 2) {
                songTitle.lineLimit(1)
                Text(track.artistNames).font(Theme.Typography.secondary).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isCurrent {
                Image(systemName: "waveform").foregroundStyle(Theme.accent).frame(width: 36)
            } else if showsDuration {
                Text(Formatters.duration(track.duration)).font(Theme.Typography.caption.monospacedDigit())
                    .foregroundStyle(.secondary).frame(width: 36)
            }
        }
        .padding(.horizontal, 8)
    }
    #endif

    #if !os(iOS)
    private var rowArtworkAddress: String? { track.album.picUrl }
    #endif

    @ViewBuilder
    private var artworkImage: some View {
        if isCompact {
            CachedAsyncImage(url: rowArtworkAddress?.resizedImageURL(160), animated: false)
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        } else {
            CachedAsyncImage(url: rowArtworkAddress?.resizedImageURL(96), animated: false)
                .frame(width: style == .likedMusic ? 48 : 42, height: style == .likedMusic ? 48 : 42)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        }
    }

    @ViewBuilder
    private var artistLinks: some View {
        #if os(iOS)
        Text(track.artistNames)
            .font(Theme.Typography.secondary)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        #else
        let artists = track.artists.filter { $0.id != 0 && !$0.name.isEmpty }
        if artists.isEmpty {
            Text(track.artistNames)
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                    if index > 0 {
                        Text(" / ")
                    }
                    Button {
                        openDestination(.artist(artist.id))
                    } label: {
                        Text(artist.name)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开歌手：\(artist.name)")
                }
            }
            .font(Theme.Typography.secondary)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        #endif
    }

    private var artworkSize: CGFloat { denseRows ? denseArtworkSize : compactArtworkSize }

    private var rowHeight: CGFloat {
        if denseRows { return denseRowHeight }
        if isCompact { return compactRowHeight }
        if style == .likedMusic { return 64 }
        if style == .albumTrack {
            return isCompact ? compactAlbumRowHeight : style.desktopRowHeight
        }
        return isCompact ? compactRowHeight : style.desktopRowHeight
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        ZStack {
            if isCurrent && !highlightsTopRanks {
                PlayingIndicator(animating: playbackPresentation.isPlaying && !playbackPresentation.showNowPlaying)
            } else if isHovering, isPlayable, !highlightsTopRanks {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.pressable)
            } else {
                Text(String(index))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(highlightsTopRanks && index <= 3 ? AnyShapeStyle(Color.red) : (style == .likedMusic ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary)))
            }
        }
        .frame(width: 28)
    }

    private var songTitle: Text {
        let title = Text(track.name)
            .font(Theme.Typography.trackTitle)
            .foregroundColor(isCurrent ? (!isCompact && style == .likedMusic ? Theme.LikedMusic.accent(colorScheme) : Theme.accent) : .primary)
        guard let subtitle = track.subtitle, !subtitle.isEmpty, !isCompact else { return title }
        // One text run truncates once, after giving the main title its full width.
        return title + Text("  (\(subtitle))")
            .font(.system(size: 12))
            .foregroundColor(Color.secondary.opacity(0.6))
    }

    @Environment(\.appPageNewControlMotionEnabled) private var newControlsEnabled
    private var likeAndDuration: some View {
        HStack(spacing: 8) {
            #if os(macOS)
            // A saved track already keeps the button visible through its own state.
            TrackDownloadButton(track: track, isVisible: isHovering)
                // Keep download confirmation and in-flight button state bound
                // to their original song without replacing the whole row.
                .id(track.id)
            #else
            ModelAlignmentRowBadge(track: track, fallback: .download)
                .appPageControlMotion(.rowText)
            #endif
            if showsLikeButton && account.provider(for: track).supportsFavoriteChanges {
                let liked = account.isLiked(track.id)
                PlayerHeartIcon(liked: liked, size: 18)
                    .frame(width: 24, height: 24)
                    .opacity(liked ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("已喜欢")
                    .accessibilityHidden(!liked)
                    .appPageNativeControlMotion("song-heart:\(liked)",kind:.rowText,allowed:liked)
            }

            if let chartRank {
                ZStack(alignment: .center) {
                    if isCurrent {
                        PlayingIndicator(animating: playbackPresentation.isPlaying && !playbackPresentation.showNowPlaying)
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel(playbackPresentation.isPlaying ? "正在播放" : "已暂停")
                    } else {
                        VStack(alignment: .center, spacing: 3) {
                            Text(String(chartRank))
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(chartRank <= 3 ? Color.red : Color.secondary)
                            chartMovement(rank: chartRank)
                        }
                    }
                }
                .frame(width: Self.chartRankColumnWidth, alignment: .center)
                .appPageNativeControlMotion("rank:\(chartRank):\(String(describing:chartGrowthRatio)):\(String(describing:previousChartRank))",kind:.rowText,allowed:!isCurrent)
                .appPageControlMotion(.rowText,allowed:isCurrent)
            } else if showsDuration {
                // Keep duration text and its playback replacement on the same centerline.
                ZStack(alignment: .center) {
                    Text(Formatters.duration(track.duration))
                        .font(Theme.Typography.caption.monospacedDigit())
                        .foregroundStyle(!isCompact && style == .likedMusic ? .secondary : .tertiary)
                        .opacity(isCompact && isCurrent ? 0 : 1)
                        .accessibilityHidden(isCompact && isCurrent)
                    if isCompact && isCurrent {
                        PlayingIndicator(animating: playbackPresentation.isPlaying && !playbackPresentation.showNowPlaying)
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel(playbackPresentation.isPlaying ? "正在播放" : "已暂停")
                    }
                }
                .frame(width: 36, alignment: .center)
                .appPageNativeControlMotion("duration:\(track.duration)",kind:.rowText,allowed:!isCurrent)
                .appPageControlMotion(.rowText,allowed:isCurrent)
            }
        }
    }

    @ViewBuilder
    private func chartMovement(rank: Int) -> some View {
        if let ratio = chartGrowthRatio, ratio.isFinite {
            HStack(spacing: 2) {
                if ratio != 0 {
                    Image(systemName: ratio > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                        .font(.system(size: 7))
                }
                Text("\(abs(ratio).formatted(.number.precision(.fractionLength(0...1))))%")
                    .font(.system(size: 10).monospacedDigit())
            }
            .foregroundStyle(ratio > 0 ? Color.red : ratio < 0 ? Color.green : Color.secondary)
            .accessibilityLabel("涨跌幅 \(ratio.formatted())%")
        } else if let previousChartRank {
            if previousChartRank <= 0 {
                Text("NEW")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("新上榜")
            } else {
                let change = previousChartRank - rank
                HStack(spacing: 2) {
                    if change != 0 {
                        Image(systemName: change > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                            .font(.system(size: 7))
                    }
                    Text(change == 0 ? "—" : String(abs(change)))
                        .font(.system(size: 10).monospacedDigit())
                }
                .foregroundStyle(change > 0 ? Color.red : change < 0 ? Color.green : Color.secondary)
                .accessibilityLabel(change == 0 ? "排名不变" : "\(change > 0 ? "上升" : "下降") \(abs(change)) 名")
            }
        } else {
            Text("—")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("暂无排名变化数据")
        }
    }

    #if os(iOS)
    private func canUseSongMenuAction() -> Bool {
        guard songMenuSession?.permits(MusicAlignmentTrackKey(track)) ?? true else {
            ToastCenter.shared.show("请重新长按要操作的歌曲")
            return false
        }
        return true
    }
    private func showSongMenuAlignment(correcting: Bool) {
        guard canUseSongMenuAction() else { return }
        menuAlignmentTarget = track
        isCorrectingModelLanguage = correcting
        showModelLanguagePicker = true
    }

    private func commitSongMenuAlignment(language: MusicSOFALanguage?) {
        guard let target = menuAlignmentTarget,
              MusicAlignmentTrackKey(target) == MusicAlignmentTrackKey(track) else { return }
        menuAlignmentTarget = nil
        player.alignLyricsAndHaptics(for: target, language: language, intent: .restart)
    }
    #endif

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("播放") {
            #if os(iOS)
            guard canUseSongMenuAction() else { return }
            #endif
            onPlay()
        }
        #if os(iOS)
        TrackDownloadActions(track: track, permitsAction: canUseSongMenuAction)
        if displayedMenuSnapshot.hasStem {
            MusicStemProgressMenuStatus(track: track)
            Button("暂停生成音轨") {
                if canUseSongMenuAction() { player.cancelKimSingingStems(for: track) }
            }
        } else if isCurrent && !player.singAvailable {
            Button("用 Kim 生成人声与伴奏", systemImage: "waveform") {
                if canUseSongMenuAction() { player.generateKimSingingStems(for: track) }
            }
        }
        if player.hasAlignmentJob(for: track) {
            if displayedMenuSnapshot.manuallyPaused {
                Button("继续对齐") {
                if canUseSongMenuAction() { player.resumeAlignment(for: track) }
            }
            } else {
                Button("暂停对齐") {
                if canUseSongMenuAction() { player.pauseAlignment(for: track) }
            }
            }
            Button("停止对齐", role: .destructive) {
                if canUseSongMenuAction() { player.stopAlignment(for: track) }
            }
        } else if isCurrent {
            // UIKit's native red menu treatment is used only for this launcher.
            // It opens a language choice and never deletes or clears anything.
            if displayedMenuSnapshot.continuation {
                Button("用当前模型补对齐", role: .destructive) {
                    if canUseSongMenuAction() { player.continueLyricsAndHaptics(for: track) }
                }
                Button("用当前模型重新对齐…") {
                    showSongMenuAlignment(correcting: false)
                }
                Button("更正对齐语言…") {
                    showSongMenuAlignment(correcting: true)
                }
            } else {
                Button("逐字对齐歌词与触感", role: .destructive) {
                    showSongMenuAlignment(correcting: false)
                }
            }
        }
        #else
        TrackDownloadActions(track: track)
        #endif
        Button("下一首播放") {
            #if os(iOS)
            guard canUseSongMenuAction() else { return }
            #endif
            player.addToPlayNext(track)
        }
        if versions.count > 1 {
            Menu("播放平台") {
                ForEach(versions, id: \.provider) { version in
                    Button(version.provider.name) { player.play(tracks: [version.item], source: .none) }
                }
            }
        }
        Divider()
        if account.provider(for: track) == .qq {
            Button("歌曲相关内容") { openDestination(.qqBrowse(.songRelated(track.id))) }
        }
        let liked = account.isLiked(track.id)
        if account.provider(for: track).supportsFavoriteChanges {
        Button(liked ? HapticL10n.string( "从「我喜欢」中移除") : HapticL10n.string( "添加到「我喜欢」")) {
            #if os(iOS)
            guard canUseSongMenuAction() else { return }
            #endif
            Task { await account.toggleLike(trackID: track.id) }
        }
        }
        if account.provider(for: track).supports(.playlistTrackAddition) {
        Button("收藏到歌单…") {
            #if os(macOS)
            AddToPlaylistPresenter.shared.track = track
            #else
            guard canUseSongMenuAction() else { return }
            addToPlaylistTrack = track
            #endif
        }
        }
        #if os(iOS)
        if let cloudManualLyricsAction {
            Button("匹配歌词", systemImage: "text.quote") { cloudManualLyricsAction(track) }
        } else if let onDeleteFromCloud {
            Button("从云盘中删除", role: .destructive) {
                guard canUseSongMenuAction() else { return }
                onDeleteFromCloud(track)
            }
        }
        #else
        if let onDeleteFromCloud {
            Button("从云盘中删除", role: .destructive) { onDeleteFromCloud(track) }
        }
        #endif
        if let pid = removableFromPlaylistID {
            Button("从歌单中删除", role: .destructive) {
                #if os(iOS)
                guard canUseSongMenuAction() else { return }
                if keepsSongMenuPreview && !fullSongContextPreview && cloudManualLyricsAction == nil {
                    pendingSongRemoval = SongRemoval(owner: MusicAlignmentTrackKey(track), name: track.name,
                                                      playlistID: pid, trackID: track.id)
                    return
                }
                #endif
                removeFromSongMenu(playlistID: pid, trackID: track.id)
            }
        }
        #if os(macOS)
        if !account.isLiked(track.id), let onRecommendationReduced {
            Button(HapticL10n.string( "减少推荐"), role: .destructive) {
                guard !isReducingRecommendation else { return }
                let trackID = track.id
                reducingRecommendationIDs.insert(trackID)
                Task {
                    defer { reducingRecommendationIDs.remove(trackID) }
                    do {
                        let replacement = try await NeteaseAPI.dislikeRecommendedSong(id: track.id)
                        onRecommendationReduced(replacement)
                        ToastCenter.shared.show(HapticL10n.string( "已减少推荐"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
            .disabled(isReducingRecommendation)
        }
        #endif
        Divider()
        if track.album.id != 0 {
            Button("查看专辑") {
                openDestination(.album(track.album.id))
            }
        }
        ForEach(track.artists.filter { $0.id != 0 && !$0.name.isEmpty }.prefix(3)) { artist in
            Button("查看歌手：\(artist.name)") {
                openDestination(.artist(artist.id))
            }
        }
        Divider()
        Button("复制链接") {
            Platform.copyToPasteboard(string: "https://music.163.com/#/song?id=\(track.id)")
            ToastCenter.shared.show(HapticL10n.string( "链接已复制"))
        }
        if let url = track.musicShareURL {
            ShareLink(item: url) {
                Text("分享")
            }
        }
    }
    private func removeFromSongMenu(playlistID: Int, trackID: Int) {
        Task {
            do {
                try await NeteaseAPI.playlistTracks(op: "del", playlistID: playlistID, trackIDs: [trackID])
                onRemoved?()
                ToastCenter.shared.show(HapticL10n.string( "已从歌单中删除"))
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

}

// MARK: - Playing indicator

/// The four bars beside the row that's playing.
///
/// Deliberately not a SwiftUI animation. Driving these from `TimelineView` —
/// as this did for a long time — makes SwiftUI re-evaluate and re-lay-out the
/// enclosing tree on every tick, and with the now-playing page presented as an
/// overlay that tree is the entire window. Profiling put the cost at roughly
/// 30% of a core, for four 14pt bars.
///
/// Scaling plain `CALayer`s instead is a compositing change: no `draw`, no
/// layout invalidation, nothing above it in the tree ever learns a frame
/// happened.
struct PlayingIndicator: View {
    var animating: Bool
    var color: Color = Theme.accent

    var body: some View {
        #if os(iOS)
        if #available(iOS 17,*) {
            VisiblePlayingIndicator(animating:animating,color:color)
        } else {
            SpectrumBars(animating:animating,color:color)
                .frame(width:SpectrumBarsView.width,height:SpectrumBarsView.maxHeight)
        }
        #else
        SpectrumBars(animating: animating, color: color)
            .frame(width: SpectrumBarsView.width, height: SpectrumBarsView.maxHeight)
        #endif
    }
}

#if os(iOS)
/// A retained or offscreen song row must not run its own display link merely
/// to discover on every frame that it is invisible. Only UI presentation is
/// gated; the original spectrum renderer, sample values and playback remain.
@available(iOS 17,*)
private struct VisiblePlayingIndicator:View {
    let animating:Bool
    let color:Color
    @State private var inLayout=true
    @State private var appeared=true

    var body:some View {
        let viewport=AppPageElementCue.captureViewport()
        SpectrumBars(animating:animating && inLayout && appeared,color:color)
            .frame(width:SpectrumBarsView.width,height:SpectrumBarsView.maxHeight)
            .onGeometryChange(for:Bool.self) { proxy in
                let frame=proxy.frame(in:.global)
                guard viewport.intersects(frame),!frame.isEmpty else{return false}
                let local=CGRect(origin:.zero,size:proxy.size)
                return proxy.bounds(of:.scrollView).map{local.intersects($0)} ?? true
            } action:{inLayout=$0}
            .onAppear{appeared=true}
            .onDisappear{appeared=false}
    }
}
#endif

#if os(macOS)
private struct SpectrumBars: NSViewRepresentable {
    var animating: Bool
    let color: Color
    func makeNSView(context: Context) -> SpectrumBarsView { SpectrumBarsView(color: color) }
    func updateNSView(_ view: SpectrumBarsView, context: Context) {
        view.animating = animating
    }
    static func dismantleNSView(_ view: SpectrumBarsView, coordinator: ()) {
        view.animating = false
    }
}
#else
private struct SpectrumBars: UIViewRepresentable {
    var animating: Bool
    let color: Color
    func makeUIView(context: Context) -> SpectrumBarsView { SpectrumBarsView(color: color) }
    func updateUIView(_ view: SpectrumBarsView, context: Context) {
        view.animating = animating
    }
    static func dismantleUIView(_ view: SpectrumBarsView, coordinator: ()) {
        view.animating = false
    }
}
#endif

final class SpectrumBarsView: PlatformView {
    static let minHeight: CGFloat = 3
    static let maxHeight: CGFloat = 14
    static let barWidth: CGFloat = 2.5
    static let spacing: CGFloat = 2
    static let width =
        CGFloat(AudioSpectrum.bandCount) * barWidth
        + CGFloat(AudioSpectrum.bandCount - 1) * spacing

    private var bars: [CALayer] = []
    #if os(iOS)
    @MainActor
    private final class FrameTarget: NSObject {
        weak var owner: SpectrumBarsView?
        init(_ owner: SpectrumBarsView) { self.owner = owner }
        @objc func step(_ link: CADisplayLink) { owner?.tick() }
    }
    private var displayLink: CADisplayLink?
    #else
    private var timer: Timer?
    #endif
    private var startedAt = CACurrentMediaTime()
    #if os(iOS)
    private let spectrumInterest = VisibleSpectrumInterest()
    private var inactiveAt: CFTimeInterval?
    private var resumeSeed: [CGFloat]?
    private var resumeRequestedAt: CFTimeInterval?
    private var blendStartedAt: CFTimeInterval?
    #endif

    var animating = false {
        didSet {
            guard animating != oldValue else { return }
            #if os(iOS)
            reconcileSampling()
            #else
            animating ? start() : stop()
            #endif
        }
    }

    init(color: Color = Theme.accent) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.maxHeight))
        #if os(macOS)
        wantsLayer = true
        #else
        NotificationCenter.default.addObserver(self, selector: #selector(pauseSampling),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reconcileSampling),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        #endif
        buildBars(color: color)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        #if os(iOS)
        displayLink?.invalidate()
        NotificationCenter.default.removeObserver(self)
        #else
        timer?.invalidate()
        #endif
    }

    /// `NSView.layer` is optional; `UIView.layer` is not.
    private var hostLayer: CALayer? { layer }

    private func buildBars(color: Color) {
        guard let host = hostLayer else { return }
        let color = PlatformColor(color).cgColor
        for _ in 0..<AudioSpectrum.bandCount {
            let bar = CALayer()
            bar.backgroundColor = color
            bar.cornerRadius = 1
            // Centered anchor so a scale grows the bar symmetrically.
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.maxHeight)
            host.addSublayer(bar)
            bars.append(bar)
        }
        apply(scaleForAll: Self.minHeight / Self.maxHeight)
    }

    #if os(macOS)
    override func layout() {
        super.layout()
        positionBars()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        positionBars()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reconcileSampling()
    }

    @objc private func reconcileSampling() {
        if !animating {
            spectrumInterest.setEnabled(false)
            stop()
        } else if UIApplication.shared.applicationState != .active {
            pauseSampling()
        } else if window != nil {
            start()
        } else {
            spectrumInterest.setEnabled(false)
            stop()
        }
    }

    @objc private func pauseSampling() {
        spectrumInterest.setEnabled(false)
        guard animating, inactiveAt == nil, displayLink != nil else { return }
        inactiveAt = CACurrentMediaTime()
        resumeSeed = bars.map { $0.transform.m22 }
        resumeRequestedAt = nil
        blendStartedAt = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    private var showsSpectrumOnScreen: Bool {
        guard let window, window.windowScene?.activationState == .foregroundActive,
              !bounds.isEmpty else { return false }
        let frame = convert(bounds, to: window)
        guard window.bounds.intersects(frame) else { return false }
        var ancestor: UIView? = self
        while let view = ancestor, view !== window {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if view.clipsToBounds, !view.convert(view.bounds, to: window).intersects(frame) { return false }
            ancestor = view.superview
        }
        return true
    }
    #endif

    private func positionBars() {
        for (i, bar) in bars.enumerated() {
            bar.position = CGPoint(
                x: CGFloat(i) * (Self.barWidth + Self.spacing) + Self.barWidth / 2,
                y: bounds.midY)
        }
    }

    private func start() {
        let now = CACurrentMediaTime()
        #if os(iOS)
        guard displayLink == nil else { return }
        if let inactiveAt {
            startedAt += max(0, now - inactiveAt)
            resumeRequestedAt = now
            self.inactiveAt = nil
        } else {
            startedAt = now
        }
        let link = CADisplayLink(target: FrameTarget(self), selector: #selector(FrameTarget.step(_:)))
        link.preferredFrameRateRange = AppDisplayMotion.range(maximumFPS: window?.windowScene?.screen.maximumFramesPerSecond)
        link.add(to: .main, forMode: .common)
        displayLink = link
        #else
        guard timer == nil else { return }
        startedAt = now
        // Common mode so the bars keep moving while a list is being scrolled.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        #endif
    }

    private func stop() {
        #if os(iOS)
        displayLink?.invalidate()
        displayLink = nil
        inactiveAt = nil
        resumeSeed = nil
        resumeRequestedAt = nil
        blendStartedAt = nil
        #else
        timer?.invalidate()
        timer = nil
        #endif
        apply(scaleForAll: Self.minHeight / Self.maxHeight)
    }

    @MainActor
    private func tick() {
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active else { pauseSampling(); return }
        let visible = showsSpectrumOnScreen
        spectrumInterest.setEnabled(visible)
        guard visible else { return }
        #endif
        let spectrum = AudioSpectrum.shared
        let live: Bool
        let hasMotion: Bool
        switch spectrum.tapState {
        case .tapped:
            // Samples may still be a few hundred milliseconds out while the
            // source buffers. Hold still through that rather than animating,
            // which reads as a glitch right as a song starts.
            live = spectrum.isLive
            hasMotion = live
        case .untappable:
            live = false
            hasMotion = true
        case .idle, .preparing:
            // Not yet known whether this source can be tapped.
            live = false
            hasMotion = false
        }

        let now = CACurrentMediaTime()
        let elapsed = now - startedAt
        #if os(iOS)
        let seed = resumeSeed
        var blendWeight: CGFloat = 1
        if seed != nil {
            // A returning tap may need a moment to deliver its first band values.
            if !hasMotion, blendStartedAt == nil,
               let resumed = resumeRequestedAt, now - resumed < 0.25 { return }
            if blendStartedAt == nil { blendStartedAt = now }
            blendWeight = CGFloat(MusicRowResumeBlend.weight(elapsed: now - (blendStartedAt ?? now)))
            if blendWeight == 1 {
                resumeSeed = nil
                blendStartedAt = nil
                resumeRequestedAt = nil
            }
        }
        #endif
        let span = Self.maxHeight - Self.minHeight

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            // Real band levels when the tap is feeding us; otherwise the old
            // decorative sine, so untappable sources still look alive.
            let level = live
                ? CGFloat(spectrum.level(at: i))
                : (hasMotion ? CGFloat(abs(sin(elapsed * 2.4 + Double(i) * 0.9))) : 0)
            let height = Self.minHeight + span * level
            let target = height / Self.maxHeight
            #if os(iOS)
            let scale = seed.map { $0[i] + (target - $0[i]) * blendWeight } ?? target
            #else
            let scale = target
            #endif
            if bar.transform.m22 != scale { bar.transform = CATransform3DMakeScale(1, scale, 1) }
        }
        CATransaction.commit()
    }

    private func apply(scaleForAll scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars {
            if bar.transform.m22 != scale { bar.transform = CATransform3DMakeScale(1, scale, 1) }
        }
        CATransaction.commit()
    }
}

// MARK: - Track list

struct TrackListView: View {
    @Environment(\.appSongRowTap) private var appSongRowTap
    struct HorizontalLayout {
        let rows: Int
        let columnWidth: CGFloat
        let rowHeight: CGFloat
    }

    enum Layout {
        case stack
        #if os(macOS)
        /// One reusable native table cell, retaining the complete playback queue.
        case singleRow(Int)
        #endif
    }

    private let rowSpacing: CGFloat = 1

    let tracks: [Track]
    var displayLimit: Int?
    /// History can contain the same song more than once; retain each record's identity.
    var rowIDs: [String]? = nil
    var style: TrackRowStyle = .full
    var showsLikeButton = true
    var showsAlbumSubtitle = false
    var columns = 1
    /// Defaults to the shared iPad library style, including horizontal song shelves.
    var showsRowSeparators: Bool? = nil
    var source: PlaySource = .none
    /// The place this list belongs to, for the Dock menu's recents.
    var context: PlayContext?
    /// Queue started by tapping a row; defaults to the displayed tracks, so a
    /// filtered list can still play its whole collection.
    var playbackQueue: [Track]?
    var removableFromPlaylistID: Int?
    var onRemoved: ((Track) -> Void)?
    var onDeleteFromCloud: ((Track) -> Void)?
    var recommendationContext: RecommendationContext?
    var onRecommendationReduced: ((Track, Track) -> Void)?
    var trailingText: ((Track) -> String?)?
    var onLastTrackAppear: (() -> Void)?
    var selection: Binding<Set<Int>>?
    var layout: Layout = .stack
    var horizontalLayout: HorizontalLayout?

    // Playback state belongs to TrackRow; the list only starts playback.
    private let player = PlayerService.shared
    var libraryLayout = MusicLibraryTrackLayout()
    #if os(iOS)
    @State private var songMenuSession = TrackSongMenuSession()
    #endif

    private var showsColumnSeparator: Bool {
        libraryLayout.usesPanel && style == .likedMusic && columns == 2 && tracks.count > 1
    }

    @ViewBuilder
    var body: some View {
        if let horizontalLayout {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(horizontalLayout.rowHeight), spacing: rowSpacing),
                                 count: max(1, horizontalLayout.rows)), alignment: .top, spacing: Theme.Spacing.group) {
                ForEach(tracks.indices.prefix(displayLimit ?? tracks.count), id: \.self) { index in
                    row(at: index)
                        .frame(width: horizontalLayout.columnWidth)
                }
            }
        } else {
            switch layout {
            case .stack:
                if columns > 1 {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: showsColumnSeparator ? MusicLibraryTrackLayout.dividedColumnSpacing : Theme.Spacing.component), count: columns),
                              alignment: .leading, spacing: rowSpacing) {
                        rows(in: tracks.indices)
                    }
                    .overlay {
                        if showsColumnSeparator {
                            // Keep the divider inside the scrolling song grid, away from the header.
                            Rectangle()
                                .fill(Color.primary.opacity(0.05))
                                .frame(width: 0.5)
                                .offset(x: MusicLibraryTrackLayout.columnSeparatorOpticalOffset)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                } else {
                    LazyVStack(spacing: rowSpacing) { rows(in: tracks.indices) }
                }
            #if os(macOS)
            case .singleRow(let index):
                // The native table already provides one reusable cell. A keyed
                // ForEach here would discard the entire row graph on every reuse.
                row(at: index)
            #endif
            }
        }
    }

    private func rows(in range: Range<Int>) -> some View {
        ForEach(range.lazy.map { (index: $0, id: rowIDs?[$0] ?? String(tracks[$0].id)) }, id: \.id) { index, _ in
            row(at: index)
        }
    }

    private func row(at index: Int) -> some View {
        let track = tracks[index]
        let recommendationHandler = onRecommendationReduced
        let row = TrackRow(
            track: track,
            index: style == .albumTrack ? (track.trackNo > 0 ? track.trackNo : index + 1) : index + 1,
            style: style,
            showsLikeButton: showsLikeButton,
            showsAlbumSubtitle: showsAlbumSubtitle,
            trailingText: trailingText?(track),
            removableFromPlaylistID: removableFromPlaylistID,
            onRemoved: { onRemoved?(track) },
            onRecommendationReduced: recommendationContext == nil || recommendationHandler == nil
                ? nil
                : { replacement in recommendationHandler?(track, replacement) },
            onDeleteFromCloud: onDeleteFromCloud
        ) {
            player.play(tracks: playbackQueue ?? tracks, source: source, startAt: track,
                        context: context)
        }
        return VStack(spacing: 0) {
            if let selection {
                let selected = selection.wrappedValue.contains(track.id)
                Button {
                    appSongRowTap()
                    if selected { selection.wrappedValue.remove(track.id) }
                    else { selection.wrappedValue.insert(track.id) }
                } label: {
                    HStack(spacing: 0) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(selected ? Theme.accent : Color.secondary)
                            .frame(width: 32)
                            .appPageControlMotion()
                        row.disabled(true).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(track.name), \(track.artistNames)"))
                .accessibilityValue(selected ? Text("已选择") : Text("未选择"))
                .accessibilityIdentifier("select-download-\(track.id)")
            } else {
                #if os(iOS)
                row.environment(\.songMenuSession, songMenuSession)
                #else
                row
                #endif
            }
        }
        .onAppear {
            if index == tracks.count - 1 { onLastTrackAppear?() }
        }
        .overlay(alignment: .bottom) {
            if (showsRowSeparators ?? (libraryLayout.usesPanel && style == .likedMusic)),
               hasFollowingRow(at: index) {
                MusicLibrarySeparator(
                    leadingInset: separatorLeadingInset + (selection == nil ? 0 : 32),
                    trailingInset: Theme.Layout.trackRowHorizontalInset)
            }
        }
    }

    private var separatorLeadingInset: CGFloat {
        #if os(iOS)
        return Theme.Layout.trackRowHorizontalInset + Theme.Layout.trackArtworkSize * UIFontMetrics(forTextStyle: .body).scaledValue(for: 1) + Theme.Spacing.control
        #else
        return 10 + 48 + 12
        #endif
    }

    private func hasFollowingRow(at index: Int) -> Bool {
        if let horizontalLayout {
            // A horizontal grid fills each column from top to bottom.
            let rows = max(1, horizontalLayout.rows)
            return index % rows < rows - 1 && index + 1 < tracks.count
        }
        return index + max(1, columns) < tracks.count
    }

}

// MARK: - Add to playlist

#if os(macOS)
/// One window-level sheet for every song row. A `.sheet` on each row gives
/// dozens of on-screen rows their own presentation host.
@MainActor
final class AddToPlaylistPresenter: ObservableObject {
    static let shared = AddToPlaylistPresenter()
    @Published var track: Track?
}

struct AddToPlaylistPresentation: ViewModifier {
    @ObservedObject private var presenter = AddToPlaylistPresenter.shared

    func body(content: Content) -> some View {
        content.sheet(item: $presenter.track) { track in
            AddToPlaylistSheet(track: track)
        }
    }
}
#endif

struct AddToPlaylistSheet: View {
    let track: Track
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        sheetContent
            #if os(iOS)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #endif
    }

    @ViewBuilder
    private var sheetContent: some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            content.presentationBackground(Theme.barMaterial)
        } else {
            content.background(Theme.barMaterial)
        }
        #else
        content.background(Theme.barMaterial)
        #endif
    }

    private var content: some View {
        AddToPlaylistContent(track: track) { dismiss() }
            #if os(iOS)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            #else
            .frame(width: 440, height: 540)
            #endif
    }
}

#if os(iOS)
private struct CloudManualLyricsKey: EnvironmentKey {
    static let defaultValue: ((Track) -> Void)? = nil
}

extension EnvironmentValues {
    var cloudManualLyricsAction: ((Track) -> Void)? {
        get { self[CloudManualLyricsKey.self] }
        set { self[CloudManualLyricsKey.self] = newValue }
    }
}

private struct FullSongContextPreviewKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var fullSongContextPreview: Bool {
        get { self[FullSongContextPreviewKey.self] }
        set { self[FullSongContextPreviewKey.self] = newValue }
    }
}

private struct KeepsSongMenuPreviewKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var keepsSongMenuPreview: Bool {
        get { self[KeepsSongMenuPreviewKey.self] }
        set { self[KeepsSongMenuPreviewKey.self] = newValue }
    }
}

/// A native preview may remain visible while SwiftUI asks a different
/// live row in the same panel for a menu. Keep that menu's actions attached
/// to the row whose preview mounted, not to the latest live row.
@MainActor
final class TrackSongMenuSession {
    private struct Pin {
        var tokens: Set<UUID>
        let owner: MusicAlignmentTrackKey
        let items: AnyView
    }

    private var pin: Pin?
    private var ending: (owner: MusicAlignmentTrackKey, before: TimeInterval)?

    var pinnedItems: AnyView? { pin?.items }

    func open(_ token: UUID, owner: MusicAlignmentTrackKey, items: AnyView) {
        if let existing = pin {
            // No later preview can replace the first visible owner's menu.
            if existing.owner == owner { pin?.tokens.insert(token) }
            return
        }
        ending = nil
        pin = Pin(tokens: [token], owner: owner, items: items)
    }

    func close(_ token: UUID) {
        guard var current = pin, current.tokens.remove(token) != nil else { return }
        if !current.tokens.isEmpty { pin = current; return }
        // UIKit may dismiss the preview immediately before invoking a selected action.
        ending = (current.owner, ProcessInfo.processInfo.systemUptime + 0.75)
        pin = nil
    }

    func permits(_ owner: MusicAlignmentTrackKey) -> Bool {
        if let pin { return pin.owner == owner }
        if let ending, ProcessInfo.processInfo.systemUptime < ending.before { return ending.owner == owner }
        return true
    }
}

private struct TrackSongMenuSessionKey: EnvironmentKey {
    static let defaultValue: TrackSongMenuSession? = nil
}

private extension EnvironmentValues {
    var songMenuSession: TrackSongMenuSession? {
        get { self[TrackSongMenuSessionKey.self] }
        set { self[TrackSongMenuSessionKey.self] = newValue }
    }
}

private struct TrackSongMenuPreviewLease: ViewModifier {
    let owner: MusicAlignmentTrackKey?
    let session: TrackSongMenuSession?
    let items: () -> AnyView
    @State private var token: UUID?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard token == nil, let owner, let session else { return }
                let id = UUID()
                token = id
                session.open(id, owner: owner, items: items())
            }
            .onDisappear {
                if let token { session?.close(token) }
                token = nil
            }
    }
}

struct TrackContextPreview<Items: View>: ViewModifier {
    @State private var previewWidth: CGFloat = 0
    let useNativeLift: Bool
    var previewHeight: CGFloat = 50
    var preview: () -> AnyView = { AnyView(EmptyView()) }
    var keepsLiftBackdrop = false
    var songOwner: MusicAlignmentTrackKey? = nil
    var songMenuSession: TrackSongMenuSession? = nil
    @ViewBuilder var items: () -> Items

    @ViewBuilder private func visibleItems() -> some View {
        if let pinned = songMenuSession?.pinnedItems { pinned }
        else { items() }
    }

    private func previewWithIdentity() -> some View {
        preview().modifier(TrackSongMenuPreviewLease(owner: songOwner, session: songMenuSession,
                                                     items: { AnyView(items()) }))
    }

    @ViewBuilder func body(content: Content) -> some View {
        if keepsLiftBackdrop && !useNativeLift {
            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { previewWidth = $0 }
                .contentShape(.contextMenuPreview, shape)
                .contextMenu(menuItems: visibleItems) {
                    // Preview only. Leave the source view, native lift/tap,
                    // haptics and the original items/gesture wiring alone.
                    if previewWidth > 0 {
                        previewWithIdentity()
                            .frame(width: previewWidth, height: previewHeight)
                            .fixedSize()
                            .background(Color(uiColor: .secondarySystemBackground), in: shape)
                            .clipShape(shape)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else if useNativeLift {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { previewWidth = $0 }
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 15, style: .continuous))
                .contextMenu(menuItems: visibleItems) {
                    if previewWidth > 0 {
                        previewWithIdentity()
                            .frame(width: previewWidth, height: min(92, max(44, previewHeight)))
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            // A transparent miniature preview still becomes a glass snapshot
            // on iOS. Let the system lift the real row instead.
            content
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 15, style: .continuous))
                .contextMenu { visibleItems() }
        }
    }
}
#endif

#if os(iOS)
private struct CloudSongArtworkIdentity: Hashable {
    let id: Int
    let provider: MusicProvider
    let account: String?
    let revision: Int
}
#endif


#if os(iOS)
/// A render-only projection of the shared model display. Alignment workers
/// still publish their original truth; unrelated rows no longer rebuild.
private struct AlignmentBadgeSnapshot: Equatable {
    let key:MusicAlignmentTrackKey
    let state: MusicModelAlignmentDisplay.State
    let stem: MusicStemDisplayProgress?
    let cacheRevision: UInt
}

private struct AlignmentMenuSnapshot: Equatable {
    let state: MusicModelAlignmentDisplay.State
    let hasStem: Bool
    let manuallyPaused: Bool
    let continuation: Bool
}

@MainActor
private extension MusicModelAlignmentDisplay {
    func badgeSnapshot(_ key: MusicAlignmentTrackKey) -> AlignmentBadgeSnapshot {
        .init(key:key,state: state(for: key), stem: stemStages[key], cacheRevision: singingCacheRevision)
    }
    func badgePublisher(_ key: MusicAlignmentTrackKey) -> AnyPublisher<AlignmentBadgeSnapshot, Never> {
        Publishers.CombineLatest3($states, $stemStages, $singingCacheRevision)
            .map { .init(key:key,state: $0.0[key] ?? .hidden, stem: $0.1[key], cacheRevision: $0.2) }
            .removeDuplicates().eraseToAnyPublisher()
    }
    func menuSnapshot(_ key: MusicAlignmentTrackKey) -> AlignmentMenuSnapshot {
        .init(state: state(for: key), hasStem: stemStages[key] != nil,
              manuallyPaused: manuallyPausedKeys.contains(key), continuation: hasContinuation(for: key))
    }
    func menuPublisher(_ key: MusicAlignmentTrackKey) -> AnyPublisher<AlignmentMenuSnapshot, Never> {
        Publishers.CombineLatest4($states, $stemStages, $manuallyPausedKeys, $continuationKeys)
            .map { states, stems, paused, continued in
                let state = states[key] ?? .hidden
                return .init(state: state, hasStem: stems[key] != nil,
                             manuallyPaused: paused.contains(key),
                             continuation: continued.contains(key) || state.hasVerifiedResult || state == .interrupted)
            }
            .removeDuplicates().eraseToAnyPublisher()
    }
}

struct MusicStemProgressMenuStatus: View {
    let track: Track
    @ObservedObject private var display = MusicAlignmentJobs.shared.display

    var body: some View {
        let key = MusicAlignmentTrackKey(track)
        if let phase = display.stemStages[key] {
            let paused: Bool = { if case .paused = display.state(for: key) { return true }; return false }()
            let title = [paused ? "双轨生成已暂停" : phase.title, phase.countText].compactMap { $0 }.joined(separator: " · ")
            Button(title, systemImage: paused ? "pause.circle" : "waveform") {}
                .disabled(true)
        }
    }
}

/// Only actual animated badge leaves install a visibility probe. The job,
/// its displayed status and the elapsed-phase clock are intentionally
/// independent of scrolling. Retained offscreen rows stop drawing loops.
private struct VisibleAlignmentBadge<Content:View>:View {
    let active:Bool
    let content:(Bool)->Content
    @State private var inLayout=true
    @State private var appeared=true

    @ViewBuilder var body:some View {
        if #available(iOS 17,*) {
            let viewport=AppPageElementCue.captureViewport()
            content(active && inLayout && appeared)
                .onGeometryChange(for:Bool.self) { proxy in
                    let frame=proxy.frame(in:.global)
                    guard !frame.isEmpty,viewport.intersects(frame) else{return false}
                    let local=CGRect(origin:.zero,size:proxy.size)
                    return proxy.bounds(of:.scrollView).map{local.intersects($0)} ?? true
                } action:{inLayout=$0}
                .onAppear{appeared=true}
                .onDisappear{appeared=false}
        } else {
            content(active)
        }
    }
}

/// Homepage only: display the two existing job states side-by-side.
/// The first region never consumes the lyric region; neither mutates a job.
struct IndependentAlignmentProgressSlots: Equatable {
    enum Stem: Equatable { case hidden, generating(MusicStemDisplayProgress), saved }
    let stem: Stem
    let lyrics: MusicModelAlignmentDisplay.State
    init(stemStage:MusicStemDisplayProgress?,singing:Bool,lyrics:MusicModelAlignmentDisplay.State) {
        stem = stemStage.map(Stem.generating) ?? (singing ? .saved:.hidden)
        self.lyrics=lyrics
    }
}

struct ModelAlignmentRowBadge: View {
    enum Fallback { case none, download, verified }
    let track: Track
    var explicitCache: ManualLocalCacheRow? = nil
    var fallback: Fallback = .none
    var fixedLocalColumns = false
    var independentProgressColumns = false
    private let status = MusicAlignmentJobs.shared.display
    @State private var badgeSnapshot: AlignmentBadgeSnapshot?
    private var displayedBadgeSnapshot: AlignmentBadgeSnapshot {
        let key=MusicAlignmentTrackKey(track)
        return badgeSnapshot.flatMap{$0.key==key ? $0:nil} ?? status.badgeSnapshot(key)
    }
    init(track: Track, explicitCache: ManualLocalCacheRow? = nil, fallback: Fallback = .none,
         fixedLocalColumns: Bool = false, independentProgressColumns: Bool = false) {
        self.track = track
        self.explicitCache = explicitCache
        self.fallback = fallback
        self.fixedLocalColumns = fixedLocalColumns
        self.independentProgressColumns = independentProgressColumns
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var presentation: MusicModelAlignmentDisplay.State?
    @State private var presentationKey:MusicAlignmentTrackKey?
    @State private var motion = MusicAlignmentProgressMotion()
    @State private var stemProgress = MusicStemRowProgress()
    @State private var pulseClock = MusicRowPulseClock()
    @State private var settle: Task<Void, Never>?
    @State private var singingReadyFor: SingingCheck?

    private struct SingingCheck: Equatable {
        let track: MusicAlignmentTrackKey
        let cacheRevision: UInt
    }

    private struct SingingRefresh: Equatable {
        let check: SingingCheck
        let active: Bool
    }

    private var truth: MusicModelAlignmentDisplay.State {
        displayedBadgeSnapshot.state
    }

    private var stemStage: MusicStemDisplayProgress? {
        displayedBadgeSnapshot.stem
    }

    var body: some View {
        let check = SingingCheck(track: MusicAlignmentTrackKey(track),
                                 cacheRevision: displayedBadgeSnapshot.cacheRevision)
        // Inactivity pauses the timeline and refresh, not the visual badge
        // for a still-valid track and cache revision.
        let refresh = SingingRefresh(check: check, active: scenePhase == .active)
        // Completed truth is authoritative. Only a currently scheduled
        // progress-to-completion animation may temporarily render progress.
        let playingCompletion:Bool = {
            guard presentationKey==check.track,settle != nil,scenePhase == .active,
                  let presentation,case .running = presentation else{return false}
            return truth == .aligned || truth == .fullyAligned
        }()
        let visible=playingCompletion ? (presentation ?? truth):truth
        // A verified Kim pair is a separate capability, even without any
        // lyric alignment. Do not reload it on lyric progress changes.
        let singing = singingReadyFor == check
        Group {
            if independentProgressColumns {
                let slots=IndependentAlignmentProgressSlots(stemStage:stemStage,singing:singing,lyrics:visible)
                HStack(spacing:7) {
                    ZStack {
                        Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                        switch slots.stem {
                        case .hidden: EmptyView()
                        case .generating(let stage):
                            stemBadge(stage).appPageElementMotion(.button,phaseOffset:0.18)
                        case .saved:
                            singingMark.appPageElementMotion(.button,phaseOffset:0.18)
                        }
                    }
                    .frame(width:20,height:20)
                    .allowsHitTesting(false)
                    ZStack {
                        Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                        alignmentBadge(slots.lyrics)
                            .appPageElementMotion(.button,phaseOffset:0.34)
                    }
                    .frame(width:20,height:20)
                    .allowsHitTesting(false)
                }
                .fixedSize(horizontal:true,vertical:false)
            } else if fixedLocalColumns {
                HStack(spacing: 9) {
                    ZStack {
                        Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                        if singing { singingMark }
                    }
                    .frame(width: 20, height: 20)
                    .allowsHitTesting(false)
                    ZStack {
                        Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                        badge(visible)
                    }
                    .frame(width: 20, height: 20)
                }
            } else {
                HStack(spacing: 11) {
                    if singing { singingMark }
                    badge(visible)
                }
            }
        }
            .onReceive(status.badgePublisher(MusicAlignmentTrackKey(track))) { next in
                guard next.key==MusicAlignmentTrackKey(track) else{return}
                let old=displayedBadgeSnapshot
                if badgeSnapshot != next {badgeSnapshot=next}
                if scenePhase == .active {
                    if old.state != next.state { sync(next.state, animated: true) }
                    if old.stem != next.stem { syncStem(next.stem, animated: true) }
                }
            }
            .task(id: refresh, priority: .utility) {
                guard refresh.active else { return }
                let ready = await MusicAlignmentBadgeHistory.shared.hasSingingPair(check.track.historyID)
                guard !Task.isCancelled else { return }
                singingReadyFor = ready ? check : nil
            }
            .task(id: refresh) {
                guard refresh.active else{return}
                await MusicAlignmentJobs.shared.recoverBadge(for: track, explicit: explicitCache)
            }
            .onAppear {
                let snapshot=status.badgeSnapshot(MusicAlignmentTrackKey(track))
                badgeSnapshot=snapshot
                pulseClock.setActive(scenePhase == .active, at: Date().timeIntervalSinceReferenceDate)
                sync(snapshot.state, animated:false)
                syncStem(snapshot.stem, animated: false)
            }
            .onChange(of: MusicAlignmentTrackKey(track)) { key in
                let snapshot=status.badgeSnapshot(key)
                badgeSnapshot=snapshot
                sync(snapshot.state,animated:false)
                stemProgress = MusicStemRowProgress()
                syncStem(snapshot.stem, animated: false)
            }
            .onChange(of: scenePhase) { phase in
                pulseClock.setActive(phase == .active, at: Date().timeIntervalSinceReferenceDate)
                if phase == .active {
                    sync(truth, animated: true, returning: true)
                    syncStem(stemStage, animated: true, returning: true)
                } else {
                    settle?.cancel()
                    settle = nil
                    let now = Date().timeIntervalSinceReferenceDate
                    motion.freeze(at: now)
                    stemProgress.freeze(at: now)
                }
            }
            .onDisappear {
                pulseClock.setActive(false, at: Date().timeIntervalSinceReferenceDate)
                settle?.cancel()
                settle = nil
            }
    }

    private func syncStem(_ stage: MusicStemDisplayProgress?, animated: Bool, returning: Bool = false) {
        stemProgress.update(stage, at: Date().timeIntervalSinceReferenceDate,
                            animated: animated && !reduceMotion, returning: returning)
    }

    private func sync(_ value: MusicModelAlignmentDisplay.State, animated: Bool, returning: Bool = false) {
        settle?.cancel()
        settle = nil
        let key=MusicAlignmentTrackKey(track)
        if presentationKey != key {presentation=nil;presentationKey=key}
        let now = Date().timeIntervalSinceReferenceDate
        let shouldAnimate = animated && !reduceMotion
        switch value {
        case .running(let done, let total):
            let progress = min(0.975, max(0, Double(done) / Double(max(total, 1))))
            presentation = value
            motion.move(to: progress, at: now, duration: shouldAnimate ? (returning ? 0.48 : 0.23) : 0)
        case .paused(let done, let total):
            let fraction = (presentation == nil
                ? min(0.975, max(0, Double(done) / Double(max(1, total))))
                : motion.value(at: now))
            presentation = .paused(done, total)
            motion.move(to: fraction, at: now, duration: 0)
        case .aligned, .fullyAligned:
            if let previous = presentation, case let .running(_, total) = previous, shouldAnimate {
                let seconds: TimeInterval = returning ? 0.50 : 0.25
                presentation = .running(total, total)
                motion.move(to: 1, at: now, duration: seconds)
                settle = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(seconds + 0.025)) } catch { return }
                    guard !Task.isCancelled,presentationKey==key else{return}
                    settle=nil
                    guard scenePhase == .active,status.state(for:key)==value else{return}
                    withAnimation(.easeOut(duration: 0.19)) { presentation = value }
                }
            } else {
                motion.move(to: 1, at: now, duration: 0)
                presentation = value
            }
        default:
            presentation = value
            motion.move(to: 0, at: now, duration: 0)
        }
    }

    @ViewBuilder
    private func badge(_ value: MusicModelAlignmentDisplay.State) -> some View {
        if let stage = stemStage {
            // A standalone stem job has its own published milestones even if
            // lyric status is hidden, partial, failed or fully aligned.
            stemBadge(stage)
        } else {
            alignmentBadge(value)
        }
    }

    private func stemBadge(_ stage:MusicStemDisplayProgress)->some View {
        VisibleAlignmentBadge(active: !reduceMotion && scenePhase == .active) { active in
            NativeAlignmentProgressRing(color:UIColor(Theme.accent),motion:stemProgress.motion,active:active)
                .frame(width:20,height:20)
        }
        .allowsHitTesting(false)
        .accessibilityLabel(stage.title)
        .accessibilityValue(stage.countText ?? "")
        .transition(.opacity)
    }

    @ViewBuilder
    private func alignmentBadge(_ value: MusicModelAlignmentDisplay.State) -> some View {
        switch value {
        case .hidden:
            fallbackBadge
        case .queued:
            Circle().strokeBorder(Theme.accent.opacity(0.42), style: StrokeStyle(lineWidth: 2, dash: [2, 3]))
                .frame(width: 20, height: 20).accessibilityLabel("等待对齐")
        case .interrupted:
            fallbackBadge.accessibilityHint("上次歌词对齐中断")
        case let .running(done, total), let .paused(done, total):
            let paused: Bool = { if case .paused = value { return true }; return false }()
            VisibleAlignmentBadge(active: !paused && !reduceMotion && scenePhase == .active) { active in
                NativeAlignmentProgressRing(color: UIColor(Theme.accent), motion: motion, active:active)
                    .frame(width: 20, height: 20)
            }
                .allowsHitTesting(false)
            .accessibilityLabel(paused ? "歌词对齐暂停，回到前台自动继续"
                                         : MusicAlignmentRingProgress.accessibilityStage(for: done, total: total))
            .accessibilityValue("\(done) / \(total)")
            .transition(.opacity)
        case let .partial(done, total):
            breathingBadge(color: Theme.accent)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("歌词部分对齐")
                .accessibilityValue("已对齐 \(done)/\(total) 句，\(total - done) 句使用原时间")
        case .failed:
            fallbackBadge.accessibilityHint("歌词对齐未通过，使用原时间")
        case .aligned:
            breathingBadge(color: Theme.accent)
        case .fullyAligned:
            breathingBadge(color: Color.green)
                .accessibilityLabel("歌词全部对齐")
        }
    }

    private var singingMark: some View {
        VisibleAlignmentBadge(active: !reduceMotion && scenePhase == .active) { active in
            NativeAlignmentSingingGlyph(color: UIColor(Theme.accent), active:active,
                                        phase: reduceMotion ? 0 : pulseClock.phase(at:Date().timeIntervalSinceReferenceDate))
                .frame(width: 17, height: 20)
        }
            .accessibilityLabel("支持演唱")
            .allowsHitTesting(false)
    }

    private func breathingBadge(color: Color) -> some View {
        VisibleAlignmentBadge(active: !reduceMotion && scenePhase == .active) { active in
            NativeAlignmentBreathingRings(color: UIColor(color), active:active,
                                         phase: reduceMotion ? 0 : pulseClock.phase(at:Date().timeIntervalSinceReferenceDate))
                .frame(width: 20, height: 20)
        }
            .accessibilityLabel("歌词与触感已对齐")
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    @ViewBuilder
    private var fallbackBadge: some View {
        switch fallback {
        case .none: EmptyView()
        case .download: TrackDownloadButton(track: track, isVisible: false)
        case .verified: VerifiedDownloadBadge()
        }
    }


}
#endif
