import Combine
import CryptoKit
import Foundation
import Network
#if os(iOS)
import UIKit
#endif

@MainActor
final class DownloadProgress: ObservableObject {
    struct Value { let received: Int64; let expected: Int64 }
    @Published var values: [UUID: Value] = [:]

    func fraction(for job: DownloadJob) -> Double? {
        if [.verifying, .complete].contains(job.status) { return 1 }
        let value = values[job.id]
        let expected = max(value?.expected ?? 0, job.expectedBytes)
        guard expected > 0 else { return nil }
        return min(1, max(0, Double(value?.received ?? job.receivedBytes) / Double(expected)))
    }
}

/// One track's transfer fraction, split off `TrackDownloadState` so the byte
/// counter that ticks four times a second only redraws its own progress ring.
@MainActor
final class TrackProgressState: ObservableObject {
    @Published private(set) var fraction: Double?
    fileprivate func apply(_ value: Double?) { if value != fraction { fraction = value } }
}

/// One track's download state. Rows observe this instead of the whole manager,
/// so another track's progress event cannot re-evaluate every visible row.
@MainActor
final class TrackDownloadState: ObservableObject {
    struct Value: Equatable {
        var jobID: UUID?
        var status: DownloadStatus?
        var isDownloaded = false
        var isExplicitlyCached = false
        var isPlaybackCacheJob = false
        var isOffline = false
        var needsNetwork = false
    }
    let trackID: Int
    let progress = TrackProgressState()
    @Published private(set) var value = Value()

    var jobID: UUID? { value.jobID }
    /// The pending job's status, or nil when the track has no unfinished job.
    var status: DownloadStatus? { value.status }
    var isDownloaded: Bool { value.isDownloaded }
    var isExplicitlyCached: Bool { value.isExplicitlyCached }
    var isPlaybackCacheJob: Bool { value.isPlaybackCacheJob }
    var isOffline: Bool { value.isOffline }
    var needsNetwork: Bool { value.needsNetwork }

    fileprivate init(trackID: Int) { self.trackID = trackID }
    fileprivate func apply(_ new: Value) { if new != value { value = new } }
}

@MainActor
final class DownloadManager: ObservableObject {
    /// Downloads come only from the user's custom sources, so they belong to
    /// the device, not to a music account. This is the partition the offline
    /// store and its display data keep them in.
    nonisolated static let scope = "device"

    static let shared: DownloadManager = {
        let root = OfflineStore.shared.directory.appendingPathComponent("downloads", isDirectory: true)
        let manager = DownloadManager(store: .shared, metadata: .shared, persistence: DownloadCatalogStore(directory: root),
                                      transport: BackgroundDownloadTransport(inbox: root.appendingPathComponent("inbox")))
        manager.observeForeground()
        manager.observeManualCacheAccounts()
        if !HapticEnginePaths.isOfflineUITest { manager.monitorNetwork() }
        Task { await manager.start() }
        return manager
    }()

    typealias Resolver = (Track, String, String) async throws -> OfflineAudioResource
    typealias MetadataFetcher = (Track, String) async -> Void
    @Published private(set) var jobs: [DownloadJob] = []
    @Published private(set) var collections: [DownloadCollection] = []
    @Published private(set) var offlineTracks: [OfflineLibraryTrack] = [] {
        didSet { rebuildDownloadIndex() }
    }
    @Published private(set) var isReady = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var network = DownloadNetworkState.unknown
    private(set) var downloadedTracks: [OfflineLibraryTrack] = []
    private(set) var downloadedTrackIDs: Set<Int> = []
    private(set) var offlineTracksByID: [Int: OfflineLibraryTrack] = [:]
    /// Songs the platform's song cache can play without the network. Downloads
    /// know nothing about the cache, but a row offline needs one answer.
    private(set) var cachedTrackIDs: Set<Int> = []
    @Published private var verifiedManualSavedCaches: [ManualLocalCacheRow] = []
    var explicitLocalCaches: [ManualLocalCacheRow] {
        let account = AccountStore.shared
        guard account.isLoggedIn, let scope = account.offlineScope else { return [] }
        return verifiedManualSavedCaches.filter { $0.scope == scope }
    }
    private var manualCacheAccountObservers: Set<AnyCancellable> = []
    private var manualCacheRefreshID = UUID()
    private var manualMetadataWorkers: [String: (UUID, Task<Void, Never>)] = [:]
    private var manualMetadataLastAttempt: [String: Date] = [:]

    var explicitlyCachedTrackIDs: Set<Int> {
        Set(explicitLocalCaches.map(\.id))
    }
    private(set) var jobsByTrackID: [Int: DownloadJob] = [:]
    private(set) var pendingJobsByTrackID: [Int: DownloadJob] = [:]
    func isDownloaded(trackID: Int) -> Bool { downloadedTrackIDs.contains(trackID) }
    var pendingJobs: [DownloadJob] {
        jobs.filter { !$0.owners.isEmpty && $0.status != .complete && $0.status != .cancelled }
    }

    var storageAssetIDs: Set<String> {
        Set(catalog.jobs.filter { !$0.owners.isEmpty && !$0.isPlaybackCache }.flatMap { [$0.assetID, $0.descriptor?.identity.id].compactMap { $0 } })
    }

    func downloadedSongs(in collectionID: String? = nil) -> [Track] {
        guard let collectionID else { return downloadedTracks.map(\.track) }
        guard let collection = collections.first(where: { $0.id == collectionID }) else { return [] }
        let available = Set(downloadedTracks.map(\.id))
        var seen: Set<Int> = []
        return collection.tracks.filter { available.contains($0.id) && seen.insert($0.id).inserted }
    }

    /// Metadata already held by the phone, shared by all playback entry points.
    func localTracks(for context: PlayContext, likedTrackIDs: Set<Int> = []) -> [Track] {
        if let id = context.downloadCollectionID, let collection = collections.first(where: { $0.id == id }) {
            return collection.tracks
        }
        switch context.kind {
        case .playlist:
            return offlineTracks.map(\.track).filter { likedTrackIDs.contains($0.id) }
        case .album:
            return offlineTracks.map(\.track).filter { $0.album.id == context.id }.sorted { $0.trackNo < $1.trackNo }
        case .artist:
            return offlineTracks.map(\.track).filter { $0.artists.contains { $0.id == context.id } }
        case .cloud:
            return offlineTracks.map(\.track).filter(\.isCloud)
        case .recents:
            return offlineTracks.compactMap { item -> (Track, Date)? in
                guard let played = item.assets.compactMap(\.lastPlayed).max() else { return nil }
                return (item.track, played)
            }.sorted { $0.1 > $1.1 }.map(\.0)
        default:
            return []
        }
    }
    let progress = DownloadProgress()
    private let scope = DownloadManager.scope
    private let store: OfflineStore
    private let metadata: OfflineMetadataStore
    private let persistence: DownloadCatalogStore
    private let transport: any DownloadTransport
    private let resolver: Resolver
    private let metadataFetcher: MetadataFetcher
    private let metadataReader: (Int, String) async -> Track?
    private let cachedTracks: () async -> Set<Int>
    private let retrySleep: (Duration) async throws -> Void
    private var catalog = DownloadCatalog()
    private var networkRetries: [UUID: Int] = [:]
    private var networkRetryTasks: [UUID: Task<Void, Never>] = [:]
    private var workers: [UUID: (attempt: UUID, task: Task<Void, Never>)] = [:]
    private var displayWorkers: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private var restoration: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var monitor: NWPathMonitor?
    private var backgroundCompletion: (() -> Void)?
    private var backgroundEventsDelivered = false
    private var libraryScanID = UUID()
    /// Songs merged while the current scan runs; their entries are newer than
    /// the scan's snapshot, so the scan keeps them when it publishes.
    private var libraryMergedTrackIDs: Set<Int> = []
    private var batchOperations = 0
    private var preparationSuspended = false
    private var foregroundObserver: NSObjectProtocol?
    /// Weak so an entry dies with the last row showing it; the view that asked
    /// for it holds the only strong reference.
    private struct WeakTrackState { weak var state: TrackDownloadState? }
    private var trackStates: [Int: WeakTrackState] = [:]

    init(store: OfflineStore, metadata: OfflineMetadataStore, persistence: DownloadCatalogStore,
         transport: any DownloadTransport,
         resolver: Resolver? = nil,
         metadataFetcher: MetadataFetcher? = nil,
         metadataReader: ((Int, String) async -> Track?)? = nil,
         cachedTracks: @escaping () async -> Set<Int> = { await DownloadManager.platformCachedTrackIDs() },
         retrySleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.metadata = metadata
        self.persistence = persistence
        self.transport = transport
        self.resolver = resolver ?? { try await OfficialDownload.resource(track: $0, quality: $1, accountScope: $2) }
        usesProductionResolver = resolver == nil
        self.metadataFetcher = metadataFetcher ?? { await metadata.fetchDisplayData(track: $0, scope: $1) }
        self.metadataReader = metadataReader ?? { await metadata.track(id: $0, scope: $1) }
        self.cachedTracks = cachedTracks
        self.retrySleep = retrySleep
    }

    func start() async {
        if let restoration { await restoration.value; return }
        guard !isReady else { return }
        let task = Task {
            await self.restore()
            self.restoration = nil
        }
        restoration = task
        if eventTask == nil {
            let events = transport.events
            eventTask = Task { [weak self] in
                for await event in events {
                    guard let self, !Task.isCancelled else { return }
                    await self.restoration?.value
                    if self.isReady { await self.handle(event) }
                    else if case .backgroundEventsFinished = event {
                        self.backgroundEventsDelivered = true
                        self.finishBackgroundEventsIfPossible()
                    }
                    // Completed receipts remain on disk until restoration can
                    // read the catalog. Drain transient progress in the meantime.
                }
            }
        }
        await task.value
    }

    private func restore() async {
        do {
            catalog = try await persistence.load()
            for i in catalog.jobs.indices where catalog.jobs[i].pin == nil {
                let status = catalog.jobs[i].status
                guard status == .failed || status == .unavailable,
                      let message = catalog.jobs[i].errorMessage else { continue }
                catalog.jobs[i].errorMessage = Self.updatedOfficialFailureMessage(message)
            }
            await adoptAccountDownloads()
            let discarded = catalog.jobs.filter { $0.owners.isEmpty && $0.status == .cancelled }
            catalog.jobs.removeAll { $0.owners.isEmpty && $0.status == .cancelled }
            for job in discarded { try? await persistence.saveResumeData(nil, jobID: job.id) }
            let received = await transport.restoreTasks()
            let existing = Set(received.keys)
            let receipts = try transport.completedDownloads()
            let receiptTokens = Set(receipts.map(\.token))
            let validTokens = Set(catalog.jobs.filter { !$0.owners.isEmpty }.compactMap(\.token))
            for token in existing.subtracting(validTokens) { transport.cancel(token: token) }
            for i in catalog.jobs.indices {
                guard !catalog.jobs[i].owners.isEmpty, catalog.jobs[i].status != .complete else { continue }
                let job = catalog.jobs[i]
                if ![.paused, .cancelled, .failed, .unavailable].contains(job.status),
                          !existing.contains(job.token ?? ""), !receiptTokens.contains(job.token ?? "") {
                    catalog.jobs[i].status = .queued
                    catalog.jobs[i].attempt = nil
                }
            }
            // Existing completed files recover a crash between importing audio
            // and saving a complete job. No second download is necessary.
            await reconcileCompletedAssets()
            try? await store.removeUnretained(keeping: storageAssetIDs)
            for job in catalog.jobs {
                guard let token = job.token, let receivedBytes = received[token],
                      !receiptTokens.contains(token) else { continue }
                guard current(job), [.resolving, .downloading, .waitingNetwork, .verifying].contains(job.status),
                      let descriptor = job.descriptor else {
                    transport.cancel(token: token)
                    continue
                }
                do {
                    try await store.reserveDownload(token: token, bytes: Self.transferReservationBytes(for: job, expected: descriptor.byteCount, received: receivedBytes))
                    guard current(job), let i = index(job.id) else {
                        transport.cancel(token: token)
                        await store.releaseDownloadReservation(token: token)
                        continue
                    }
                    catalog.jobs[i].receivedBytes = receivedBytes
                    catalog.jobs[i].expectedBytes = descriptor.byteCount
                } catch {
                    transport.cancel(token: token)
                    await fail(job: job, error: error)
                }
            }
            for receipt in receipts { await handle(.finished(receipt)) }
            try await persist()
            isReady = true
            errorMessage = nil
            publish()
            await refreshLibrary()
            setNetwork(network)
        } catch {
            errorMessage = HapticL10n.string( "无法读取下载记录，请重试")
        }
    }

