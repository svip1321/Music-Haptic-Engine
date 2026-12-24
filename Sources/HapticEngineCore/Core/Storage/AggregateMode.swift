import Combine
import Foundation

/// Uses every enabled account at once, in the user's platform order. The first
/// enabled account backs the app's default request context; every page shows
/// all platforms, so no account is singled out to the user.
@MainActor
final class AggregateMode: ObservableObject {
    static let shared = AggregateMode()

    struct Library {
        let userID: String
        var playlists: [PlaylistSummary] = []
        var likedIDs: Set<Int> = []
        var error: String?
    }

    /// Platforms whose accounts are signed in but switched off.
    @Published private(set) var disabledProviders: Set<MusicProvider>
    /// Platforms switched on without an account: browsed as a guest.
    @Published private(set) var guestProviders: Set<MusicProvider>
    /// Libraries of the platforms other than the active one, which `AccountStore` owns.
    @Published private(set) var libraries: [MusicProvider: Library] = [:]
    @Published private(set) var loadingProviders: Set<MusicProvider> = []
    /// Every platform, in the order chosen in account management. It ranks the
    /// platforms for playback, home shelves, the library and search results.
    @Published private(set) var order: [MusicProvider]
    private var gates: [MusicProvider: PanelRefreshGate] = [:]
    private var pendingLikes: Set<Int> = []
    private var likedPresentationTasks: [MusicProvider: Task<Void, Never>] = [:]
    private var likedPresentationTickets: [MusicProvider: UUID] = [:]

    private var account: AccountStore { .shared }
    private var manager: MusicAccountManager { .shared }

    private static let disabledKey = "music.aggregate.disabledProviders"
    private static let orderKey = "music.aggregate.providerOrder"
    private static let guestKey = "music.aggregate.guestProviders"
    private let defaults = UserDefaults.standard

    private init() {
        disabledProviders = Set((defaults.stringArray(forKey: Self.disabledKey) ?? []).compactMap(MusicProvider.init(rawValue:)))
        guestProviders = Set((defaults.stringArray(forKey: Self.guestKey) ?? []).compactMap(MusicProvider.init(rawValue:)))
        order = Self.normalized(defaults.stringArray(forKey: Self.orderKey) ?? [])
    }

    /// Saved order first; platforms added later go to the end.
    nonisolated static func normalized(_ saved: [String]) -> [MusicProvider] {
        var result: [MusicProvider] = []
        for provider in saved.compactMap(MusicProvider.init(rawValue:)) where !result.contains(provider) {
            result.append(provider)
        }
        return result + MusicProvider.allCases.filter { !result.contains($0) }
    }

