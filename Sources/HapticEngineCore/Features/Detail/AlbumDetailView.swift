import SwiftUI
import Combine

struct AlbumDetailView: View {
    let albumID: Int

    @State private var album: AlbumDetail?
    @State private var tracks: [Track] = []
    @State private var trackDurationText = Formatters.longDuration(0)
    @State private var albumPublishedDateText = ""
    @StateObject private var relatedShelfOwner = AlbumRelatedShelfOwner()
    private var otherAlbumPages:HorizontalPageSource<AlbumSummary> { relatedShelfOwner.pages }
    @State private var otherAlbumArtistID: Int?
    @State private var isSubscribed = false
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showFullDescription = false
    @State private var refreshGate = PanelRefreshGate()
    @State private var authentication: String?
    @State private var filter = ""
    @State private var searchFocused = false
    @State private var isSubscribing = false
    private let downloads = DownloadManager.shared
    @ObservedObject private var network = DownloadNetworkDisplay.shared
    @State private var savedCollectionAvailable: Bool?

    static func hasSavedSongs(collectionID: String, collections: [DownloadCollection],
                              offlineTracks: [OfflineLibraryTrack]) -> Bool {
        guard let collection = collections.first(where: { $0.id == collectionID }) else { return false }
        // Exactly downloadedSongs' eligibility, not the broader pending-job index.
        // Only this album's identifiers matter. Avoid allocating the set
        // of every downloaded track when an unrelated download publishes.
        let albumIDs=Set(collection.tracks.map(\.id))
        return offlineTracks.contains { albumIDs.contains($0.id) && $0.isDownloaded }
    }