    /// Earlier builds kept downloads per music account. Moves their files,
    /// display data and job records to the device's partition, once.
    private func adoptAccountDownloads() async {
        let protected = Set(catalog.jobs.filter(\.usesCachePresentation).compactMap(\.cacheAccountScope))
        try? await metadata.adoptScopes(into: scope, excluding: protected)
        guard (try? await store.metadataTrackIDs().keys.contains { $0 != scope }) == true
                || catalog.jobs.contains(where: { !$0.usesCachePresentation &&
                    ($0.descriptor.map { $0.identity.accountScope != scope } ?? false) }) else { return }
        let moved = (try? await store.adoptScope(scope)) ?? [:]
        for i in catalog.jobs.indices {
            guard !catalog.jobs[i].usesCachePresentation,
                  let old = catalog.jobs[i].descriptor, old.identity.accountScope != scope else { continue }
            let id = old.identity
            catalog.jobs[i].descriptor = OfflineAudioDescriptor(
                identity: .init(accountScope: scope, trackID: id.trackID, source: id.source, quality: id.quality,
                                format: id.format, contentMD5: id.contentMD5),
                byteCount: old.byteCount, duration: old.duration)
            if let assetID = catalog.jobs[i].assetID {
                catalog.jobs[i].assetID = moved[assetID] ?? catalog.jobs[i].descriptor?.identity.id
            }
        }
        var seen = Set<String>()
        catalog.collections.removeAll { !seen.insert($0.id).inserted }
        try? await persist()
    }

    static func manualSettingsQuality(_ settings: SettingsManager) -> AudioQuality {
        settings.alwaysHighestAudioQuality ? .hires : settings.preferredPlaybackQuality
    }

    private struct CachePromotionAuthority: Equatable {
        let scope: String
        let revision: UUID

        @MainActor static func current(for track: Track) -> Self? {
            let account = AccountStore.shared
            guard track.provider == account.provider, account.isLoggedIn,
                  let scope = account.offlineScope, scope != "guest", !scope.hasSuffix(":guest") else { return nil }
            return .init(scope: scope, revision: account.sessionRevision)
        }
    }

    // Explicit authorization is pinned to the authenticated session and is
    // deliberately never inferred on process restart or after account switch.
    private var cachePromotionAuthorities: [UUID: CachePromotionAuthority] = [:]

    private static func requestedSettingsQuality() -> String {
        let settings = SettingsManager.shared
        return settings.alwaysHighestAudioQuality
            ? OfficialDownload.automaticHighestQuality
            : settings.preferredPlaybackQuality.rawValue
    }

    func enqueueUsingPlaybackSettings(track: Track, allowsMetered: Bool) async {
        await enqueue(track: track, quality: Self.requestedSettingsQuality(), allowsMetered: allowsMetered)
    }

    @discardableResult
    func enqueueUsingPlaybackSettings(tracks: [Track], owner: String, name: String?, allowsMetered: Bool) async -> Bool {
        await enqueue(tracks: tracks, owner: owner, name: name,
                      quality: Self.requestedSettingsQuality(), allowsMetered: allowsMetered)
    }

    func enqueuePlaybackCacheUsingSettings(track: Track, allowsMetered: Bool) async {
        await enqueuePlaybackCache(track: track, quality: OfficialDownload.automaticHighestQuality, allowsMetered: allowsMetered)
    }

    @discardableResult
    func enqueuePlaybackCacheUsingSettings(tracks: [Track], owner: String, name: String?, allowsMetered: Bool) async -> Bool {
        await enqueuePlaybackCache(tracks: tracks, owner: owner, name: name,
                                   quality: OfficialDownload.automaticHighestQuality, allowsMetered: allowsMetered)
    }

    func enqueuePlaybackCache(track: Track, quality: String, allowsMetered: Bool) async {
        await enqueuePlaybackCache(tracks: [track], owner: "single:\(track.id)", name: nil,
                                   quality: quality, allowsMetered: allowsMetered)
    }

    @discardableResult
    func enqueuePlaybackCache(tracks: [Track], owner: String, name: String?, quality: String, allowsMetered: Bool) async -> Bool {
        await enqueue(tracks: tracks, owner: owner, name: name, quality: quality,
                      allowsMetered: allowsMetered, kind: .playbackCache)
    }

    func enqueueOfficialLocalFile(track: Track, quality: String, allowsMetered: Bool) async {
        await enqueue(tracks: [track], owner: "single-file:\(track.id)", name: nil, quality: quality,
                      allowsMetered: allowsMetered, kind: .manualSavedCache, manualFileExportRequested: true)
    }

    func enqueue(track: Track, quality: String, allowsMetered: Bool, pin: CustomSourcePin? = nil) async {
        await enqueue(tracks: [track], owner: "single:\(track.id)", name: nil, quality: quality, allowsMetered: allowsMetered,
                      pin: pin)
    }

    @discardableResult
    func enqueue(tracks: [Track], owner: String, name: String?, quality: String, allowsMetered: Bool,
                 pin: CustomSourcePin? = nil, kind: DownloadJobKind? = nil,
                 manualFileExportRequested: Bool = false) async -> Bool {
        // Capture which signed-in session authorized the explicit action before
        // any suspension. Collection actions grant the same track-by-track
        // authority as a single action, never an anonymous/legacy cache hit.
        var authorities: [Int: CachePromotionAuthority] = [:]
        if usesProductionResolver, pin == nil {
            for track in tracks where authorities[track.id] == nil {
                authorities[track.id] = CachePromotionAuthority.current(for: track)
            }
        }
        await start()
        guard isReady, !tracks.isEmpty else { return false }
        if let name, kind == nil {
            catalog.collections.removeAll { $0.id == owner }
            catalog.collections.append(.init(id: owner, name: name, tracks: tracks, savedAt: Date()))
        }
        var seen: Set<Int> = []
        var resumableIDs: Set<UUID> = []
        for track in tracks where seen.insert(track.id).inserted {
            let authority = authorities[track.id]
            if let i = catalog.jobs.firstIndex(where: {
                $0.track.id == track.id && $0.quality == quality && $0.kind == kind
                    && (kind == nil || $0.cacheAccountScope == authority?.scope)
                    && ($0.manualFileExportRequested == true) == manualFileExportRequested
            }) {
                if kind != nil, !catalog.jobs[i].status.isWorking {
                    catalog.jobs[i].cacheRequestedAt = .now
                    if catalog.jobs[i].status == .complete {
                        catalog.jobs[i].status = .queued
                        catalog.jobs[i].attempt = nil
                    }
                }
                if kind == nil, let authority, CachePromotionAuthority.current(for: track) == authority, catalog.jobs[i].pin == nil {
                    cachePromotionAuthorities[catalog.jobs[i].id] = authority
                } else if pin != nil {
                    cachePromotionAuthorities[catalog.jobs[i].id] = nil
                }
                catalog.jobs[i].owners.insert(owner)
                if let pin, catalog.jobs[i].pin != pin, catalog.jobs[i].status != .complete {
                    // Another source was picked: the old address and its bytes no longer apply.
                    catalog.jobs[i].pin = pin
                    if catalog.jobs[i].status.canResume {
                        catalog.jobs[i].resetTransferState()
                        try? await persistence.saveResumeData(nil, jobID: catalog.jobs[i].id)
                    }
                }
                let job = catalog.jobs[i]
                // A new explicit request resumes a paused/waiting shared job.
                // Active requests can gain approval from another owner without
                // revoking the networks their existing owner already allowed.
                // A live transfer keeps its bytes: its request is only rebuilt
                // once the path turns metered (see setNetwork).
                if job.status.canResume {
                    resumableIDs.insert(job.id)
                } else if allowsMetered && !job.allowsMetered {
                    if job.status == .downloading { catalog.jobs[i].allowsMetered = true }
                    else { resumableIDs.insert(job.id) }
                }
            } else {
                var job = DownloadJob(track: track, quality: quality, owner: owner, allowsMetered: allowsMetered)
                job.pin = pin
                job.kind = kind
                if manualFileExportRequested && kind == .manualSavedCache { job.manualFileExportRequested = true }
                if kind == .playbackCache || kind == .manualSavedCache {
                    job.cacheAccountScope = authority?.scope
                    job.cacheRequestedAt = .now
                    job.metadataPending = false
                }
                if kind == nil, let authority, CachePromotionAuthority.current(for: track) == authority {
                    cachePromotionAuthorities[job.id] = authority
                }
                catalog.jobs.append(job)
            }
        }
        let liveJobIDs = Set(catalog.jobs.map(\.id))
        cachePromotionAuthorities = cachePromotionAuthorities.filter { liveJobIDs.contains($0.key) }
        if name != nil, kind == nil {
            let obsolete = catalog.jobs.filter { !$0.usesCachePresentation && $0.owners.contains(owner) && !seen.contains($0.track.id) }.map(\.id)
            for id in obsolete {
                guard let i = index(id) else { continue }
                catalog.jobs[i].owners.remove(owner)
                if catalog.jobs[i].owners.isEmpty { await cancel(id) }
            }
        }
        // Attach every owner before restarting shared jobs, so the scheduler
        // always sees the complete collection request.
        await resumeJobs(resumableIDs, allowsMetered: allowsMetered, restartingActive: true)
        publish()
        do { try await persist(); errorMessage = nil; schedule(); return true }
        catch { errorMessage = HapticL10n.string( "无法保存下载任务"); return false }
    }

    /// Tests inject their own resolver and do not touch provider accounts.
    private let usesProductionResolver: Bool

    func pause(_ id: UUID) async {
        await pauseJobs([id])
    }

    func pauseAll() async { await pauseJobs(Set(pendingJobs.map(\.id))) }

    func pauseCollection(_ owner: String) async {
        await pauseJobs(Set(pendingJobs.filter { $0.owners.contains(owner) }.map(\.id)))
    }

    private func pauseJobs(_ ids: Set<UUID>) async {
        var paused: [(job: DownloadJob, stamp: UUID)] = []
        for i in catalog.jobs.indices where ids.contains(catalog.jobs[i].id) {
            let job = catalog.jobs[i]
            guard [.queued, .resolving, .downloading, .waitingNetwork].contains(job.status) else { continue }
            let stamp = UUID()
            paused.append((job, stamp))
            cancelNetworkRetry(job.id)
            workers.removeValue(forKey: job.id)?.task.cancel()
            catalog.jobs[i].status = .paused
            catalog.jobs[i].attempt = stamp
        }
        guard !paused.isEmpty else { return }
        batchOperations += 1
        defer { batchOperations -= 1; schedule() }
        publish()
        try? await persist()
        for (job, stamp) in paused {
            guard let token = job.token else { continue }
            let data = await transport.pause(token: token)
            await store.releaseDownloadReservation(token: token)
            if let i = index(job.id), catalog.jobs[i].attempt == stamp, catalog.jobs[i].status == .paused {
                if let data { try? await persistence.saveResumeData(data, jobID: job.id) }
            }
        }
    }

    func resume(_ id: UUID, allowsMetered: Bool? = nil) async {
        await resumeJobs([id], allowsMetered: allowsMetered, authorizeCurrentCache: true)
    }

    func resumeAll(failedOnly: Bool = false, allowsMetered: Bool? = nil) async {
        let jobs = pendingJobs.filter { !failedOnly || [.failed, .unavailable].contains($0.status) }
        await resumeJobs(Set(jobs.map(\.id)), allowsMetered: allowsMetered, authorizeCurrentCache: true)
    }

    func resumeCollection(_ owner: String, allowsMetered: Bool? = nil) async {
        await resumeJobs(Set(pendingJobs.filter { $0.owners.contains(owner) }.map(\.id)),
                         allowsMetered: allowsMetered, authorizeCurrentCache: true)
    }