    /// Moves platforms in the order, as List's onMove reports it.
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var next = order
        let moving = source.sorted().map { next[$0] }
        for index in source.sorted(by: >) { next.remove(at: index) }
        let target = destination - source.filter { $0 < destination }.count
        next.insert(contentsOf: moving, at: min(max(target, 0), next.count))
        setOrder(next)
        Task { await adoptBase() }
    }

    /// Saves a new order. The default request context follows it on the next
    /// `adoptBase()`, so a drag does not switch sessions at every step.
    func setOrder(_ providers: [MusicProvider]) {
        let next = Self.normalized(providers.map(\.rawValue))
        guard next != order else { return }
        order = next
        defaults.set(next.map(\.rawValue), forKey: Self.orderKey)
        account.objectWillChange.send()
    }

    /// Sorts platforms by the user's order.
    func sorted(_ providers: some Sequence<MusicProvider>) -> [MusicProvider] {
        let set = Set(providers)
        return order.filter(set.contains)
    }

    /// Signed-in and enabled platforms, in the user's order.
    var providers: [MusicProvider] {
        order.filter { isEnabled($0) && userID(of: $0) != nil }
    }

    /// Enabled platforms whose recommendations and charts are aggregated:
    /// the signed-in ones plus those switched on as a guest.
    var browsingProviders: [MusicProvider] {
        order.filter { isEnabled($0) && (userID(of: $0) != nil || guestProviders.contains($0)) }
    }

    /// Search needs no account: every platform, in the user's order.
    var searchProviders: [MusicProvider] { order }

    /// Whether a platform is browsed without signing in.
    func isGuest(_ provider: MusicProvider) -> Bool { userID(of: provider) == nil }

    /// Whether any signed-in, enabled platform has a music cloud drive.
    var hasCloud: Bool { providers.contains { $0.supports(.cloud) } }

    /// The account each platform is used with.
    func account(of provider: MusicProvider) -> MusicAccount? {
        guard let userID = userID(of: provider) else { return nil }
        return manager.accounts.first { $0.provider == provider && $0.userID == userID }
    }

    func userID(of provider: MusicProvider) -> String? {
        if provider == account.provider { return account.isLoggedIn ? account.displayUserID : nil }
        guard let live = manager.liveUserID(of: provider),
              manager.accounts.contains(where: { $0.provider == provider && $0.userID == live }) else { return nil }
        return live
    }

    // MARK: - Enabling

    func isEnabled(_ provider: MusicProvider) -> Bool { !disabledProviders.contains(provider) }

    /// Whether any account is signed in and enabled.
    var hasLibrary: Bool { !providers.isEmpty }

    /// Whether this account's playlists and recommendations are shown.
    func isUsing(_ item: MusicAccount) -> Bool {
        isEnabled(item.provider) && (manager.currentID == item.id || manager.liveUserID(of: item.provider) == item.userID)
    }

    /// A platform uses one account at a time: enabling a second one replaces the first.
    func toggle(_ item: MusicAccount) async throws {
        if isUsing(item) {
            setEnabled(false, provider: item.provider)
            await adoptBase()
        } else {
            if item.provider == account.provider {
                try await manager.makeBase(item)
            } else {
                try manager.useSession(of: item)
            }
            setEnabled(true, provider: item.provider)
            await adoptBase()
            await refresh(force: true)
        }
        account.objectWillChange.send()
    }

    /// Whether a platform without an account is switched on.
    func isUsingGuest(_ provider: MusicProvider) -> Bool { isEnabled(provider) && guestProviders.contains(provider) }

    /// Switches a platform without an account on or off; its content is browsed as a guest.
    func toggleGuest(_ provider: MusicProvider) {
        let enable = !isUsingGuest(provider)
        if enable { guestProviders.insert(provider) } else { guestProviders.remove(provider) }
        defaults.set(guestProviders.map(\.rawValue).sorted(), forKey: Self.guestKey)
        if enable { setEnabled(true, provider: provider) }
        account.objectWillChange.send()
    }

    func setEnabled(_ enabled: Bool, provider: MusicProvider) {
        guard enabled != isEnabled(provider) else { return }
        if enabled { disabledProviders.remove(provider) } else { disabledProviders.insert(provider) }
        defaults.set(disabledProviders.map(\.rawValue).sorted(), forKey: Self.disabledKey)
        gates[provider]?.invalidate()
        if !enabled {
            libraries[provider] = nil
            loadingProviders.remove(provider)
        }
        account.objectWillChange.send()
    }

    // MARK: - Default request context

    /// Keeps the app's default request context on the first enabled account in
    /// the user's order. True when another account was adopted.
    @discardableResult
    func adoptBase() async -> Bool {
        guard !manager.isSwitching else { return false }
        let saved = Set(manager.accounts.map(\.provider))
        let candidates = order.filter {
            isEnabled($0) && (saved.contains($0) || ($0 == account.provider && account.hasAuthCookie))
        }
        guard let target = Self.base(order: order, candidates: candidates) else { return false }
        guard target != account.provider || !account.hasAuthCookie else { return false }
        let owned = manager.accounts.filter { $0.provider == target }
        let live = manager.liveUserID(of: target)
        guard let item = owned.first(where: { $0.userID == live }) ?? owned.last else { return false }
        do { try await manager.makeBase(item) } catch { return false }
        return true
    }

    nonisolated static func base(order: [MusicProvider], candidates: [MusicProvider]) -> MusicProvider? {
        order.first(where: candidates.contains)
    }

    // MARK: - Library

    func invalidate() { gates.values.forEach { $0.invalidate() } }

    /// Loads the other platforms side by side; a slow one never holds back the rest.
    func refresh(force: Bool = false) async {
        manager.restoreInactiveSessions()
        let active = providers.filter { $0 != account.provider }
        for provider in libraries.keys where !active.contains(provider) { libraries[provider] = nil }
        await withTaskGroup(of: Void.self) { group in
            for provider in active { group.addTask { await self.load(provider, force: force) } }
        }
    }

    private func load(_ provider: MusicProvider, force: Bool) async {
        guard let userID = userID(of: provider) else { return }
        if libraries[provider]?.userID != userID { libraries[provider] = Library(userID: userID) }
        let gate = gates[provider] ?? PanelRefreshGate()
        gates[provider] = gate
        guard let ticket = gate.begin(key: "\(userID):\(MusicProviderContext.shared.ticket)", lifetime: 300, force: force) else { return }
        loadingProviders.insert(provider)
        var success = false
        defer {
            if gate.isCurrent(ticket) { loadingProviders.remove(provider) }
            gate.finish(ticket, success: success)
        }
        do {
            try await MusicProviderContext.scope(provider) {
                if provider == .qq, await QQMusicAuth.shared.refreshCredentialIfNeeded() {
                    manager.syncLiveSession(of: .qq)
                }
                let uid = Int(userID) ?? 0
                let playlists = try await NeteaseAPI.userPlaylists(uid: uid)
                guard accepts(ticket, gate, provider, userID) else { return }
                libraries[provider]?.playlists = playlists
                account.objectWillChange.send()
                let liked: [Int]
                if provider == .netease || provider == .qq {
                    liked = try await NeteaseAPI.likedTrackIDs(uid: uid)
                } else if let list = playlists.first(where: \.isLikedSongsList) {
                    liked = try await NeteaseAPI.playlistDetail(id: list.id).playlist.tracks.map(\.id)
                } else { liked = [] }
                guard accepts(ticket, gate, provider, userID) else { return }
                if pendingLikes.isEmpty { libraries[provider]?.likedIDs = Set(liked) }
                if provider != .netease, let current = libraries[provider]?.playlists {
                    let covered = current.map(PlatformMusicAPI.shared.applyingLikedCover)
                    if covered != current { libraries[provider]?.playlists = covered }
                }
                libraries[provider]?.error = nil
                success = true
            }
        } catch is CancellationError { return }
        catch {
            guard accepts(ticket, gate, provider, userID) else { return }
            libraries[provider]?.error = error.localizedDescription
        }
        account.objectWillChange.send()
    }

    private func accepts(_ ticket: PanelRefreshGate.Ticket, _ gate: PanelRefreshGate,
                         _ provider: MusicProvider, _ userID: String) -> Bool {
        isEnabled(provider) && gate.accepts(ticket) && libraries[provider]?.userID == userID
    }

    /// A platform's whole library: 「我喜欢」 first, then created, then saved playlists.
    func playlists(of provider: MusicProvider) -> [PlaylistSummary] {
        let all = provider == account.provider ? account.userPlaylists : libraries[provider]?.playlists ?? []
        let liked = provider == account.provider ? account.likedSongsPlaylist?.id : all.first(where: \.isLikedSongsList)?.id
        let base = provider == account.provider
        let createdIDs = base ? Set(account.createdPlaylists.map(\.id)) : []
        var favorites: [PlaylistSummary] = [], created: [PlaylistSummary] = [], saved: [PlaylistSummary] = []
        for item in all {
            if item.id == liked { favorites.append(item) }
            else if base ? createdIDs.contains(item.id) : isCreated(item, on: provider) { created.append(item) }
            else { saved.append(item) }
        }
        return favorites + created + saved
    }

    func isCreated(_ playlist: PlaylistSummary, on provider: MusicProvider) -> Bool {
        if provider == account.provider {
            return playlist.id == account.likedSongsPlaylist?.id || account.createdPlaylists.contains { $0.id == playlist.id }
        }
        if playlist.isLikedSongsList { return true }
        if playlist.subscribed { return false }
        return provider == .qishui || owns(creatorID: playlist.creator?.userId, on: provider)
    }

    /// NetEase reports its own user IDs; the other platforms' lists carry the active profile.
    func owns(creatorID: Int?, on provider: MusicProvider) -> Bool {
        guard let creatorID else { return false }
        if provider == .netease, provider != account.provider { return String(creatorID) == libraries[.netease]?.userID }
        return creatorID == account.profile?.userId
    }

    // MARK: - Favorites

    func isLiked(_ trackID: Int) -> Bool { libraries.values.contains { $0.likedIDs.contains(trackID) } }

    func likedIDs(of provider: MusicProvider) -> Set<Int> {
        provider == account.provider ? account.likedTrackIDs : libraries[provider]?.likedIDs ?? []
    }

    func toggleLike(trackID: Int, on provider: MusicProvider) async {
        guard provider.supportsFavoriteChanges else { return }
        guard libraries[provider] != nil else {
            ToastCenter.shared.show(HapticL10n.string( "启用\(provider.name)账号后即可收藏歌曲"))
            return
        }
        guard pendingLikes.insert(trackID).inserted else { return }
        defer {
            pendingLikes.remove(trackID)
            gates[provider]?.invalidate()
        }
        gates[provider]?.invalidate()
        let like = !likedIDs(of: provider).contains(trackID)
        let userID = libraries[provider]?.userID
        set(trackID, liked: like, on: provider)
        do {
            try await MusicProviderContext.scope(provider) { try await NeteaseAPI.likeTrack(id: trackID, like: like) }
            if libraries[provider]?.userID == userID {
                refreshLikedPresentation(on: provider, trackID: trackID, liked: like)
            }
        } catch {
            guard libraries[provider]?.userID == userID else { return }
            set(trackID, liked: !like, on: provider)
            ToastCenter.shared.show(error.localizedDescription)
        }
        NowPlayingManager.shared.refreshLikeState()
    }

    /// Likes affect the displayed cover as well as membership. The response
    /// can lag the mutation briefly; never publish the previous version as new.
    func refreshLikedPresentation(on provider: MusicProvider, trackID: Int, liked: Bool) {
        guard provider == .netease || provider == .qq,
              let userID = userID(of: provider), let list = likedPlaylist(of: provider) else { return }
        likedPresentationTasks[provider]?.cancel()
        let ticket = UUID()
        likedPresentationTickets[provider] = ticket
        likedPresentationTasks[provider] = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.likedPresentationTickets[provider] == ticket {
                    self.likedPresentationTasks[provider] = nil
                    self.likedPresentationTickets[provider] = nil
                }
            }
            for attempt in 0..<3 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .milliseconds(attempt == 1 ? 450 : 900)) }
                    catch { return }
                }
                guard !Task.isCancelled, self.likedPresentationTickets[provider] == ticket,
                      self.userID(of: provider) == userID, self.likedPlaylist(of: provider)?.id == list.id,
                      self.likedIDs(of: provider).contains(trackID) == liked else { return }
                guard let detail = try? await Self.requestLikedPresentation(provider: provider, id: list.id) else { continue }
                guard !Task.isCancelled, self.likedPresentationTickets[provider] == ticket,
                      self.userID(of: provider) == userID, self.likedPlaylist(of: provider)?.id == list.id,
                      self.likedIDs(of: provider).contains(trackID) == liked else { return }
                let contains = detail.trackIds.contains { $0.id == trackID } || detail.tracks.contains { $0.id == trackID }
                guard detail.id == list.id, contains == liked else { continue }
                if provider == self.account.provider {
                    self.account.applyLikedPresentation(detail, on: provider, userID: userID)
                } else if let library = self.libraries[provider], library.userID == userID,
                          let index = library.playlists.firstIndex(where: { $0.id == list.id }) {
                    var summary = library.playlists[index]
                    summary.coverURL = detail.coverURL ?? summary.coverURL
                    self.gates[provider]?.invalidate()
                    self.libraries[provider]?.playlists[index] = summary
                    self.account.likedPresentationChanged()
                }
                return
            }
        }
    }

    private static func requestLikedPresentation(provider: MusicProvider, id: Int) async throws -> PlaylistDetail {
        try await MusicProviderContext.scope(provider) {
            try await NeteaseAPI.playlistDetail(id: id).playlist
        }
    }

    private func set(_ trackID: Int, liked: Bool, on provider: MusicProvider) {
        if liked { libraries[provider]?.likedIDs.insert(trackID) } else { libraries[provider]?.likedIDs.remove(trackID) }
        account.objectWillChange.send()
    }

    // MARK: - Playlist edits

    func insert(_ playlist: PlaylistSummary, on provider: MusicProvider) {
        guard libraries[provider] != nil else { return }
        libraries[provider]?.playlists.removeAll { $0.id == playlist.id }
        libraries[provider]?.playlists.insert(playlist, at: 0)
        gates[provider]?.invalidate()
    }

    func rename(playlistID: Int, name: String, on provider: MusicProvider) {
        guard let index = libraries[provider]?.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        libraries[provider]?.playlists[index].name = name
        gates[provider]?.invalidate()
    }

    func remove(playlistID: Int, on provider: MusicProvider) {
        libraries[provider]?.playlists.removeAll { $0.id == playlistID }
        gates[provider]?.invalidate()
    }
}