    private let player = PlayerService.shared
    @EnvironmentObject private var account: AccountStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.replaceDestination) private var replaceDestination

    private var isCompact: Bool { phoneLayout.isEnabled }

    var phoneLayout = PhonePageLayout()
    private var usesPlaylistStyle: Bool { phoneLayout.isEnabled }

    private var displayedTracks: [Track] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tracks }
        return tracks.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.artistNames.localizedCaseInsensitiveContains(query)
                || $0.album.name.localizedCaseInsensitiveContains(query)
        }
    }

    /// Only a collection with songs to show may replace the online page,
    /// otherwise an empty list would hide the error and its retry button.
    private var savedCollectionID: String? {
        let id = "album:\(albumID)"
        return (savedCollectionAvailable ?? Self.hasSavedSongs(collectionID: id, collections: downloads.collections, offlineTracks: downloads.offlineTracks)) ? id : nil
    }

    var body: some View {
        let availableCollection = savedCollectionID
        let visibleTracks = displayedTracks
        Group {
            if let savedCollectionID = availableCollection, !network.value.connected || errorMessage != nil {
                DownloadedMusicView(collectionID: savedCollectionID)
            } else { onlineContent(visibleTracks:visibleTracks) }
        }
        .onReceive(Publishers.CombineLatest(downloads.$collections, downloads.$offlineTracks)
            .map { Self.hasSavedSongs(collectionID: "album:\(albumID)", collections: $0.0, offlineTracks: $0.1) }
            .removeDuplicates()) { value in
                if savedCollectionAvailable != value { savedCollectionAvailable = value }
            }
        .panelRefresh(key: "album:\(albumID):\(account.libraryRevision):\(MusicProviderContext.shared.authenticationKey ?? "guest")") { force in
            if network.value.connected || availableCollection == nil { await load(force: force) }
        }
        .phoneCoverFlow(title: album?.name ?? "", tracks: visibleTracks, isLoading: isLoading && errorMessage == nil, cover: album?.picUrl, source: .album(albumID),
                        context: album.map { .album(id: albumID, name: $0.name) })
        .safeAreaInset(edge: .top) {
            PanelRefreshFailure(message: album == nil || availableCollection != nil ? nil : errorMessage) {
                Task { await load() }
            }
        }
        .toolbar {
            if errorMessage != nil, network.value.connected, album != nil || availableCollection != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("重试")
                        .help("重试").appPageControlMotion()
                }
            }
        }
    }

    private func onlineContent(visibleTracks:[Track]) -> some View {
        return ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if let album {
                    albumHeader(album,visibleTracks:visibleTracks)
                        .aboveHorizontalScroller()
                } else if isLoading {
                    loadingHeader
                    MusicLibraryLoadingView(rowsPerColumn: usesPlaylistStyle ? 6 : 7,
                                            scrollsHorizontally: !usesPlaylistStyle,
                                            showsHorizontalPanel: !usesPlaylistStyle)
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(minHeight: 400)
                }
                if !tracks.isEmpty {
                    MusicTrackPanel(tracks: visibleTracks,
                                    scrollsHorizontally: !usesPlaylistStyle,
                                    showsHorizontalPanel: !usesPlaylistStyle,
                                    source: .album(albumID),
                                              context: album.map { .album(id: albumID, name: $0.name) })
                    #if os(iOS)
                    .environment(\.keepsSongMenuPreview, true)
                    #endif
                }
                AlbumRelatedShelf(albumID:albumID,artistID:otherAlbumArtistID,pages:otherAlbumPages)
            }
        }
        .loadingCrossfade(album == nil && isLoading)
        #if os(iOS)
        .musicLibraryFixedAlbumBackground()
        #else
        .musicLibraryArtworkBackground(album?.picUrl)
        #endif
        .musicLibraryNavigationTitle(album?.name ?? HapticL10n.string( "专辑"), enabled: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var provider: MusicProvider { account.provider(for: albumID) }

    private var isCollected: Bool {
        guard provider == account.provider else { return AggregateCollections.shared.isCollected(album: albumID) }
        return account.likedAlbums.contains { $0.id == albumID }
    }

    private func refreshCollection(force: Bool) async {
        guard provider == account.provider else { await AggregateCollections.shared.load(provider, force: force); return }
        await account.refreshSublists(force: force)
    }

    private func load(force: Bool = true) async {
        guard !isSubscribing else { return }
        let binding = MusicProviderContext.shared.authenticationKey
        if authentication != binding {
            authentication = binding; isSubscribed = false
            otherAlbumPages.replace([], hasMore: false)
            otherAlbumArtistID = nil
        }
        let key = "\(albumID):\(binding ?? "guest"):\(account.libraryRevision):\(network.value.connected)"
        guard let ticket = refreshGate.begin(key: key, lifetime: 300, force: force) else { return }
        var success = false
        otherAlbumPages.invalidate()
        isLoading = album == nil
        errorMessage = nil
        defer {
            if refreshGate.isCurrent(ticket) { isLoading = false }
            refreshGate.finish(ticket, success: success)
        }
        do {
            let response = try await NeteaseAPI.album(id: albumID)
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            albumPublishedDateText = Formatters.date(fromMS: response.album.publishTime)
            album = response.album
            tracks = response.songs
            trackDurationText = Formatters.longDuration(TimeInterval(response.songs.reduce(into:0) { $0 += $1.durationMS })/1000)
            if provider != .qq { isLoading = false }
            if provider == .qq { isSubscribed = isCollected }
            if provider == .qishui, account.isLoggedIn(on: provider) {
                await refreshCollection(force: force)
                guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                isSubscribed = isCollected
            } else if provider.supports(.collectionAlbums), account.isLoggedIn(on: provider), let dynamic = try? await NeteaseAPI.albumDynamic(id: albumID) {
                guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                isSubscribed = dynamic.isSub ?? false
            }
            isLoading = false
            if let artistID = response.album.artist?.id,
               let albums = try? await NeteaseAPI.artistAlbums(id: artistID, limit: 12) {
                guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                otherAlbumArtistID = artistID
                otherAlbumPages.replace(albums.hotAlbums, hasMore: albums.more ?? (albums.hotAlbums.count == 12))
            }
            success = refreshGate.accepts(ticket) && binding == MusicProviderContext.shared.authenticationKey
        } catch {
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func page(_ album: AlbumDetail) -> PlatformPage {
        .album(album, id: albumID, tracks: tracks, provider: provider)
    }

    @ViewBuilder
    private func albumHeader(_ album: AlbumDetail,visibleTracks:[Track]) -> some View {
        PlaylistHeader(
            artworkURL: album.picUrl, title: album.name,
            subtitle: album.artist?.name ?? HapticL10n.string( "专辑"),
            avatarURL: album.artist?.picUrl,
            metadataText: album.publishTime > 0 ? "\(tracks.count) 首歌曲 · \(totalDuration) · \(albumPublishedDateText)" : "\(tracks.count) 首歌曲 · \(totalDuration)",
            filter: $filter, searchFocused: $searchFocused,
            searchPlaceholder: HapticL10n.string( "在专辑中搜索")
        ) {
            PlaylistPrimaryActions(
                isSaved: isSubscribed, canSave: provider.supports(.collectionAlbums) && account.isLoggedIn(on: provider) && !isLoading,
                canPlay: !visibleTracks.isEmpty, isSaving: isSubscribing,
                onToggleSaved: toggleSubscribe,
                onPlayAll: {
                    player.play(tracks: displayedTracks, source: .album(albumID),
                                context: .album(id: albumID, name: album.name))
                },
                saveAccessibilityLabel: isSubscribed ? HapticL10n.string( "取消收藏专辑") : HapticL10n.string( "收藏专辑"),
                saveAccessibilityIdentifier: "albumSubscribe"
            ) {
                Menu {
                    if let artist = album.artist {
                        NavigationLink(value: Destination.artist(artist.id)) {
                            Label("查看歌手", systemImage: "person.fill")
                        }
                    }
                    if let description = album.description, !description.isEmpty {
                        Button { showFullDescription = true } label: {
                            Label("专辑简介", systemImage: "text.alignleft")
                        }
                    }
                    PlatformPageMenu(page: page(album), replace: replaceDestination)
                    DownloadCollectionButton(tracks: tracks, owner: "album:\(albumID)",
                                             name: album.name, menuPresentation: true)
                } label: { PlaylistMoreLabel() }
                .preparesPlatforms(of: page(album))
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier("albumMoreActions")
            }
        }
        .sheet(isPresented: $showFullDescription) {
            NavigationStack {
                ScenePreservingScrollView {
                    Text(album.description ?? "").padding(Theme.Spacing.phonePage)
                }
                .navigationTitle("专辑简介")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showFullDescription = false }.appPageControlMotion()
                    }
                }
            }
            .appPageDestinationMotion(forceLocal: true)
        }
    }

    private var totalDuration: String { trackDurationText }

    private func toggleSubscribe() {
        guard !isSubscribing else { return }
        refreshGate.invalidate()
        isSubscribing = true
        let binding = MusicProviderContext.shared.authenticationKey
        let target = !isSubscribed
        Task {
            defer { isSubscribing = false }
            do {
                try await NeteaseAPI.subscribeAlbum(id: albumID, subscribe: target)
                guard binding == MusicProviderContext.shared.authenticationKey else { return }
                isSubscribed = target
                ToastCenter.shared.show(isSubscribed ? HapticL10n.string( "已收藏专辑") : HapticL10n.string( "已取消收藏"))
                if provider == .qishui || provider == .qq { await refreshCollection(force: true) }
            } catch {
                guard binding == MusicProviderContext.shared.authenticationKey else { return }
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private var loadingHeader: some View {
        MusicLibraryHeaderSkeleton()
    }
}

// A stable owner retains the pagination source without forwarding its
// publications to AlbumDetailView. Only the lower shelf observes it;
// album title, cover and song rows no longer rebuild for shelf loading.
@MainActor
private final class AlbumRelatedShelfOwner:ObservableObject {
    let pages=HorizontalPageSource<AlbumSummary>(pageSize:12)
}
private struct AlbumRelatedShelf:View {
    let albumID:Int
    let artistID:Int?
    @ObservedObject var pages:HorizontalPageSource<AlbumSummary>
    private var loading:HorizontalPageLoading {
        pages.loading { limit,offset in
            guard let id=artistID else {return .init(items:[],hasMore:false)}
            let result=try await NeteaseAPI.artistAlbums(id:id,limit:limit,offset:offset)
            return .init(items:result.hotAlbums,hasMore:result.more ?? (result.hotAlbums.count == limit))
        }
    }

    var body:some View {
        let albums=pages.items.filter{$0.id != albumID}
        VStack(alignment:.leading,spacing:Theme.Spacing.section) {
            if !albums.isEmpty {
                SectionHeader(title:"该歌手的其他专辑")
                    .padding(.horizontal,Theme.Layout.contentInset)
                    .padding(.top,Theme.Spacing.control)
                ProfileDetailCoverShelf(itemCount:albums.count,resetKey:albumID,loading:loading) { visibleCount in
                    ForEach(albums.prefix(visibleCount)) { item in
                        NavigationLink(value:Destination.album(item.id)) {
                            AlbumRelatedCard(item:item).equatable()
                        }
                        .buttonStyle(.interactiveCard)
                    }
                }
            }
            PlayerClearanceSpacer()
        }
    }
}

private struct AlbumRelatedCard:View,Equatable {
    let item:AlbumSummary
    var body:some View {
        CoverCardBody(coverURL:item.picUrl?.resizedImageURL(384),
                      title:item.name,subtitle:Formatters.date(fromMS:item.publishTime))
    }
}