    private func resumeJobs(_ ids: Set<UUID>, allowsMetered: Bool? = nil, restartingActive: Bool = false,
                            authorizeCurrentCache: Bool = false) async {
        var resumed: [DownloadJob] = []
        for i in catalog.jobs.indices where ids.contains(catalog.jobs[i].id) {
            let job = catalog.jobs[i]
            guard job.status.canResume || (restartingActive && [.queued, .resolving, .downloading].contains(job.status)) else { continue }
            if authorizeCurrentCache, usesProductionResolver, job.pin == nil {
                let authority = CachePromotionAuthority.current(for: job.track)
                if job.usesCachePresentation {
                    if job.cacheAccountScope == nil { catalog.jobs[i].cacheAccountScope = authority?.scope }
                    if catalog.jobs[i].cacheAccountScope == authority?.scope, authority != nil {
                        catalog.jobs[i].cacheRequestedAt = .now
                    }
                } else {
                    cachePromotionAuthorities[job.id] = authority
                }
            }
            // A job waiting for the network keeps its session task and its bytes;
            // changing its network policy in either direction must rebuild the
            // task, because the request and resume data carry the old limits.
            let policy = allowsMetered ?? job.allowsMetered
            if job.status == .waitingNetwork, job.attempt != nil, policy == job.liveTransferAllowsMetered {
                continue
            }
            resumed.append(job)
            cancelNetworkRetry(job.id)
            workers.removeValue(forKey: job.id)?.task.cancel()
            if job.status == .cancelled { catalog.jobs[i].resetTransferState() }
            catalog.jobs[i].attempt = nil
            catalog.jobs[i].status = .queued
            catalog.jobs[i].errorMessage = nil
            catalog.jobs[i].retries = 0
            if let allowsMetered { catalog.jobs[i].allowsMetered = allowsMetered }
            if catalog.jobs[i].owners.isEmpty { catalog.jobs[i].owners.insert("single:\(job.track.id)") }
            if let token = job.token { transport.cancel(token: token) }
        }
        guard !resumed.isEmpty else { return }
        batchOperations += 1
        defer { batchOperations -= 1; schedule() }
        publish()
        try? await persist()
        for job in resumed {
            if let token = job.token { await store.releaseDownloadReservation(token: token) }
            // Resume blobs contain the previous request's network restrictions.
            if (allowsMetered ?? job.allowsMetered) != job.liveTransferAllowsMetered {
                try? await persistence.saveResumeData(nil, jobID: job.id)
            }
        }
    }

    func cancel(_ id: UUID) async {
        await cancelJobs([id])
    }

    func cancelAll() async {
        await cancelJobs(Set(pendingJobs.map(\.id)))
    }

    func cancelCollection(_ owner: String) async {
        await cancelJobs(Set(pendingJobs.filter { $0.owners.contains(owner) }.map(\.id)), owner: owner)
    }

    @discardableResult
    private func cancelJobs(_ ids: Set<UUID>, owner: String? = nil, deletingTracks: Set<Int> = []) async -> Bool {
        var cancelled: [DownloadJob] = []
        var changed = false
        // Invalidate every selected attempt before yielding so completion and
        // retry callbacks cannot advance the queue while it is being cancelled.
        for i in catalog.jobs.indices where ids.contains(catalog.jobs[i].id) {
            let job = catalog.jobs[i]
            if let owner {
                guard catalog.jobs[i].owners.remove(owner) != nil else { continue }
                changed = true
                if !catalog.jobs[i].owners.isEmpty { continue }
            }
            changed = true
            cancelled.append(job)
            #if os(iOS)
            if job.status != .complete && job.status != .cancelled { DownloadCapsuleCenter.shared.cancelled(job.id) }
            #endif
            cancelNetworkRetry(job.id)
            workers.removeValue(forKey: job.id)?.task.cancel()
            displayWorkers.removeValue(forKey: job.id)?.task.cancel()
            catalog.jobs[i].resetTransferState()
            catalog.jobs[i].status = .cancelled
            catalog.jobs[i].owners = []
            if let token = job.token { transport.cancel(token: token) }
        }
        guard changed || !deletingTracks.isEmpty else { return true }
        batchOperations += 1
        defer { batchOperations -= 1; schedule() }
        let cancelledIDs = Set(cancelled.map(\.id))
        catalog.jobs.removeAll { cancelledIDs.contains($0.id) }
        progress.values = progress.values.filter { !cancelledIDs.contains($0.key) }
        if !deletingTracks.isEmpty { offlineTracks.removeAll { deletingTracks.contains($0.id) } }
        publish()
        try? await persist()
        for job in cancelled {
            if let token = job.token { await store.releaseDownloadReservation(token: token) }
            if deletingTracks.isEmpty, !job.isPlaybackCache {
                if let assetID = job.assetID { try? await store.removeRetention(id: assetID, owner: job.retentionOwner) }
                if job.status != .complete, let descriptor = job.descriptor { try? await store.remove(id: descriptor.identity.id) }
            }
            try? await persistence.saveResumeData(nil, jobID: job.id)
        }
        var succeeded = true
        if !deletingTracks.isEmpty {
            do { try await store.removeDownloads(trackIDs: deletingTracks, accountScope: scope) }
            catch { succeeded = false }
        }
        if !cancelled.isEmpty || !deletingTracks.isEmpty { await refreshLibrary() }
        await pruneCollections()
        return succeeded
    }

    /// A saved collection must not outlive its content: once none of its songs
    /// has a job of its own or audio on disk, its page would only ever be empty.
    private func pruneCollections() async {
        let owners = Set(catalog.jobs.flatMap(\.owners))
        let stale = Set(catalog.collections.filter {
            !owners.contains($0.id) && !$0.tracks.contains { downloadedTrackIDs.contains($0.id) }
        }.map(\.id))
        guard !stale.isEmpty else { return }
        catalog.collections.removeAll { stale.contains($0.id) }
        publish()
        try? await persist()
    }

    func removeDownloads(trackID: Int) async {
        await cancelJobs(Set(jobs.filter { !$0.usesCachePresentation && $0.track.id == trackID && !$0.owners.isEmpty }.map(\.id)))
    }

    func deleteLocalAudio(trackID: Int) async {
        await deleteLocalAudio(trackIDs: [trackID])
    }

    @discardableResult
    func deleteLocalAudio(trackIDs: Set<Int>) async -> Bool {
        guard !trackIDs.isEmpty else { return true }
        let ids = Set(jobs.filter { !$0.usesCachePresentation && trackIDs.contains($0.track.id) && !$0.owners.isEmpty }.map(\.id))
        return await cancelJobs(ids, deletingTracks: trackIDs)
    }

    func setNetwork(_ value: DownloadNetworkState) {
        network = value
        let metered = value.connected && (value.expensive || value.constrained)
        // Transfers approved for cellular after their Wi-Fi-only request started
        // would stall here; rebuild them with the approved policy.
        let widened = Set(catalog.jobs.filter {
            metered && !$0.owners.isEmpty && $0.attempt != nil
                && [.downloading, .waitingNetwork].contains($0.status) && $0.allowsMetered && !$0.liveTransferAllowsMetered
        }.map(\.id))
        if !widened.isEmpty { Task { await resumeJobs(widened, restartingActive: true) } }
        for i in catalog.jobs.indices where !catalog.jobs[i].owners.isEmpty {
            if !value.permits(catalog.jobs[i]) { cancelNetworkRetry(catalog.jobs[i].id) }
            if !value.permits(catalog.jobs[i]), catalog.jobs[i].status == .resolving {
                workers.removeValue(forKey: catalog.jobs[i].id)?.task.cancel()
                catalog.jobs[i].attempt = nil
                catalog.jobs[i].status = .waitingNetwork
            }
            if !value.permits(catalog.jobs[i]), [.queued, .downloading].contains(catalog.jobs[i].status),
               !(catalog.jobs[i].isPlaybackCache && catalog.jobs[i].status == .queued) {
                catalog.jobs[i].status = .waitingNetwork
            } else if value.permits(catalog.jobs[i]), catalog.jobs[i].status == .waitingNetwork,
                      networkRetryTasks[catalog.jobs[i].id] == nil {
                catalog.jobs[i].status = catalog.jobs[i].attempt == nil ? .queued : .downloading
            }
        }
        publish()
        if value.isKnown, !value.connected { Task { await refreshCachedTracks() } }
        if isReady { Task { try? await persist() } }
        if isReady {
            for job in catalog.jobs where job.status == .complete && job.metadataPending { fetchMetadata(job) }
        }
        schedule()
    }

    func shutdown() {
        isReady = false
        networkRetryTasks.values.forEach { $0.cancel() }
        networkRetryTasks.removeAll()
        eventTask?.cancel()
        workers.values.forEach { $0.task.cancel() }
        displayWorkers.values.forEach { $0.task.cancel() }
        monitor?.cancel()
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
    }

    func preparationExpired(jobID: UUID, attempt: UUID) {
        guard let i = index(jobID), [.resolving, .downloading].contains(catalog.jobs[i].status),
              catalog.jobs[i].attempt == attempt, workers[jobID]?.attempt == attempt else { return }
        preparationSuspended = true
        let token = catalog.jobs[i].token
        workers.removeValue(forKey: jobID)?.task.cancel()
        catalog.jobs[i].attempt = nil
        catalog.jobs[i].status = network.permits(catalog.jobs[i]) ? .queued : .waitingNetwork
        publish()
        Task {
            if let token { await store.releaseDownloadReservation(token: token) }
            try? await persist()
        }
    }

    func resumeAfterForeground() {
        preparationSuspended = false
        if !isReady { Task { await start() }; return }
        setNetwork(network)
    }

    private func schedule() {
        guard isReady, batchOperations == 0, !preparationSuspended else { return }
        var running = catalog.jobs.filter { ($0.status.isWorking || ($0.status == .waitingNetwork && $0.attempt != nil && network.permits($0))) }.count
        let limit = network.expensive ? 1 : 2
        var changed = false
        for i in catalog.jobs.indices where running < limit {
            let job = catalog.jobs[i]
            guard !job.owners.isEmpty,
                  job.status == .queued else { continue }
            // Cached audio can be promoted even without a connection.
            catalog.jobs[i].status = .resolving
            let attempt = UUID()
            catalog.jobs[i].attempt = attempt
            let scheduled = catalog.jobs[i]
            running += 1
            changed = true
            workers[job.id] = (attempt, Task { await self.prepare(scheduled) })
        }
        if changed { publish() }
    }

    private func prepare(_ job: DownloadJob) async {
        defer {
            if workers[job.id]?.attempt == job.attempt { workers[job.id] = nil; schedule() }
        }
        guard let token = job.token else { return }
        #if os(iOS)
        let activity = DownloadPreparationActivity { [weak self] in
            if let attempt = job.attempt { self?.preparationExpired(jobID: job.id, attempt: attempt) }
        }
        defer { activity.end() }
        #endif
        guard current(job) else { return }
        do {
            try await persist()
            if job.isManualSavedCache {
                try await prepareManualSavedCache(job, token: token)
                return
            }
            if job.isPlaybackCache {
                try await preparePlaybackCache(job, token: token)
                return
            }
            try await metadata.save(track: job.track, scope: scope)
            let automaticHighest = usesProductionResolver && job.pin == nil
                && job.quality == OfficialDownload.automaticHighestQuality
            let initialQuality: String
            if automaticHighest {
                // At the absolute top no further network search can improve
                // quality. A currently playing matching track may also prove
                // its already-resolved tier for cache reuse.
                let player = PlayerService.shared
                if SettingsManager.shared.alwaysHighestAudioQuality, player.isPlaying, player.currentTrack?.id == job.track.id,
                   let served = player.servedQuality, AudioQuality(rawValue: served) != nil {
                    initialQuality = served
                } else {
                    initialQuality = AudioQuality.jymaster.rawValue
                }
            } else {
                initialQuality = job.quality
            }
            if let local = try await store.reusableDescriptor(accountScope: scope, trackID: job.track.id, quality: initialQuality,
                                                              retainingFor: job.retentionOwner, exactQuality: usesProductionResolver) {
                guard current(job) else {
                    try? await store.removeRetention(id: local.identity.id, owner: job.retentionOwner)
                    return
                }
                await complete(job: job, descriptor: local)
                return
            }
            if try await tryPromotingPlaybackCache(for: job, quality: initialQuality, token: token) { return }
            guard current(job), let i = index(job.id) else { return }
            guard network.permits(catalog.jobs[i]) else {
                catalog.jobs[i].status = .waitingNetwork
                catalog.jobs[i].attempt = nil
                publish()
                try await persist()
                return
            }
            let resource: OfflineAudioResource
            if let pin = job.pin, usesProductionResolver {
                resource = try await CustomSourceDownload.resource(track: job.track, pin: pin, accountScope: scope)
            } else {
                resource = try await resolver(job.track, job.quality, scope)
            }
            guard current(job), let i = index(job.id) else { return }
            guard network.permits(catalog.jobs[i]) else {
                catalog.jobs[i].status = .waitingNetwork
                catalog.jobs[i].attempt = nil
                publish()
                try await persist()
                return
            }
            let resolvedQuality = automaticHighest ? resource.descriptor.identity.quality : job.quality
            if let local = try await store.reusableDescriptor(accountScope: scope, trackID: job.track.id,
                                                               quality: resolvedQuality, retainingFor: job.retentionOwner, exactQuality: usesProductionResolver) {
                guard current(job) else {
                    try? await store.removeRetention(id: local.identity.id, owner: job.retentionOwner)
                    return
                }
                await complete(job: job, descriptor: local)
                return
            }
            if resolvedQuality != initialQuality,
               try await tryPromotingPlaybackCache(for: job, quality: resolvedQuality, token: token) { return }
            guard !usesProductionResolver || job.pin != nil || automaticHighest
                    || resource.descriptor.identity.quality == job.quality else {
                throw OfflineAudioError.unavailable
            }
            try await startTransfer(job, token: token, resource: resource)
        } catch {
            await fail(job: job, error: error)
        }
    }

    private enum PlaybackCacheSessionFailure: LocalizedError {
        case accountChanged
        var errorDescription: String? {
            HapticL10n.string( "请登录发起缓存的原音乐账号，再点重试")
        }
    }

    private func checkedCacheScope(for job: DownloadJob) throws -> String {
        guard let scope = job.cacheAccountScope,
              CachePromotionAuthority.current(for: job.track)?.scope == scope else {
            throw PlaybackCacheSessionFailure.accountChanged
        }
        return scope
    }

    enum ManualFileExportFailure: LocalizedError {
        case permissionNotProven
        var errorDescription: String? {
            HapticL10n.string( "这首歌的播放缓存没有可核验的文件导出授权，未存入 Coda/下载。")
        }
    }

    private func prepareManualSavedCache(_ job: DownloadJob, token: String) async throws {
        guard job.manualFileExportRequested == true else { throw ManualFileExportFailure.permissionNotProven }
        let scope = try checkedCacheScope(for: job)
        guard current(job), let i = index(job.id) else { return }
        guard network.permits(catalog.jobs[i]) else {
            catalog.jobs[i].status = .waitingNetwork
            catalog.jobs[i].attempt = nil
            publish(); try await persist()
            return
        }
        // Only provider-approved portable files reach Documents. A playback
        // address (even complete) is never sufficient authority to export it.
        let issued = try await OfficialDownload.resource(track: job.track, quality: job.quality, accountScope: scope)
        guard current(job), let i = index(job.id), try checkedCacheScope(for: job) == scope else { return }
        let original = issued.descriptor.identity
        let identity = OfflineAudioIdentity(accountScope: scope, trackID: original.trackID,
            source: OfflineAudioIdentity.manualSavedSource, quality: original.quality,
            format: original.format, contentMD5: original.contentMD5)
        let descriptor = OfflineAudioDescriptor(identity: identity, byteCount: issued.descriptor.byteCount,
            duration: issued.descriptor.duration)
        if let existing = try await store.acquireManualCache(assetID: identity.id, trackID: identity.trackID,
                                                           accountScope: scope, quality: identity.quality) {
            try? await store.release(existing)
            if current(job), try checkedCacheScope(for: job) == scope {
                try await completeManualSavedCache(job, descriptor: descriptor)
            }
            return
        }
        guard current(job), let i = index(job.id), try checkedCacheScope(for: job) == scope else { return }
        guard network.permits(catalog.jobs[i]) else {
            catalog.jobs[i].status = .waitingNetwork
            catalog.jobs[i].attempt = nil
            publish(); try await persist()
            return
        }
        try await metadata.save(track: job.track, scope: scope)
        try await startTransfer(job, token: token, resource: .init(descriptor: descriptor, url: issued.url))
    }

    private func preparePlaybackCache(_ job: DownloadJob, token: String) async throws {
        let accountScope = try checkedCacheScope(for: job)
        let automaticHighest = job.quality == OfficialDownload.automaticHighestQuality
        // A previous stream can prove an exact user-selected fixed tier, but
        // not today's highest authorized playback tier. Resolve that first.
        if !automaticHighest,
           try await ManualPlaybackCache.isComplete(track: job.track, quality: job.quality, accountScope: accountScope) {
            try await completePlaybackCache(job, quality: job.quality, descriptor: nil)
            return
        }
        guard current(job), let i = index(job.id) else { return }
        guard network.permits(catalog.jobs[i]) else {
            catalog.jobs[i].status = .waitingNetwork
            catalog.jobs[i].attempt = nil
            publish(); try await persist()
            return
        }
        _ = try checkedCacheScope(for: job)
        let resource = try await ManualPlaybackCache.resource(track: job.track, quality: job.quality, accountScope: accountScope)
        guard current(job), let i = index(job.id) else { return }
        _ = try checkedCacheScope(for: job)
        let tier = resource.descriptor.identity.quality
        guard automaticHighest || tier == job.quality else { throw OfflineAudioError.unavailable }
        if try await ManualPlaybackCache.isComplete(track: job.track, quality: tier, accountScope: accountScope) {
            try await completePlaybackCache(job, quality: tier, descriptor: nil)
            return
        }
        // A deliberate request can reuse a prior complete matching stream
        // only after this request establishes the authorized tier and digest.
        // Verify again as it is copied into the dedicated private library.
        if let (entry, lease) = try await AudioCache.shared.acquirePromotion(trackID: job.track.id, quality: tier,
                                                                              accountScope: accountScope) {
            defer { Task { try? await AudioCache.shared.release(lease) } }
            do {
                try await ManualPlaybackCache.commit(input: entry.fileURL, descriptor: resource.descriptor,
                    accountScope: accountScope, store: store, requestedAt: job.cacheRequestedAt ?? job.createdAt,
                    isCurrent: { [weak self] in self?.current(job) == true })
                try await completePlaybackCache(job, quality: tier, descriptor: resource.descriptor)
                return
            } catch let error as OfflineAudioError where [.invalidAudio, .incomplete, .checksumMismatch].contains(error) {
                // Changed or incompatible representation: use the freshly
                // authorized stream instead, never preserve unproven bytes.
            }
        }
        guard current(job), let i = index(job.id) else { return }
        guard network.permits(catalog.jobs[i]) else {
            catalog.jobs[i].status = .waitingNetwork
            catalog.jobs[i].attempt = nil
            publish(); try await persist()
            return
        }
        try await startTransfer(job, token: token, resource: resource)
    }

    // Manual playback-cache commits validate a distinct local copy before
    // renaming it into the private library. Keep that footprint reserved
    // alongside all other active transfers until commit or cancellation.
    private static func transferReservationBytes(for job: DownloadJob, expected: Int64, received: Int64) -> Int64 {
        let validatedBytes = max(0, expected)
        let remaining = validatedBytes - max(0, min(received, validatedBytes))
        // Manual descriptors are validated and capped at 2 GB.
        return remaining + (job.isPlaybackCache ? validatedBytes : 0)
    }

    private func startTransfer(_ job: DownloadJob, token: String, resource: OfflineAudioResource) async throws {
            guard current(job) else { return }
            var resumeData = await persistence.resumeData(jobID: job.id)
            guard current(job), let i = index(job.id) else { return }
            let received = catalog.jobs[i].receivedBytes
            // Resume data embeds the old URL. A CDN switch starts over, so
            // discard it before reserving disk space for the full transfer.
            if resumeData != nil, catalog.jobs[i].descriptor != resource.descriptor
                || received < 0 || received > resource.descriptor.byteCount
                || NeteaseCDNHost.preferred(for: resource.url) != resource.url {
                resumeData = nil
                try await persistence.saveResumeData(nil, jobID: job.id)
            }
            guard current(job), let i = index(job.id) else { return }
            if resumeData == nil {
                catalog.jobs[i].receivedBytes = 0
                progress.values[job.id] = nil
            }
            // Valid resume bytes already occupy disk space; reserve only what
            // is still missing, alongside the other active transfers.
            let remainingBytes = Self.transferReservationBytes(for: job, expected: resource.descriptor.byteCount,
                                                               received: catalog.jobs[i].receivedBytes)
            try await store.reserveDownload(token: token, bytes: remainingBytes)
            guard current(job), let i = index(job.id) else { await store.releaseDownloadReservation(token: token); return }
            catalog.jobs[i].descriptor = resource.descriptor
            catalog.jobs[i].expectedBytes = resource.descriptor.byteCount
            catalog.jobs[i].status = .downloading
            catalog.jobs[i].transferAllowsMetered = catalog.jobs[i].allowsMetered
            publish()
            try await persist()
            guard current(job), let i = index(job.id) else { await store.releaseDownloadReservation(token: token); return }
            if job.usesCachePresentation { _ = try checkedCacheScope(for: job) }
            transport.start(resource: resource, token: token, allowsMetered: catalog.jobs[i].liveTransferAllowsMetered, resumeData: resumeData)
            #if os(iOS)
            DownloadCapsuleCenter.shared.started(job.id, playbackCache: job.usesCachePresentation)
            #endif
            if !job.usesCachePresentation { fetchMetadata(job) }
    }

    private func handle(_ event: DownloadTransportEvent) async {
        switch event {
        case let .progress(token, received, expected):
            guard let i = index(token: token) else { return }
            progress.values[catalog.jobs[i].id] = .init(received: received, expected: expected)
            #if os(iOS)
            if #available(iOS 16.2, *) {
                MusicLiveStatus.shared.progressed(catalog.jobs[i].id, received: received, expected: expected)
            }
            #endif
            catalog.jobs[i].receivedBytes = received
            if catalog.jobs[i].status == .waitingNetwork, network.permits(catalog.jobs[i]) {
                catalog.jobs[i].status = .downloading; publish()
            }
            // Only this track's ring, so a transfer cannot redraw the whole list.
            trackStates[catalog.jobs[i].track.id]?.state?.progress.apply(progress.fraction(for: catalog.jobs[i]))
            let total = max(expected, catalog.jobs[i].descriptor?.byteCount ?? catalog.jobs[i].expectedBytes)
            let job = catalog.jobs[i]
            let remaining = job.isPlaybackCache
                ? Self.transferReservationBytes(for: job, expected: job.descriptor?.byteCount ?? job.expectedBytes, received: received)
                : max(0, total - received)
            await store.updateDownloadReservation(token: token, remainingBytes: remaining)
        case let .waiting(token):
            guard let i = index(token: token), [.downloading, .waitingNetwork].contains(catalog.jobs[i].status) else { return }
            catalog.jobs[i].status = .waitingNetwork
            publish()
            try? await persist()
        case let .finished(receipt):
            guard let i = index(token: receipt.token),
                  !catalog.jobs[i].owners.isEmpty, let descriptor = catalog.jobs[i].descriptor else {
                transport.acknowledge(receipt)
                return
            }
            let job = catalog.jobs[i]
            if job.status == .complete { transport.acknowledge(receipt); return }
            // Custom sources label audio inconsistently; the full decode decides.
            let acceptsType = descriptor.identity.source == CustomSourceDownload.source
                || descriptor.identity.format.accepts(mimeType: receipt.mimeType)
            guard [200, 206].contains(receipt.statusCode), acceptsType else {
                transport.acknowledge(receipt)
                if [401, 403, 404, 416].contains(receipt.statusCode), job.retries < 1 {
                    try? await persistence.saveResumeData(nil, jobID: job.id)
                    guard current(job), let i = index(job.id) else { return }
                    catalog.jobs[i].retries += 1
                    catalog.jobs[i].attempt = nil
                    catalog.jobs[i].status = .queued
                    await store.releaseDownloadReservation(token: receipt.token)
                    publish(); try? await persist(); schedule()
                } else {
                    await fail(job: job, error: RejectedResponse(statusCode: receipt.statusCode, mimeType: receipt.mimeType))
                }
                return
            }
            catalog.jobs[i].status = .verifying
            catalog.jobs[i].receivedBytes = descriptor.byteCount
            catalog.jobs[i].expectedBytes = descriptor.byteCount
            progress.values[job.id] = .init(received: descriptor.byteCount, expected: descriptor.byteCount)
            publish()
            try? await persist()
            guard current(job) else { transport.acknowledge(receipt); return }
            do {
                let name = [job.track.artistNames, job.track.name].filter { !$0.isEmpty }.joined(separator: " - ")
                let input = transport.inbox.appendingPathComponent(receipt.fileName)
                if job.isManualSavedCache {
                    let scope = try checkedCacheScope(for: job)
                    guard descriptor.identity.accountScope == scope,
                          descriptor.identity.source == OfflineAudioIdentity.manualSavedSource else {
                        throw PlaybackCacheSessionFailure.accountChanged
                    }
                    try await store.importDownload(at: input, descriptor: descriptor, displayName: name)
                    if current(job), (try? checkedCacheScope(for: job)) == scope {
                        try await completeManualSavedCache(job, descriptor: descriptor)
                    } else {
                        try? await store.remove(id: descriptor.identity.id)
                    }
                } else if job.isPlaybackCache {
                    let accountScope = try checkedCacheScope(for: job)
                    try await ManualPlaybackCache.commit(input: input, descriptor: descriptor, accountScope: accountScope,
                        store: store, reservationToken: receipt.token,
                        requestedAt: job.cacheRequestedAt ?? job.createdAt,
                        isCurrent: { [weak self] in
                            guard let self, self.current(job) else { return false }
                            return (try? self.checkedCacheScope(for: job)) == accountScope
                        })
                    try await completePlaybackCache(job, quality: descriptor.identity.quality, descriptor: descriptor)
                } else {
                    try await store.importDownload(at: input, descriptor: descriptor, displayName: name)
                    if current(job) { await complete(job: job, descriptor: descriptor) }
                    else { try? await store.remove(id: descriptor.identity.id) }
                }
            } catch { await fail(job: job, error: error) }
            transport.acknowledge(receipt)
            await store.releaseDownloadReservation(token: receipt.token)
        case let .failed(token, domain, code, resumeData):
            guard let i = index(token: token), ![.complete, .paused, .cancelled].contains(catalog.jobs[i].status) else { return }
            let job = catalog.jobs[i]
            transport.cancel(token: token)
            await store.releaseDownloadReservation(token: token)
            guard current(job) else { return }
            if let resumeData { try? await persistence.saveResumeData(resumeData, jobID: job.id) }
            guard current(job) else { return }
            if ConnectivityFailure.matches(NSError(domain: domain, code: code)) {
                await fail(job: job, error: NSError(domain: domain, code: code))
            } else {
                let hadResumeData = await persistence.resumeData(jobID: job.id) != nil
                guard current(job) else { return }
                if hadResumeData, job.retries < 1 {
                    try? await persistence.saveResumeData(nil, jobID: job.id)
                    guard current(job), let i = index(job.id) else { return }
                    catalog.jobs[i].retries += 1
                    catalog.jobs[i].attempt = nil
                    catalog.jobs[i].status = .queued
                    publish(); try? await persist(); schedule()
                } else { await fail(job: job, error: NSError(domain: domain, code: code)) }
            }
        case .backgroundEventsFinished:
            // Register the next small batch with the system before handing
            // execution back to iOS; metadata work does not delay this handoff.
            let preparing = Array(workers.values)
            for worker in preparing { await worker.task.value }
            try? await persist()
            backgroundEventsDelivered = true
            finishBackgroundEventsIfPossible()
        }
    }

    private func tryPromotingPlaybackCache(for job: DownloadJob, quality: String, token: String) async throws -> Bool {
        do {
            return try await promotePlaybackCache(for: job, quality: quality, token: token)
        } catch let error as OfflineAudioError where [.invalidAudio, .incomplete, .checksumMismatch].contains(error) {
            // Damaged/unusable cache is not a saved download; the authorized
            // official resolver can still fetch a valid copy.
            resetPromotionIfCurrent(job)
            return false
        }
    }

    private func promotePlaybackCache(for job: DownloadJob, quality: String, token: String) async throws -> Bool {
        guard job.pin == nil, let authority = cachePromotionAuthorities[job.id],
              authority == CachePromotionAuthority.current(for: job.track),
              let (entry, lease) = try await AudioCache.shared.acquirePromotion(trackID: job.track.id,
                  quality: quality, accountScope: authority.scope) else { return false }
        // The cache stays untouched: copy to a disposable file, then run the
        // same decoder/duration validation and publication used for transfers.
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("hapticengine-promotion-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: staging)
            Task { try? await AudioCache.shared.release(lease) }
        }
        let promotionToken = "promotion-\(token)"
        try await store.reserveDownload(token: promotionToken, bytes: entry.metadata.byteCount)
        defer { Task { await store.releaseDownloadReservation(token: promotionToken) } }
        guard current(job), authority == CachePromotionAuthority.current(for: job.track) else { return false }
        let trackID = job.track.id, duration = job.track.duration, scope = self.scope
        let descriptor = try await Task.detached(priority: .utility) {
            try FileManager.default.copyItem(at: entry.fileURL, to: staging)
            let file = try FileHandle(forReadingFrom: staging)
            defer { try? file.close() }
            let header = try file.read(upToCount: 64) ?? Data()
            guard let format = CustomSourceDownload.format(header: header) else { throw OfflineAudioError.invalidAudio }
            var count = Int64(header.count)
            var digest = Insecure.MD5()
            digest.update(data: header)
            while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty {
                count += Int64(data.count)
                digest.update(data: data)
            }
            guard count == entry.metadata.byteCount else { throw OfflineAudioError.incomplete }
            let md5 = digest.finalize().map { String(format: "%02x", $0) }.joined()
            let identity = OfflineAudioIdentity(accountScope: scope, trackID: trackID,
                source: OfflineAudioIdentity.promotedCacheSource, quality: quality, format: format, contentMD5: md5)
            return OfflineAudioDescriptor(identity: identity, byteCount: count, duration: duration)
        }.value
        guard current(job), authority == CachePromotionAuthority.current(for: job.track),
              let i = index(job.id) else { return false }
        catalog.jobs[i].status = .verifying
        catalog.jobs[i].descriptor = descriptor
        publish()
        try await persist()
        let alreadyPublished = try await store.record(id: descriptor.identity.id)?.state == .complete
        guard current(job), authority == CachePromotionAuthority.current(for: job.track) else {
            resetPromotionIfCurrent(job)
            return false
        }
        let name = [job.track.artistNames, job.track.name].filter { !$0.isEmpty }.joined(separator: " - ")
        try await store.importDownload(at: staging, descriptor: descriptor, displayName: name)
        guard current(job), authority == CachePromotionAuthority.current(for: job.track) else {
            if !alreadyPublished { try? await store.remove(id: descriptor.identity.id) }
            resetPromotionIfCurrent(job)
            return false
        }
        await complete(job: job, descriptor: descriptor)
        return true
    }

    private func resetPromotionIfCurrent(_ job: DownloadJob) {
        guard current(job), let i = index(job.id), catalog.jobs[i].status == .verifying else { return }
        catalog.jobs[i].status = .resolving
        catalog.jobs[i].descriptor = nil
    }

    private func completeManualSavedCache(_ job: DownloadJob, descriptor: OfflineAudioDescriptor) async throws {
        guard current(job) else { return }
        let scope = try checkedCacheScope(for: job)
        try await store.retain(id: descriptor.identity.id, owner: job.retentionOwner)
        guard current(job), (try? checkedCacheScope(for: job)) == scope, let i = index(job.id) else {
            try? await store.removeRetention(id: descriptor.identity.id, owner: job.retentionOwner)
            return
        }
        catalog.jobs[i].descriptor = descriptor
        catalog.jobs[i].assetID = descriptor.identity.id
        catalog.jobs[i].cacheResolvedQuality = descriptor.identity.quality
        catalog.jobs[i].cacheCompletedAt = .now
        catalog.jobs[i].receivedBytes = descriptor.byteCount
        catalog.jobs[i].expectedBytes = descriptor.byteCount
        catalog.jobs[i].status = .complete
        catalog.jobs[i].errorMessage = nil
        cancelNetworkRetry(job.id)
        try await persist()
        publish()
        await refreshManualSavedCaches()
        try? await persistence.saveResumeData(nil, jobID: job.id)
        if let token = job.token { await store.releaseDownloadReservation(token: token) }
        #if os(iOS)
        if current(job) { DownloadCapsuleCenter.shared.completed(job.id, playbackCache: true) }
        #endif
        scheduleManualMetadata(trackID: job.track.id, scope: scope, savedFile: true, fresh: true)
    }

    private func completePlaybackCache(_ job: DownloadJob, quality: String,
                                       descriptor: OfflineAudioDescriptor?) async throws {
        guard current(job), let i = index(job.id) else { return }
        let scope = try checkedCacheScope(for: job)
        guard let entry = try await ManualPlaybackCache.library(for: scope).promotableEntry(trackID: job.track.id, quality: quality, accountScope: scope),
              current(job), let i = index(job.id), try checkedCacheScope(for: job) == scope else {
            throw ManualPlaybackCache.Failure.unavailable
        }
        catalog.jobs[i].cacheVerifiedFileName = entry.metadata.fileName
        catalog.jobs[i].cacheCompletedAt = .now
        catalog.jobs[i].cacheResolvedQuality = quality
        catalog.jobs[i].assetID = nil
        catalog.jobs[i].descriptor = descriptor
        catalog.jobs[i].status = .complete
        catalog.jobs[i].errorMessage = nil
        catalog.jobs[i].metadataPending = false
        if let descriptor {
            catalog.jobs[i].receivedBytes = descriptor.byteCount
            catalog.jobs[i].expectedBytes = descriptor.byteCount
        }
        cancelNetworkRetry(job.id)
        cacheRefreshID = UUID()
        try await persist()
        publish()
        await refreshManualSavedCaches()
        try? await persistence.saveResumeData(nil, jobID: job.id)
        if let token = job.token { await store.releaseDownloadReservation(token: token) }
        #if os(iOS)
        if current(job) { DownloadCapsuleCenter.shared.completed(job.id, playbackCache: true) }
        #endif
        scheduleManualMetadata(trackID: job.track.id, scope: scope, savedFile: false, fresh: true)
    }

    private func complete(job: DownloadJob, descriptor: OfflineAudioDescriptor) async {
        guard current(job) else { return }
        do {
            try await store.retain(id: descriptor.identity.id, owner: job.retentionOwner)
            guard current(job), let i = index(job.id) else {
                try? await store.removeRetention(id: descriptor.identity.id, owner: job.retentionOwner)
                return
            }
            catalog.jobs[i].assetID = descriptor.identity.id
            catalog.jobs[i].descriptor = descriptor
            catalog.jobs[i].receivedBytes = descriptor.byteCount
            catalog.jobs[i].expectedBytes = descriptor.byteCount
            catalog.jobs[i].status = .complete
            cachePromotionAuthorities[job.id] = nil
            #if os(iOS)
            Task { try? await metadata.exportSidecars(for: job.track, scope: scope, assetID: descriptor.identity.id, into: store) }
            #endif
            cancelNetworkRetry(job.id)
            catalog.jobs[i].errorMessage = nil
            publish()
            try await persist()
            guard current(job), let i = index(job.id) else { return }
            // Move only the overlapping collection/single-song intentions to
            // the new version after it is complete. Other collections keep
            // their existing download, and failed upgrades leave it intact.
            let oldIDs = catalog.jobs.filter {
                !$0.usesCachePresentation && $0.id != job.id && $0.track.id == job.track.id
                    && !$0.owners.isDisjoint(with: catalog.jobs[i].owners)
            }.map(\.id)
            for oldID in oldIDs {
                guard current(job), let oldIndex = index(oldID), let newIndex = index(job.id) else { break }
                catalog.jobs[oldIndex].owners.subtract(catalog.jobs[newIndex].owners)
                if catalog.jobs[oldIndex].owners.isEmpty { await cancel(oldID) }
            }
            guard current(job) else { return }
            try await persist()
            try? await persistence.saveResumeData(nil, jobID: job.id)
            if let token = job.token { await store.releaseDownloadReservation(token: token) }
            await mergeLibraryEntry(trackID: job.track.id)
            guard current(job), let i = index(job.id) else { return }
            #if os(iOS)
            DownloadCapsuleCenter.shared.completed(job.id)
            #endif
            fetchMetadata(catalog.jobs[i])
            if workers[job.id]?.attempt == job.attempt { workers[job.id] = nil }
            schedule()
        } catch { await fail(job: job, error: error) }
    }

    private func fail(job: DownloadJob, error: Error) async {
        guard current(job) else { return }
        if let token = job.token { await store.releaseDownloadReservation(token: token) }
        guard current(job), let i = index(job.id) else { return }
        let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]
        let retries = networkRetries[job.id, default: 0]
        let waitsForNetwork = ConnectivityFailure.matches(error)
            && (!network.permits(catalog.jobs[i]) || retries < delays.count)
        catalog.jobs[i].status = waitsForNetwork ? .waitingNetwork : ((error as? OfflineAudioError) == .unavailable ? .unavailable : .failed)
        catalog.jobs[i].errorMessage = waitsForNetwork ? nil : Self.message(for: error, usesCustomSource: job.pin != nil)
        #if os(iOS)
        if !waitsForNetwork {
            let unavailable = (error as? OfflineAudioError) == .unavailable
            DownloadCapsuleCenter.shared.failed(job.id, playbackCache: job.usesCachePresentation,
                                                reason: unavailable ? "当前音源不可下载" : "传输失败，可重试")
        }
        #endif
        catalog.jobs[i].attempt = nil
        if workers[job.id]?.attempt == job.attempt { workers[job.id] = nil }
        if waitsForNetwork, network.permits(catalog.jobs[i]) {
            networkRetries[job.id] = retries + 1
            networkRetryTasks[job.id] = Task { [weak self, retrySleep] in
                do { try await retrySleep(delays[retries]) } catch { return }
                guard let self, !Task.isCancelled, self.isReady,
                      let i = self.index(job.id),
                      !self.catalog.jobs[i].owners.isEmpty,
                      self.catalog.jobs[i].status == .waitingNetwork, self.catalog.jobs[i].attempt == nil else { return }
                self.networkRetryTasks[job.id] = nil
                guard self.network.permits(self.catalog.jobs[i]) else { return }
                self.catalog.jobs[i].status = .queued
                self.publish()
                try? await self.persist()
                self.schedule()
            }
        }
        publish()
        try? await persist()
        schedule()
    }

    private func cancelNetworkRetry(_ id: UUID) {
        networkRetryTasks.removeValue(forKey: id)?.cancel()
        networkRetries[id] = nil
    }

    /// The source answered the transfer with something other than audio.
    struct RejectedResponse: Error, Equatable {
        let statusCode: Int
        let mimeType: String?
    }

    /// Failures that do not explain themselves carry the underlying code, so
    /// a failure seen on a device can be traced without its logs.
    static func updatedOfficialFailureMessage(_ message: String) -> String {
        if (message.contains("OfficialDownload") && message.contains("Failure"))
            || message.hasPrefix("下载失败，请检查网络或自定义音源后重试（错误：") {
            // Older versions stored only formatted text, so do not guess the
            // original platform answer or start a new request automatically.
            return HapticL10n.string( "上次未能完成下载，请点重试重新检查官方可下载性")
        }
        return message
    }

    static func message(for error: Error, usesCustomSource: Bool = false) -> String {
        if let failure = error as? PlaybackCacheSessionFailure { return failure.localizedDescription }
        if let failure = error as? ManualPlaybackCache.Failure { return failure.localizedDescription }
        if let failure = error as? ManualFileExportFailure { return failure.localizedDescription }
        if let failure = error as? OfficialDownload.Failure {
            return failure.errorDescription ?? HapticL10n.string( "未能获取官方下载，请稍后重试")
        }
        if !usesCustomSource, let providerError = error as? NeteaseAPIError {
            switch providerError {
            case .http(let status):
                let reason = httpReason(status) ?? HapticL10n.string( "网易云服务器暂时无法处理下载请求，请稍后重试")
                return (100...599).contains(status)
                    ? withCode(reason, "HTTP \(status)") : reason
            case .needLogin:
                return HapticL10n.string( "请先重新登录网易云音乐，再重试官方下载")
            case .business(let code, _):
                let reason = HapticL10n.string( "网易云暂未返回可保存的下载文件，请稍后重试")
                return (-9999...9999).contains(code) ? withCode(reason, String(code)) : reason
            case .decoding:
                return HapticL10n.string( "未能识别网易云的下载响应，请稍后重试")
            }
        }
        if let offline = error as? OfflineAudioError {
            switch offline {
            case .unavailable: return HapticL10n.string( "此歌曲或所选音质暂不可下载")
            case .insufficientSpace: return HapticL10n.string( "存储空间不足，请释放空间后重试")
            case .busy: return HapticL10n.string( "歌曲正在使用中，请稍后重试")
            case .checksumMismatch, .invalidAudio, .incomplete, .invalidResponse, .changedResource:
                return withCode(HapticL10n.string( "音频校验失败，请重试"), errorCode(error))
            default: return withCode(HapticL10n.string( "无法保存音频，请重试"), errorCode(error))
            }
        }
        if let rejected = error as? RejectedResponse {
            if let reason = httpReason(rejected.statusCode, usesCustomSource: usesCustomSource) {
                return withCode(HapticL10n.string( "音源拒绝了下载请求：\(reason)"), errorCode(rejected))
            }
            return withCode(HapticL10n.string( "音源拒绝了下载请求，请重试"), errorCode(rejected))
        }
        if usesCustomSource {
            if let failure = error as? CustomSourceDownload.Failure { return failure.localizedDescription }
            if let miss = error as? UnblockMiss { return miss.localizedDescription }
            if error is CustomUnblockSource.Failure || error is UnblockResolver.TimeoutError {
                return HapticL10n.string( "自定义音源未能提供此歌曲：\(error.localizedDescription)")
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain,
           nsError.code == NSURLErrorCannotFindHost || nsError.code == NSURLErrorDNSLookupFailed {
            return withCode(HapticL10n.string( "无法解析音源地址，请检查网络后重试"), errorCode(error))
        }
        if let reason = urlReason(nsError, usesCustomSource: usesCustomSource) {
            return withCode(HapticL10n.string( "下载失败：\(reason)"), errorCode(error))
        }
        return withCode(usesCustomSource
            ? HapticL10n.string( "下载失败，请检查网络或所选自定义音源后重试")
            : HapticL10n.string( "暂未能完成下载，请稍后重试"), errorCode(error))
    }

    /// What a URL loading failure means to the user; the code still follows it.
    static func urlReason(_ error: NSError, usesCustomSource: Bool = false) -> String? {
        guard error.domain == NSURLErrorDomain else { return nil }
        switch error.code {
        case NSURLErrorTimedOut: return HapticL10n.string( "连接音源超时，请稍后重试")
        case NSURLErrorCannotConnectToHost: return HapticL10n.string( "无法连接音源服务器，请稍后重试")
        case NSURLErrorNetworkConnectionLost: return HapticL10n.string( "网络连接中断，请重试")
        case NSURLErrorNotConnectedToInternet: return HapticL10n.string( "设备未联网，请连接网络后重试")
        case NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed:
            return HapticL10n.string( "当前网络不允许下载，请检查蜂窝数据设置")
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
            return usesCustomSource ? HapticL10n.string( "音源返回的地址无效，请更换音源")
                : HapticL10n.string( "官方返回的下载地址无效，请稍后重试")
        case NSURLErrorBadServerResponse, NSURLErrorZeroByteResource, NSURLErrorCannotDecodeRawData,
             NSURLErrorCannotDecodeContentData, NSURLErrorCannotParseResponse:
            return usesCustomSource ? HapticL10n.string( "音源返回了无效数据，请重试或更换音源")
                : HapticL10n.string( "官方返回无效下载数据，请稍后重试")
        case NSURLErrorResourceUnavailable, NSURLErrorFileDoesNotExist:
            return usesCustomSource ? HapticL10n.string( "音源文件已失效，请重试或更换音源")
                : HapticL10n.string( "官方文件地址已失效，请重试")
        case NSURLErrorHTTPTooManyRedirects, NSURLErrorRedirectToNonExistentLocation:
            return usesCustomSource ? HapticL10n.string( "音源地址跳转异常，请更换音源")
                : HapticL10n.string( "官方下载地址跳转异常，请稍后重试")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired, NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return usesCustomSource ? HapticL10n.string( "与音源的安全连接失败，请检查网络或更换音源")
                : HapticL10n.string( "与官方服务器的安全连接失败，请检查网络后重试")
        case NSURLErrorBackgroundSessionRequiresSharedContainer, NSURLErrorBackgroundSessionInUseByAnotherProcess,
             NSURLErrorBackgroundSessionWasDisconnected:
            return HapticL10n.string( "系统后台下载服务不可用，请保持应用在前台后重试")
        case NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile, NSURLErrorCannotCloseFile,
             NSURLErrorCannotWriteToFile, NSURLErrorCannotRemoveFile, NSURLErrorCannotMoveFile:
            return HapticL10n.string( "系统无法保存下载文件，请检查存储空间后重试")
        case NSURLErrorDownloadDecodingFailedMidStream, NSURLErrorDownloadDecodingFailedToComplete:
            return HapticL10n.string( "下载的数据无法解码，请重试")
        case NSURLErrorDataLengthExceedsMaximum: return HapticL10n.string( "音频文件过大，无法下载")
        case NSURLErrorCallIsActive: return HapticL10n.string( "通话中无法下载，请稍后重试")
        default: return nil
        }
    }

    static func httpReason(_ status: Int, usesCustomSource: Bool = false) -> String? {
        switch status {
        case 401, 403: return HapticL10n.string( "无权访问，链接可能已过期，请重试")
        case 404, 410:
            return usesCustomSource ? HapticL10n.string( "音源文件不存在，请更换音源")
                : HapticL10n.string( "官方文件不存在或已失效，请重试")
        case 429: return HapticL10n.string( "请求过于频繁，请稍后重试")
        case 500..<600: return HapticL10n.string( "音源服务器出错，请稍后重试")
        case 200..<300:
            return usesCustomSource ? HapticL10n.string( "返回的不是音频，请更换音源")
                : HapticL10n.string( "官方返回的不是可保存的音频")
        default: return nil
        }
    }

    private static func withCode(_ message: String, _ code: String) -> String {
        HapticL10n.string( "\(message)（错误：\(code)）")
    }

    /// A short, language-neutral code: the case of Coda's own errors, or the
    /// domain and code of a system error with the one beneath it.
    static func errorCode(_ error: Error) -> String {
        switch error {
        case let offline as OfflineAudioError:
            if case .database = offline { return "database" }
            return String(describing: offline)
        case let rejected as RejectedResponse:
            let type = rejected.mimeType.map { " \($0)" } ?? ""
            return "HTTP \(rejected.statusCode)\(type)"
        case is CancellationError:
            return "cancelled"
        default:
            var parts: [String] = []
            var value: NSError? = error as NSError
            while let current = value, parts.count < 3 {
                parts.append("\(shortDomain(current.domain)) \(current.code)")
                value = current.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            return parts.joined(separator: " / ")
        }
    }

    private static func shortDomain(_ domain: String) -> String {
        switch domain {
        case NSURLErrorDomain: return "URL"
        case NSCocoaErrorDomain: return "Cocoa"
        case NSPOSIXErrorDomain: return "POSIX"
        case NSOSStatusErrorDomain: return "OSStatus"
        default: return domain
        }
    }

    #if os(iOS)
    private var backfillingDisplay = false
    private var lastDisplayBackfill: [Int: Date] = [:]

    /// Backfill existing downloads without rebuilding audio, bandwidth spikes,
    /// or indefinite retries for a track whose source has no synced lyrics.
    func backfillDownloadedDisplay() async {
        guard !backfillingDisplay, network.connected, !network.expensive, !network.constrained else { return }
        backfillingDisplay = true
        defer { backfillingDisplay = false }
        let now = Date()
        let ids = downloadedTracks.map(\.id)
        let candidates = ids.filter { now.timeIntervalSince(lastDisplayBackfill[$0] ?? .distantPast) >= 1800 }
        for id in candidates.prefix(24) {
            guard !Task.isCancelled, network.connected, !network.expensive, !network.constrained else { return }
            guard let track = offlineTracksByID[id]?.track, displayWorkers.values.count < 3 else { continue }
            lastDisplayBackfill[id] = now
            let coverAlreadyPresent = track.album.picUrl != nil
            let lyricsAlreadyPresent = await metadata.savedLyrics(for: track, scope: scope) != nil
            if coverAlreadyPresent && lyricsAlreadyPresent { continue }
            await metadataFetcher(track, scope)
            guard !Task.isCancelled else { return }
            await mergeLibraryEntry(trackID: id)
        }
    }
    #endif

    private func fetchMetadata(_ job: DownloadJob) {
        guard !job.owners.isEmpty, network.permits(job), displayWorkers[job.id] == nil else { return }
        let workerID = UUID()
        displayWorkers[job.id] = (workerID, Task {
            defer { if displayWorkers[job.id]?.id == workerID { displayWorkers[job.id] = nil } }
            guard !Task.isCancelled else { return }
            await metadataFetcher(job.track, scope)
            guard !Task.isCancelled, displayWorkers[job.id]?.id == workerID else { return }
            let available = await metadata.hasDisplayData(track: job.track, scope: scope)
            guard !Task.isCancelled, displayWorkers[job.id]?.id == workerID else { return }
            if let i = index(job.id) {
                catalog.jobs[i].metadataPending = !available
                publish(); try? await persist()
                if catalog.jobs[i].status == .complete {
                    #if os(iOS)
                    if let assetID = catalog.jobs[i].assetID {
                        try? await metadata.exportSidecars(for: job.track, scope: scope, assetID: assetID, into: store)
                    }
                    #endif
                    await mergeLibraryEntry(trackID: job.track.id)
                }
            }
        })
    }

    private func reconcileCompletedAssets() async {
        let available = (try? await store.availableRecords(accountScope: scope)) ?? []
        let ids = Set(available.map(\.id))
        for job in catalog.jobs where !job.owners.isEmpty && !job.usesCachePresentation {
            guard let i = index(job.id), !catalog.jobs[i].owners.isEmpty,
                  let assetID = catalog.jobs[i].assetID ?? catalog.jobs[i].descriptor?.identity.id else { continue }
            if ids.contains(assetID) {
                catalog.jobs[i].assetID = assetID
                catalog.jobs[i].status = .complete
                try? await store.retain(id: assetID, owner: job.retentionOwner)
                if index(job.id) == nil { try? await store.removeRetention(id: assetID, owner: job.retentionOwner) }
            } else if catalog.jobs[i].status == .complete {
                catalog.jobs[i].status = .failed
                catalog.jobs[i].errorMessage = HapticL10n.string( "本地文件缺失，请重新下载")
            }
        }
    }

    func refreshLibrary() async {
        let requestID = UUID()
        libraryScanID = requestID
        libraryMergedTrackIDs = []
        let completedAtStart = Dictionary(uniqueKeysWithValues: catalog.jobs.filter {
            $0.status == .complete
        }.map { ($0.id, (assetID: $0.assetID, attempt: $0.attempt)) })
        let available: [OfflineAudioRecord]
        do { available = try await store.availableRecords(accountScope: scope) }
        catch { return }
        var result: [OfflineLibraryTrack] = []
        for (trackID, assets) in Dictionary(grouping: available, by: { $0.descriptor.identity.trackID }) {
            guard libraryScanID == requestID, !Task.isCancelled else { return }
            if let track = await metadataReader(trackID, scope)
                ?? catalog.jobs.first(where: { $0.track.id == trackID })?.track {
                result.append(.init(track: track, assets: assets))
            }
        }
        guard libraryScanID == requestID, !Task.isCancelled else { return }
        let merged = libraryMergedTrackIDs
        offlineTracks = (result.filter { !merged.contains($0.id) } + offlineTracks.filter { merged.contains($0.id) })
            .sorted(by: Self.precedes)
        let availableIDs = Set(available.map(\.id))
        var changed = false
        for i in catalog.jobs.indices where catalog.jobs[i].status == .complete {
            let job = catalog.jobs[i]
            // A scan can only invalidate the completed attempt it started with.
            // Downloads completed or retried during metadata reads are newer.
            if let id = job.assetID, let scanned = completedAtStart[job.id],
               scanned.assetID == id, scanned.attempt == job.attempt, !availableIDs.contains(id) {
                catalog.jobs[i].status = .failed
                catalog.jobs[i].attempt = nil
                catalog.jobs[i].errorMessage = HapticL10n.string( "本地文件缺失，请重新下载")
                changed = true
            }
            if catalog.jobs[i].metadataPending { fetchMetadata(catalog.jobs[i]) }
        }
        if changed { publish(); try? await persist() }
        await pruneCollections()
        await refreshCachedTracks()
        // Metadata outlives audio only for downloads on their way and for the
        // songs the cache holds.
        let pending = catalog.jobs.filter { !$0.owners.isEmpty && !$0.usesCachePresentation && $0.status != .complete }.map(\.track.id)
        var protectedTracks = [scope: cachedTrackIDs.union(pending)]
        for job in catalog.jobs where job.usesCachePresentation && !job.owners.isEmpty {
            if let accountScope = job.cacheAccountScope { protectedTracks[accountScope, default: []].insert(job.track.id) }
        }
        try? await metadata.pruneUnused(audio: store, protectedTracks: protectedTracks)
    }

    private func manualMetadataAuthorized(displayID: String, scope: String, date: Date, revision: UUID) -> Bool {
        let account = AccountStore.shared
        return account.isLoggedIn && account.offlineScope == scope && account.sessionRevision == revision
            && explicitLocalCaches.contains { $0.displayID == displayID && $0.scope == scope && $0.completedAt == date }
    }

    /// Called by the local row; this never touches audio or normally causes
    /// a repeat request. A missing cover can wait for one scoped metadata
    /// backfill, while an already saved image appears immediately offline.
    func localArtwork(for row: ManualLocalCacheRow) async -> Data? {
        let revision = AccountStore.shared.sessionRevision
        func allowed() -> Bool {
            !Task.isCancelled && manualMetadataAuthorized(displayID: row.displayID, scope: row.scope,
                                                         date: row.completedAt, revision: revision)
        }
        guard allowed() else { return nil }
        if let retained = await metadata.manualArtwork(for: row.track, scope: row.scope) {
            guard allowed() else { return nil }
            // A row with artwork can still be missing its lyrics or sidecars.
            _ = manualMetadataTask(for: row, fresh: false)
            return retained
        }
        guard allowed() else { return nil }
        await manualMetadataTask(for: row, fresh: false)?.value
        guard allowed() else { return nil }
        let result = await metadata.manualArtwork(for: row.track, scope: row.scope)
        return allowed() ? result : nil
    }

    /// Playback uses only the stored raw response. No provider fetch, global
    /// device cache, or inferred lyric timeline is consulted from this path.
    func localLyrics(for row: ManualLocalCacheRow) async -> LyricsSelection? {
        let revision = AccountStore.shared.sessionRevision
        guard manualMetadataAuthorized(displayID: row.displayID, scope: row.scope,
                                       date: row.completedAt, revision: revision) else { return nil }
        var result = await metadata.savedLyrics(for: row.track, scope: row.scope)
        if result == nil {
            // Wait only for a fetch already initiated by explicit caching or
            // by the local list. Opening playback itself never starts one.
            await manualMetadataWorkers["\(row.scope):\(row.displayID)"]?.1.value
            guard !Task.isCancelled, manualMetadataAuthorized(displayID: row.displayID, scope: row.scope,
                                                               date: row.completedAt, revision: revision) else { return nil }
            result = await metadata.savedLyrics(for: row.track, scope: row.scope)
        }
        guard !Task.isCancelled, manualMetadataAuthorized(displayID: row.displayID, scope: row.scope,
                                                           date: row.completedAt, revision: revision) else { return nil }
        return result
    }

    private func scheduleManualMetadata(trackID: Int, scope: String, savedFile: Bool, fresh: Bool) {
        guard let row = explicitLocalCaches.first(where: { $0.id == trackID && $0.scope == scope && $0.isSavedFile == savedFile })
        else { return }
        _ = manualMetadataTask(for: row, fresh: fresh)
    }

    private func manualMetadataTask(for row: ManualLocalCacheRow, fresh: Bool) -> Task<Void, Never>? {
        let displayID = row.displayID, scope = row.scope, date = row.completedAt
        let revision = AccountStore.shared.sessionRevision
        guard manualMetadataAuthorized(displayID: displayID, scope: scope, date: date, revision: revision) else { return nil }
        let key = "\(scope):\(displayID)"
        if let existing = manualMetadataWorkers[key] { return existing.1 }
        let now = Date()
        if !fresh, let last = manualMetadataLastAttempt[key], now.timeIntervalSince(last) < 300 { return nil }
        // Existing authorized Files audio can finish missing sidecars from
        // local metadata even offline. New requests are limited to usable Wi-Fi.
        let mayFetch = network.connected && !network.expensive && !network.constrained
        guard mayFetch || row.isSavedFile else { return nil }
        manualMetadataLastAttempt[key] = now
        let token = UUID()
        let track = row.track
        let assetID: String?
        if case .savedFile(let value) = row.location { assetID = value } else { assetID = nil }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.manualMetadataWorkers[key]?.0 == token { self.manualMetadataWorkers[key] = nil } }
            let authorized: @MainActor @Sendable () -> Bool = { [weak self] in
                !Task.isCancelled && self?.manualMetadataAuthorized(displayID: displayID, scope: scope, date: date, revision: revision) == true
            }
            guard authorized() else { return }
            if let assetID { try? await self.metadata.exportSidecars(for: track, scope: scope, assetID: assetID, into: self.store) }
            guard authorized(), mayFetch else { return }
            await self.metadata.hydrateManualLocalMetadata(for: track, scope: scope, isAuthorized: { [weak self] in
                guard let self else { return false }
                return authorized() && self.network.connected && !self.network.expensive && !self.network.constrained
            })
            guard authorized() else { return }
            if let assetID { try? await self.metadata.exportSidecars(for: track, scope: scope, assetID: assetID, into: self.store) }
        }
        manualMetadataWorkers[key] = (token, task)
        return task
    }

    /// Visible rows inspect the exact cached copy, without playing or redownloading.
    func inspectedLocalQuality(for row: ManualLocalCacheRow) async -> AudioQuality? {
        let account = AccountStore.shared
        let revision = account.sessionRevision
        guard account.isLoggedIn, account.offlineScope == row.scope else { return nil }
        let url: URL
        let bitrate: Int?
        switch row.location {
        case .privateCache(let fileName):
            guard let entry = try? await ManualPlaybackCache.library(for: row.scope).promotableEntry(
                trackID: row.id, quality: row.quality, accountScope: row.scope),
                  entry.metadata.fileName == fileName, entry.metadata.byteCount == row.byteCount else { return nil }
            url = entry.fileURL
            bitrate = entry.metadata.servedBitrate
        case .savedFile(let assetID):
            guard let file = try? await store.manualCacheInspectionURL(assetID: assetID, trackID: row.id,
                accountScope: row.scope, quality: row.quality) else { return nil }
            url = file
            bitrate = nil
        }
        guard !Task.isCancelled, account.sessionRevision == revision, account.offlineScope == row.scope else { return nil }
        let reported = row.quality
        let worker = Task.detached(priority: .utility) {
            AudioQualityCheck.inspectedLocalTier(url: url, bitrate: bitrate, reported: AudioQuality(rawValue: reported))
        }
        let quality = await worker.value
        guard !Task.isCancelled, account.sessionRevision == revision, account.offlineScope == row.scope else { return nil }
        return quality
    }

    func acquireExplicitLocalCache(_ row: ManualLocalCacheRow) async -> ExplicitLocalCachePlayback? {
        let account = AccountStore.shared
        let revision = account.sessionRevision
        guard account.isLoggedIn, account.offlineScope == row.scope else { return nil }
        let result: ExplicitLocalCachePlayback?
        switch row.location {
        case .privateCache(let fileName):
            let lease = try? await ManualPlaybackCache.library(for: row.scope).acquireExplicitFile(trackID: row.id, quality: row.quality,
                                                                       accountScope: row.scope, fileName: fileName)
            result = lease.map { .privateCache($0.0, $0.1) }
        case .savedFile(let assetID):
            let lease = try? await store.acquireManualCache(assetID: assetID, trackID: row.id,
                                                           accountScope: row.scope, quality: row.quality)
            result = lease.map { .savedFile($0) }
        }
        guard let result else { await refreshManualSavedCaches(); return nil }
        guard !Task.isCancelled, account.sessionRevision == revision, account.offlineScope == row.scope else {
            await releaseExplicitLocalCache(result)
            return nil
        }
        return result
    }

    func releaseExplicitLocalCache(_ asset: ExplicitLocalCachePlayback) async {
        switch asset {
        case .privateCache(let entry, let lease):
            if let scope = entry.metadata.promotionAccountScope {
                try? await ManualPlaybackCache.library(for: scope).release(lease)
            }
        case .savedFile(let lease): try? await store.release(lease)
        }
    }

    func removeExplicitLocalCache(_ row: ManualLocalCacheRow) async {
        guard AccountStore.shared.isLoggedIn, AccountStore.shared.offlineScope == row.scope,
              case .privateCache(let expected) = row.location else { return }
        do {
            try await ManualPlaybackCache.library(for: row.scope).removeExplicitFile(trackID: row.id,
                quality: row.quality, accountScope: row.scope, fileName: expected)
            let completed = Set(catalog.jobs.filter {
                $0.isPlaybackCache && $0.cacheAccountScope == row.scope
                    && $0.track.id == row.id && $0.cacheVerifiedFileName == expected
            }.map(\.id))
            if !completed.isEmpty { _ = await cancelJobs(completed) }
            await refreshManualSavedCaches()
        } catch {
            ToastCenter.shared.show(HapticL10n.string( "未能移除这首手动缓存，请重试"))
        }
    }

    func refreshManualSavedCaches() async {
        let request = UUID()
        manualCacheRefreshID = request
        let account = AccountStore.shared
        let revision = account.sessionRevision
        guard account.isLoggedIn, let scope = account.offlineScope else {
            if !verifiedManualSavedCaches.isEmpty { verifiedManualSavedCaches = [] }
            return
        }
        let candidates = catalog.jobs.filter {
            $0.usesCachePresentation && $0.status == .complete && !$0.owners.isEmpty && $0.cacheAccountScope == scope
        }
        let records: [OfflineAudioRecord] = candidates.contains(where: \.isManualSavedCache)
            ? ((try? await store.availableRecords(accountScope: scope)) ?? []) : []
        let valid = Dictionary(uniqueKeysWithValues: records.compactMap { record in
            record.descriptor.identity.source == OfflineAudioIdentity.manualSavedSource ? (record.id, record.descriptor.byteCount) : nil
        })
        var scoped: [ManualLocalCacheRow] = []
        for job in candidates {
            guard request == manualCacheRefreshID, !Task.isCancelled else { return }
            guard let date = job.cacheCompletedAt, let quality = job.cacheResolvedQuality else { continue }
            let location: ManualLocalCacheRow.Location
            let byteCount: Int64
            if job.isManualSavedCache {
                guard let asset = job.assetID, let verifiedBytes = valid[asset] else { continue }
                byteCount = verifiedBytes
                location = .savedFile(assetID: asset)
            } else {
                guard let expected = job.cacheVerifiedFileName,
                      let entry = try? await ManualPlaybackCache.library(for: scope).promotableEntry(trackID: job.track.id, quality: quality, accountScope: scope),
                      entry.metadata.fileName == expected else { continue }
                byteCount = entry.metadata.byteCount
                location = .privateCache(fileName: expected)
            }
            scoped.append(.init(track: job.track, completedAt: date, quality: quality, scope: scope, location: location, byteCount: byteCount))
        }
        let ordered = scoped.sorted(by: ManualLocalCacheRow.newestFirst)
        guard request == manualCacheRefreshID, !Task.isCancelled, account.sessionRevision == revision,
              account.offlineScope == scope else { return }
        var seen: Set<String> = []
        let rows = ordered.filter { seen.insert($0.displayID).inserted }
        if rows != verifiedManualSavedCaches {
            verifiedManualSavedCaches = rows
            refreshTrackStates()
        }
    }

    private var cacheRefreshID = UUID()
    func refreshCachedTracks() async {
        await refreshManualSavedCaches()
        let request = UUID()
        cacheRefreshID = request
        let ids = await cachedTracks()
        guard request == cacheRefreshID, !Task.isCancelled, cachedTrackIDs != ids else { return }
        objectWillChange.send()
        cachedTrackIDs = ids
        refreshTrackStates()
    }

    static func platformCachedTrackIDs() async -> Set<Int> {
        #if os(macOS)
        return await EngineAudioCache.shared.cachedTrackIDs()
        #else
        guard SettingsManager.shared.enableAudioCache else { return [] }
        return (try? await AudioCache.shared.cachedTrackIDs()) ?? []
        #endif
    }

    nonisolated private static func precedes(_ lhs: OfflineLibraryTrack, _ rhs: OfflineLibraryTrack) -> Bool {
        lhs.track.name.localizedStandardCompare(rhs.track.name) == .orderedAscending
    }

    /// One finished song must not rescan the library: read that song's records
    /// and merge its entry where a full refresh would have sorted it. A scan
    /// running alongside keeps the merged entry, since its snapshot may predate
    /// this song's retention, and still publishes every other song. A scan that
    /// starts later makes the merge step aside; its own snapshot covers the song.
    private func mergeLibraryEntry(trackID: Int) async {
        let scanID = libraryScanID
        guard let records = try? await store.availableRecords(accountScope: scope, trackID: trackID) else { return }
        guard libraryScanID == scanID, !Task.isCancelled else { return }
        guard !records.isEmpty else {
            libraryMergedTrackIDs.insert(trackID)
            offlineTracks.removeAll { $0.id == trackID }
            return
        }
        let stored = await metadataReader(trackID, scope)
        guard libraryScanID == scanID, !Task.isCancelled else { return }
        guard let track = stored ?? catalog.jobs.first(where: { $0.track.id == trackID })?.track else { return }
        let entry = OfflineLibraryTrack(track: track, assets: records)
        var merged = offlineTracks.filter { $0.id != trackID }
        merged.insert(entry, at: merged.firstIndex { Self.precedes(entry, $0) } ?? merged.endIndex)
        libraryMergedTrackIDs.insert(trackID)
        offlineTracks = merged
    }

    func registerBackgroundCompletion(_ completion: @escaping () -> Void) {
        backgroundCompletion = completion
        finishBackgroundEventsIfPossible()
    }

    private func finishBackgroundEventsIfPossible() {
        guard backgroundEventsDelivered, let completion = backgroundCompletion else { return }
        backgroundCompletion = nil
        backgroundEventsDelivered = false
        completion()
    }

    private func observeManualCacheAccounts() {
        NotificationCenter.default.publisher(for: .codaAudioCacheEntriesDidChange)
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main).sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refreshManualSavedCaches() }
            }.store(in: &manualCacheAccountObservers)
        AccountStore.shared.$sessionRevision.combineLatest(AccountStore.shared.$profile)
            .dropFirst().sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let activeScope = AccountStore.shared.offlineScope
                    let inactive = self.manualMetadataWorkers.keys.filter { key in
                        guard let activeScope else { return true }
                        return !key.hasPrefix("\(activeScope):")
                    }
                    for key in inactive {
                        self.manualMetadataWorkers.removeValue(forKey: key)?.1.cancel()
                    }
                    self.publish()
                    await self.refreshManualSavedCaches()
                }
            }.store(in: &manualCacheAccountObservers)
    }

    private func observeForeground() {
        #if os(iOS)
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumeAfterForeground() }
        }
        #endif
    }

    private func monitorNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let value = DownloadNetworkState(connected: path.status == .satisfied, expensive: path.isExpensive, constrained: path.isConstrained)
            Task { @MainActor in self?.setNetwork(value) }
        }
        monitor.start(queue: DispatchQueue(label: "com.lubao.musichapticspreview.download-network"))
        self.monitor = monitor
    }

    private func current(_ job: DownloadJob) -> Bool {
        guard !Task.isCancelled, let i = index(job.id) else { return false }
        return catalog.jobs[i].attempt == job.attempt && !catalog.jobs[i].owners.isEmpty
    }
    private func index(_ id: UUID) -> Int? { catalog.jobs.firstIndex { $0.id == id } }
    private func index(token: String) -> Int? { catalog.jobs.firstIndex { $0.token == token } }
    private func publish() {
        let account = AccountStore.shared
        let scope = account.isLoggedIn ? account.offlineScope : nil
        jobs = catalog.jobs.filter { !$0.isManualSavedCache || ($0.cacheAccountScope == scope) }
            .sorted { $0.createdAt > $1.createdAt }
        jobsByTrackID = Dictionary(jobs.filter { !$0.owners.isEmpty }.map { ($0.track.id, $0) }, uniquingKeysWith: { first, _ in first })
        pendingJobsByTrackID = Dictionary(jobs.filter { !$0.owners.isEmpty && $0.status != .complete }.map { ($0.track.id, $0) }, uniquingKeysWith: { first, _ in first })
        rebuildDownloadIndex()
        collections = catalog.collections
    }
    private func rebuildDownloadIndex() {
        offlineTracksByID = Dictionary(offlineTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        downloadedTracks = offlineTracks.filter(\.isDownloaded)
        downloadedTrackIDs = Set(downloadedTracks.map(\.id))
        downloadedTrackIDs.formUnion(jobs.filter { !$0.usesCachePresentation && $0.status == .complete && !$0.owners.isEmpty }.map { $0.track.id })
        refreshTrackStates()
    }

    /// The observable state a single track's rows watch. Created on demand and
    /// seeded right away, since the previous entry is gone once its rows are.
    func trackState(for trackID: Int) -> TrackDownloadState {
        if let existing = trackStates[trackID]?.state { return existing }
        let state = TrackDownloadState(trackID: trackID)
        trackStates[trackID] = WeakTrackState(state: state)
        refresh(state)
        return state
    }

    private func refreshTrackStates() {
        var dropped: [Int] = []
        for (trackID, box) in trackStates {
            if let state = box.state { refresh(state) } else { dropped.append(trackID) }
        }
        for trackID in dropped { trackStates.removeValue(forKey: trackID) }
    }

    private func refresh(_ state: TrackDownloadState) {
        let job = pendingJobsByTrackID[state.trackID]
        // A cached copy only stands in when the network is gone; online, the
        // song's own playability decides, as it does upstream.
        let cachedOffline = network.isKnown && !network.connected && cachedTrackIDs.contains(state.trackID)
        let isOffline = offlineTracksByID[state.trackID] != nil || cachedOffline
        state.apply(.init(jobID: job?.id, status: job?.status, isDownloaded: downloadedTrackIDs.contains(state.trackID),
                          isExplicitlyCached: explicitlyCachedTrackIDs.contains(state.trackID), isPlaybackCacheJob: job?.usesCachePresentation == true,
                          isOffline: isOffline, needsNetwork: network.isKnown && !network.connected && !isOffline))
        state.progress.apply(job.flatMap { progress.fraction(for: $0) })
    }
    private func persist() async throws {
        catalog.revision += 1
        try await persistence.save(catalog)
    }
}

@MainActor
public enum OfflineDownloadEvents {
    public static func handleBackgroundSession(identifier: String, completion: @escaping () -> Void) {
        guard identifier == BackgroundDownloadTransport.identifier else { completion(); return }
        DownloadManager.shared.registerBackgroundCompletion(completion)
        Task { await DownloadManager.shared.start() }
    }
}
