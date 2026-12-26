import AVFoundation
import CryptoKit
import Combine
import Foundation
import ImageIO
import Network
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Automatic pairing only fills absent fields; manual and local records
/// remain separate from the automatic cache even when requests overlap.
struct LocalAutomaticPairingPlan {
    let fetchLyrics: Bool
    let fetchArtwork: Bool
    init(manualLyrics: Bool, localLyrics: Bool, cachedLyrics: Bool,
         manualArtwork: Bool, localArtwork: Bool, cachedArtwork: Bool) {
        fetchLyrics = !manualLyrics && !localLyrics && !cachedLyrics
        fetchArtwork = !manualArtwork && !localArtwork && !cachedArtwork
    }
}

/// Explicit per-recording network work state. Only the two affected cover
/// observers receive a changed Boolean, not a global grid animation tick.
@MainActor
final class LocalAutomaticPairingDisplay {
    struct Ticket: Equatable {
        let key: MusicAlignmentTrackKey
        let generation: UUID
    }
    private let active = CurrentValueSubject<MusicAlignmentTrackKey?, Never>(nil)
    private var ticket: Ticket?
    var activeKey: MusicAlignmentTrackKey? { active.value }

    func isActive(_ key: MusicAlignmentTrackKey) -> Bool { active.value == key }

    func activePublisher(for key: MusicAlignmentTrackKey) -> AnyPublisher<Bool, Never> {
        active.map { $0 == key }.removeDuplicates().eraseToAnyPublisher()
    }

    @discardableResult
    func begin(_ key: MusicAlignmentTrackKey) -> Ticket {
        let next = Ticket(key:key,generation:UUID())
        ticket = next
        if active.value != key { active.send(key) }
        return next
    }

    func finish(_ value: Ticket) {
        guard ticket == value else { return }
        ticket = nil
        if active.value != nil { active.send(nil) }
    }

    func retire(_ key:MusicAlignmentTrackKey) {
        guard let ticket, ticket.key == key else { return }
        finish(ticket)
    }
}

/// Network recovery invalidates only incomplete network attempts, not good
/// local/manual/cache matches or an in-flight recording. Starting a request
/// before connectivity is restored must not consume its next recovery retry.
struct LocalAutomaticPairingRetryLedger {
    struct Ticket: Equatable {
        fileprivate let path:String
        fileprivate let id:UUID
        fileprivate let epoch:UInt64
        fileprivate let started:Date
    }
    private enum Outcome { case preparing, network, settled, incomplete }
    private struct Attempt {
        let ticket:Ticket
        var outcome:Outcome
    }
    private var attempts:[String:Attempt] = [:]
    private var epoch:UInt64 = 0
    private var permissionFallbackUsed=false
    let interval:TimeInterval
    init(interval:TimeInterval = 15 * 60) { self.interval=interval }

    func permits(_ path:String, now:Date=Date()) -> Bool {
        guard let attempt=attempts[path] else{return true}
        switch attempt.outcome {
        case .preparing,.network: return false
        case .settled: return now.timeIntervalSince(attempt.ticket.started) >= interval
        case .incomplete: return attempt.ticket.epoch != epoch || now.timeIntervalSince(attempt.ticket.started) >= interval
        }
    }

    mutating func begin(_ path:String, now:Date=Date()) -> Ticket? {
        guard permits(path,now:now) else{return nil}
        let ticket=Ticket(path:path,id:UUID(),epoch:epoch,started:now)
        attempts[path]=Attempt(ticket:ticket,outcome:.preparing)
        return ticket
    }

    mutating func beginNetwork(_ ticket:Ticket) {
        guard attempts[ticket.path]?.ticket == ticket else{return}
        attempts[ticket.path]?.outcome = .network
    }

    /// Return true if restoration arrived during this unfinished request.
    /// Its successor is queued only after this ticket has actually finished.
    @discardableResult
    mutating func finish(_ ticket:Ticket, unresolved:Bool) -> Bool {
        guard let attempt=attempts[ticket.path],attempt.ticket == ticket else{return false}
        let incomplete=attempt.outcome == .network && unresolved
        attempts[ticket.path]?.outcome = incomplete ? .incomplete : .settled
        return incomplete && ticket.epoch != epoch
    }

    mutating func retire(_ path:String) { attempts[path]=nil }

    mutating func recover() { epoch &+= 1 }

    /// Some first-launch network consent sheets cause only inactive/active
    /// and the system path can stay satisfied. Allow one fallback per process
    /// when real network work has been blocked/incomplete. Ordinary repeated
    /// Control Center / notification overlays cannot continually clear cooldown.
    @discardableResult
    mutating func recoverFromPermissionSheet() -> Bool {
        guard !permissionFallbackUsed, attempts.values.contains(where:{
            $0.outcome == .network || $0.outcome == .incomplete
        }) else{return false}
        permissionFallbackUsed=true
        recover()
        return true
    }

    func needsRecovery(_ path:String) -> Bool {
        guard let attempt=attempts[path] else{return false}
        return attempt.outcome == .incomplete && attempt.ticket.epoch != epoch
    }
}

/// User-owned music in Documents, with an optional 音乐 subfolder. This index holds references, never
/// copies files, and does not let the offline-download janitor touch imports.
@MainActor
final class LocalMusicLibrary: ObservableObject {
    static let shared = LocalMusicLibrary()
    nonisolated static let downloadFolderName = "下载"
    nonisolated static let audioExtensions = LocalAudioFileIndex.audioExtensions
    nonisolated static var musicDirectory: URL {
        URL.documentsDirectory.appendingPathComponent(LocalAudioFileIndex.folderName, isDirectory: true)
    }

    @Published private(set) var tracks: [Track] = []
    /// The first home grid is not an empty library while disk indexing is
    /// still in flight. Reveal it only after the first visible artwork batch.
    @Published private(set) var initialHomeReady = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var unreadableFileCount = 0

    private struct CachedEntry: Sendable {
        let modified: Date?
        let bytes: Int
        let track: Track
        let quality: AudioQuality?
    }
    private var entries: [String: CachedEntry] = [:]
    private var refreshAgain = false
    private var refreshTask: Task<Void, Never>?
    private var covers: [Track: (Date, String?)] = [:]
    private var coverRequests: [Track: Task<String?, Never>] = [:]
    enum HomeArtwork {
        case photo(UIImage)
        case missing
        var image: UIImage? {
            if case .photo(let value) = self { return value }
            return nil
        }
    }
    // Only first-screen images are held strongly; scrolling cards use the
    // existing bounded ImageCache. Keep the prepared pixels, not just URLs,
    // so the first native layer transaction cannot show a fallback color.
    private var initialHomeArtwork: [Track:HomeArtwork] = [:]

    func preparedHomeArtwork(for track:Track) -> HomeArtwork? {
        initialHomeArtwork[track]
    }

    func resolveHomeArtwork(for track: Track) async -> HomeArtwork {
        // Manual choice always wins, including when an automatic lookup is
        // finishing in parallel. This is the existing manual/local/auto order.
        if let manual=await ManualTrackArtwork.saved(for:track),
           let image=await ImageCache.shared.image(for:manual.withLocalImagePixelLimit(768)) {
            return .photo(image)
        }
        guard !Task.isCancelled else { return .missing }
        if let address=await artwork(for:track),
           let url=address.resizedImageURL(768),url.isFileURL,
           let image=await ImageCache.shared.image(for:url) {
            return .photo(image)
        }
        return .missing
    }

    func refreshPreparedHomeArtwork(_ artwork:HomeArtwork,for track:Track) {
        if initialHomeArtwork[track] != nil { initialHomeArtwork[track]=artwork }
    }

    /// Bound launch work to eight visible slots, respecting the user's
    /// persisted ordering. Off-main I/O/decoding stays in the existing
    /// artwork lookup and image cache; no network catalog request is awaited.
    private func prepareInitialHomeArtwork(_ tracks:[Track]) async {
        let ordered=PreviewSongSlotOrdering.reconcile(PreviewSongSlots.shared.assigned,
                    paths:tracks.compactMap(\.localRelativePath))
        let byPath=Dictionary(tracks.compactMap { track in
            track.localRelativePath.map { ($0.precomposedStringWithCanonicalMapping,track) }
        },uniquingKeysWith:{first,_ in first})
        let visible=(0..<PreviewSongSlotOrdering.minimum).compactMap {
            ordered[String($0)].flatMap{byPath[$0]}
        }
        for track in visible {
            guard !Task.isCancelled else {return}
            initialHomeArtwork[track]=await resolveHomeArtwork(for:track)
        }
    }

    let automaticPairingDisplay = LocalAutomaticPairingDisplay()
    private var pairingQueue: [Track] = []
    private var pairingTask: Task<Void,Never>?
    private var pairingRetry = LocalAutomaticPairingRetryLedger()
    private let pairingPathMonitor = NWPathMonitor()
    private var pairingPathConnected:Bool?
    private var pairingBackgrounded=false
    private var pairingInactive=false
    #if DEBUG && targetEnvironment(simulator)
    private var syntheticPairingArmed=false
    func armSyntheticPairingPreview() {
        guard syntheticPairingPreview,!syntheticPairingArmed else{return}
        syntheticPairingArmed=true
        let fixtures=tracks.filter {
            ["MHE Layout 0","MHE Layout A deliberately long song title acoustic version"].contains($0.name)
        }
        for track in fixtures {if let path=track.localRelativePath {pairingRetry.retire(path)}}
        enqueueAutomaticPairing(fixtures)
    }
    #endif

    private init() {
        pairingInactive=UIApplication.shared.applicationState == .inactive
        let center=NotificationCenter.default
        center.addObserver(forName:.manualTrackArtworkChanged,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.initialHomeArtwork.removeAll() }
        }
        center.addObserver(forName:UIApplication.willResignActiveNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {self?.pairingInactive=true}
        }
        center.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {self?.pairingBackgrounded=true;self?.pairingInactive=true}
        }
        center.addObserver(forName:UIApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {self?.automaticPairingDidBecomeActive()}
        }
        pairingPathMonitor.pathUpdateHandler={ [weak self] path in
            let connected=path.status == .satisfied
            Task { @MainActor [weak self] in self?.automaticPairingPathChanged(connected:connected) }
        }
        pairingPathMonitor.start(queue:DispatchQueue(label:"haptic.localPairing.network",qos:.utility))
    }

    private var syntheticPairingPreview:Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["MHE_AUTOMATIC_PAIRING_UI_TEST"] == "1"
        #else
        return false
        #endif
    }

    private func automaticPairingPathChanged(connected:Bool) {
        let previous=pairingPathConnected
        pairingPathConnected=connected
        // Only a genuine restored path qualifies, not initial/duplicate
        // satisfied callbacks or network type changes while connected.
        guard !syntheticPairingPreview,previous == false,connected else{return}
        pairingRetry.recover()
        enqueueRecoveryPairing()
    }

    private func automaticPairingDidBecomeActive() {
        let background=pairingBackgrounded,inactive=pairingInactive
        pairingBackgrounded=false;pairingInactive=false
        if !syntheticPairingPreview {
            if background {
                // Returning from system Settings may not change NWPath for
                // per-app WLAN/cellular authorization, so retry missing
                // network fields once on a real foreground return as well.
                pairingRetry.recover()
                enqueueRecoveryPairing()
                return
            }
            if inactive,pairingRetry.recoverFromPermissionSheet() {
                enqueueRecoveryPairing()
                return
            }
        }
        // A real background pause leaves pending items in place. No extra
        // directory scan, task delay, or broad observable UI state mutation.
        enqueueAutomaticPairing([])
    }

    private func enqueueRecoveryPairing() {
        let unfinished=tracks.filter { track in
            track.localRelativePath.map{pairingRetry.needsRecovery($0)} ?? false
        }
        enqueueAutomaticPairing(unfinished)
    }

    private nonisolated static func automaticArtworkScope(_ key: String) -> String {
        "local-auto-artwork:" + key
    }

    func cachedArtworkAddress(for track:Track) -> String? {
        guard let cached=covers[track],Date().timeIntervalSince(cached.0)<1800,
              let address=cached.1 else {return nil}
        return LocalArtworkStorage.rebased(address)?.absoluteString
    }

    func artwork(for track: Track) async -> String? {
        if let local = await localArtwork(for: track) { return local }
        guard let key = await ManualLyricsRequest(track: track).storageKey(),
              !Task.isCancelled else { return nil }
        return LocalArtworkStorage.existing(Self.automaticArtworkScope(key))?.absoluteString
    }

    private func localArtwork(for track: Track) async -> String? {
        if let cover = track.album.picUrl { return cover }
        if let cached = covers[track], Date().timeIntervalSince(cached.0) < (cached.1 == nil ? 300 : 1800) { return cached.1 }
        if let request = coverRequests[track] { return await request.value }
        guard let file = fileURL(for: track) else { return nil }
        let lookup = Task.detached(priority:.utility) { () -> String? in
            for ext in ["jpg", "jpeg", "png"] {
                let cover = file.deletingPathExtension().appendingPathExtension(ext)
                guard cover.resolvingSymlinksInPath().path == cover.path,
                      let size = try? cover.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size > 0, size <= 2 * 1024 * 1024,
                      let data = try? Data(contentsOf: cover),
                      (try? LocalArtworkStorage.load(data)) != nil else { continue }
                if let stored = try? LocalArtworkStorage.write(data, scope: "imported-track:" + String(track.id)) {
                    return stored.absoluteString
                }
            }
            return await Self.embeddedArtwork(in: file, track: track)
        }
        coverRequests[track] = lookup
        let result = await lookup.value
        coverRequests[track] = nil
        if covers.count >= 96, let first = covers.min(by: { $0.value.0 < $1.value.0 })?.key { covers[first] = nil }
        covers[track] = (Date(), result)
        return result
    }

    nonisolated private static func embeddedArtwork(in url: URL, track: Track) async -> String? {
        await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            let item = AVMetadataItem.metadataItems(from: (try? await asset.load(.commonMetadata)) ?? [],
                                                      filteredByIdentifier: .commonIdentifierArtwork).first
            guard let item, let data = try? await item.load(.dataValue), data.count <= 16 * 1024 * 1024,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1024
                  ] as CFDictionary) else { return nil }
            let encoded = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { return nil }
            let key = "imported-track:\(track.id)"
            return (try? LocalArtworkStorage.write(encoded as Data, scope: key))?.absoluteString
        }.value
    }

    func quality(for track: Track) -> AudioQuality? { entries[track.localRelativePath ?? ""]?.quality }

    nonisolated static func prepareDirectory() throws {
        let documents = URL.documentsDirectory.resolvingSymlinksInPath()
        let downloads = documents.appendingPathComponent("音乐", isDirectory: true)
        // Give Files a visible Music folder before importing audio. A link
        // is never used as a destination. Scanning personal files stays separate.
        guard downloads.resolvingSymlinksInPath().path == downloads.path else { return }
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    }

    nonisolated static func isLocal(_ track: Track) -> Bool { track.localRelativePath != nil }

    nonisolated func fileURL(for track: Track) -> URL? {
        guard let path = track.localRelativePath else { return nil }
        return Self.checkedFile(path)
    }

    /// Opening the section and activating its scene can ask for the same scan.
    /// Only a deliberate refresh / our own file mutation requires a new pass
    /// if enumeration had already started when the request arrived.
    func refresh(afterChange: Bool = false) async {
        if let refreshTask {
            if afterChange { refreshAgain = true }
            await refreshTask.value
            return
        }
        let task = Task { await runRefresh() }
        refreshTask = task
        await task.value
    }

    private struct ScanUpdate: Sendable {
        let entries: [String: CachedEntry]
        let tracks: [Track]
        let invalidatedCovers: [Track]
        let unreadable: Int
    }

    nonisolated private static func scanChanges(reusing old: [String: CachedEntry]) async -> ScanUpdate? {
        guard let (fresh,unreadable) = await scan(reusing: old) else { return nil }
        let invalidated = old.compactMap { path, entry -> Track? in
            guard let replacement=fresh[path],replacement.bytes==entry.bytes,
                  replacement.modified==entry.modified,replacement.track==entry.track,
                  replacement.quality==entry.quality else {return entry.track}
            return nil
        }
        let sorted=fresh.values.map(\.track).sorted {
            let order=$0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        return ScanUpdate(entries:fresh,tracks:sorted,invalidatedCovers:invalidated,unreadable:unreadable)
    }

    private func runRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false; refreshTask = nil }
        repeat {
            refreshAgain = false
            let old = entries
            let change = await Task.detached(priority: .utility) { await Self.scanChanges(reusing: old) }.value
            if let change {
                for track in change.invalidatedCovers {
                    automaticPairingDisplay.retire(MusicAlignmentTrackKey(track))
                    covers[track] = nil
                    initialHomeArtwork[track] = nil
                    if let path = track.localRelativePath { pairingRetry.retire(path) }
                }
                let changed = entries.count != change.entries.count || !change.invalidatedCovers.isEmpty
                entries = change.entries
                if !initialHomeReady {
                    await prepareInitialHomeArtwork(change.tracks)
                }
                if tracks != change.tracks { tracks = change.tracks }
                if unreadableFileCount != change.unreadable { unreadableFileCount = change.unreadable }
                if !initialHomeReady { initialHomeReady=true }
                if changed { NotificationCenter.default.post(name: .hapticEngineStorageFootprintDidChange, object: nil) }
                MusicAlignmentJobs.shared.scanAuthoredTiming(for: change.tracks)
                enqueueAutomaticPairing(change.tracks)
            }
        } while refreshAgain
    }

    /// One recording at a time; importing hundreds of files never starts
    /// hundreds of simultaneous network lookups. Playing a song moves its
    /// pending request to the front without duplicating an in-flight lookup.
    func prioritizeAutomaticPairing(for track:Track) {
        enqueueAutomaticPairing([track], prioritize:true)
    }

    private func enqueueAutomaticPairing(_ candidates:[Track], prioritize:Bool = false) {
        let now = Date()
        pairingQueue.removeAll { item in
            guard let path = item.localRelativePath else { return true }
            return entries[path]?.track != item
        }
        var queued=Set(pairingQueue.compactMap(\.localRelativePath))
        for track in candidates {
            guard let path=track.localRelativePath,
                  let entry=entries[path],
                  pairingRetry.permits(path,now:now) else {continue}
            let indexed=entry.track
            if prioritize {
                pairingQueue.removeAll { $0.localRelativePath == path }
                pairingQueue.insert(indexed,at:0)
                queued.insert(path)
            } else if queued.insert(path).inserted {
                pairingQueue.append(indexed)
            }
        }
        guard pairingTask == nil, !pairingQueue.isEmpty,
              UIApplication.shared.applicationState != .background else {return}
        pairingTask=Task { [weak self] in
            guard let self else {return}
            await self.drainAutomaticPairing()
        }
    }

    private func drainAutomaticPairing() async {
        defer {pairingTask=nil}
        while !Task.isCancelled, UIApplication.shared.applicationState != .background,
              !pairingQueue.isEmpty {
            let track=pairingQueue.removeFirst()
            guard let path=track.localRelativePath, entries[path]?.track == track,
                  let attempt=pairingRetry.begin(path) else {continue}
            let unresolved=await pairAutomatically(track,attempt:attempt)
            if pairingRetry.finish(attempt,unresolved:unresolved),
               entries[path]?.track == track {
                enqueueAutomaticPairing([track])
            }
            // Give foreground touches and audio/animation transactions a
            // scheduling opportunity before another catalog request.
            await Task.yield()
        }
    }

    /// True means a missing field really entered the network matching path
    /// but remains unresolved. A no-work local/manual/cache preflight never
    /// receives a permission-recovery retry.
    private func pairAutomatically(_ track:Track,attempt:LocalAutomaticPairingRetryLedger.Ticket) async -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        // UI test only: deterministic synthetic work on the two named
        // simulator fixtures. Never enters the device Release build and
        // never contacts catalogs or changes the real matching result.
        if syntheticPairingPreview {
            // Arm from the UI test's first deliberate cover tap after the
            // app is responsive; simulator launch time must not consume
            // the test-only synthetic network work window.
            guard syntheticPairingArmed,
                  ["MHE Layout 0","MHE Layout A deliberately long song title acoustic version"].contains(track.name) else {return false}
            let synthetic=automaticPairingDisplay.begin(MusicAlignmentTrackKey(track))
            defer {automaticPairingDisplay.finish(synthetic)}
            try? await Task.sleep(for:.seconds(track.name == "MHE Layout 0" ? 14:18))
            return false
        }
        #endif
        let request=ManualLyricsRequest(track: track)
        guard let path=track.localRelativePath, let key=await request.storageKey(),
              !Task.isCancelled, entries[path]?.track == track else {return false}
        let manualFolder = await DeviceLyricsFolder.shared.read(key,manual:true)
        let manualLyrics = manualFolder != nil ? manualFolder : await ManualLyricsStore.shared.read(key)
        let manualArtwork = await ManualLyricsStore.shared.artwork(key)
        let localResponse = manualLyrics == nil ? await lyricsResponse(for:track) : nil
        let cachedLyrics = await DeviceLyricsFolder.shared.read(key)
        let localCover = manualArtwork == nil ? await localArtwork(for:track) : nil
        let cachedCover=LocalArtworkStorage.existing(Self.automaticArtworkScope(key))
        let plan=LocalAutomaticPairingPlan(manualLyrics:manualLyrics != nil,
             localLyrics:localResponse != nil,cachedLyrics:cachedLyrics != nil,
             manualArtwork:manualArtwork != nil,localArtwork:localCover != nil,cachedArtwork:cachedCover != nil)
        let projection=track.localLyricsLookupTrack
        // Never guess a missing artist or recording duration. The existing
        // metadata-only matching methods enforce title/version/artist/length.
        guard projection.duration > 0, !projection.artists.isEmpty,
              plan.fetchLyrics || plan.fetchArtwork, !Task.isCancelled,
              entries[path]?.track == track else { return false }
        pairingRetry.beginNetwork(attempt)
        // An already matched, manual, local or invalid entry never flashes a
        // spinner. The ticket ends on success, miss, cancellation or removal.
        let ticket = automaticPairingDisplay.begin(MusicAlignmentTrackKey(track))
        defer { automaticPairingDisplay.finish(ticket) }
        var gotLyrics=false
        var gotArtwork=false
        if plan.fetchLyrics,
           let selection=try? await AlternativeLyricsAPI.resolve(track:projection,source:.automatic),
           !Task.isCancelled, entries[path]?.track == track,
           await request.storageKey() == key {
            // Storage's automatic namespace cannot overwrite a manual save.
            if (try? await DeviceLyricsFolder.shared.save(selection,key:key)) != nil {gotLyrics=true}
        }
        if plan.fetchArtwork, !Task.isCancelled,
           // Respect a manual answer which arrived during the lyric search.
           await ManualLyricsStore.shared.artwork(key) == nil,
           let artwork=await AlternativeLyricsAPI.automaticArtwork(for:projection,requiringAlbum: !LyricsMatching.normalized(projection.album.name).isEmpty),
           !Task.isCancelled, entries[path]?.track == track,
           await request.storageKey() == key,
           await ManualLyricsStore.shared.artwork(key) == nil {
            let scope=Self.automaticArtworkScope(key)
            if (try? LocalArtworkStorage.write(artwork.jpeg,scope:scope)) != nil {
                gotArtwork=true
                initialHomeArtwork[track]=nil
                NotificationCenter.default.post(name:.localAutomaticArtworkChanged,object:track.id)
            }
        }
        if gotLyrics || gotArtwork {
            NotificationCenter.default.post(name:.hapticEngineStorageFootprintDidChange,object:nil)
            let lyricsReady=gotLyrics, artworkReady=gotArtwork
            // Player-side artwork decoding or lyric reconstruction should
            // not serialize the next song's network request. The player
            // already rejects stale recording/generation and manual saves.
            Task { @MainActor in
                await PlayerService.shared.reloadAutomaticLocalMetadata(for:track,lyricsReady:lyricsReady,artworkReady:artworkReady)
            }
        }
        return (plan.fetchLyrics && !gotLyrics) || (plan.fetchArtwork && !gotArtwork)
    }

    nonisolated func lyricsResponse(for track: Track) async -> LyricResponse? {
        guard let url = fileURL(for: track) else { return nil }
        return await Task.detached(priority: .utility) {
            let json = url.deletingPathExtension().appendingPathExtension("json")
            struct Envelope: Decodable { let response: LyricResponse }
            if json.resolvingSymlinksInPath().path == json.path,
               let size = try? json.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > 0, size < 4_000_000, let data = try? Data(contentsOf: json) {
                let response = (try? JSONDecoder().decode(Envelope.self, from: data))?.response
                    ?? (try? JSONDecoder().decode(LyricResponse.self, from: data))
                if let response, !LyricsParser.parse(response, track: track).isEmpty { return response }
            }
            let sidecar = url.deletingPathExtension().appendingPathExtension("lrc")
            if let text = Self.readText(sidecar), let response = Self.timedLyrics(text, for: track) {
                return response
            }
            let asset = AVURLAsset(url: url)
            for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
                for item in (try? await asset.loadMetadata(for: format)) ?? [] {
                    let key = item.identifier?.rawValue.lowercased() ?? ""
                    guard key.contains("lyric") || key.hasSuffix("/uslt") || key.hasSuffix("/sylt")
                        || key.hasSuffix("/%a9lyr") || key.hasSuffix("/©lyr") else { continue }
                    if let text = try? await item.load(.stringValue),
                       let response = Self.timedLyrics(text, for: track) { return response }
                }
            }
            return nil
        }.value
    }

    func rename(_ track: Track, to proposedName: String) async throws {
        guard let old = fileURL(for: track) else { throw Issue.missing }
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 220, !name.hasPrefix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil else {
            throw Issue.invalidName
        }
        let new = old.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(old.pathExtension)
        if old == new { return }
        try await Task.detached(priority: .utility) {
            let coordinator = NSFileCoordinator()
            var error: NSError?, operationError: Error?
            coordinator.coordinate(writingItemAt: old, options: .forMoving,
                                   writingItemAt: new, options: [], error: &error) { from, to in
                do {
                    guard let relative = track.localRelativePath, Self.checkedFile(relative) != nil else { throw Issue.missing }
                    guard !FileManager.default.fileExists(atPath: to.path) else { throw Issue.nameTaken }
                    try FileManager.default.moveItem(at: from, to: to)
                    coordinator.item(at: from, didMoveTo: to)
                } catch { operationError = error }
            }
            if let error { throw error }
            if let operationError { throw operationError }
        }.value
        await refresh(afterChange: true)
    }

    func remove(_ track: Track) async throws {
        guard let url = fileURL(for: track) else { throw Issue.missing }
        try await Task.detached(priority: .utility) {
            var error: NSError?, operationError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { target in
                do {
                    guard let relative = track.localRelativePath, Self.checkedFile(relative) != nil else { throw Issue.missing }
                    try FileManager.default.removeItem(at: target)
                } catch { operationError = error }
            }
            if let error { throw error }
            if let operationError { throw operationError }
        }.value
        await refresh(afterChange: true)
    }

    private enum Issue: LocalizedError {
        case missing, invalidName, nameTaken
        var errorDescription: String? {
            switch self {
            case .missing: "文件已移动或删除，请刷新后重试。"
            case .invalidName: "请输入有效的歌曲文件名。"
            case .nameTaken: "同一文件夹里已有这个名字。"
            }
        }
    }

    nonisolated private static func checkedFile(_ relative: String) -> URL? {
        LocalAudioFileIndex.resolve(documents:.documentsDirectory,relative:relative)
    }

    nonisolated private static func scan(reusing previous: [String: CachedEntry]) async -> ([String: CachedEntry],Int)? {
        guard let candidates=try? LocalAudioFileIndex.discover(documents:.documentsDirectory) else { return nil }
        var results:[String:CachedEntry]=[:]
        var unreadable=0
        for file in candidates {
            guard !Task.isCancelled else { return nil }
            if let cached=previous[file.path],file.modified != nil,cached.modified==file.modified,cached.bytes==file.bytes {
                results[file.path]=cached
            } else if file.bytes>0,let track=await describe(file.url,relative:file.path) {
                results[file.path]=CachedEntry(modified:file.modified,bytes:file.bytes,track:track,
                    quality:AudioQualityCheck.localTier(url:file.url,bitrate:nil,fallback:.standard))
            } else {
                unreadable += 1
            }
        }
        return (results,unreadable)
    }

    nonisolated private static func describe(_ url: URL, relative: String) async -> Track? {
        guard let duration=await LocalAudioFileIndex.duration(url) else { return nil }
        let asset=AVURLAsset(url:url)
        let common = (try? await asset.load(.commonMetadata)) ?? []
        // Most containers project their tags into commonMetadata. Check
        // format-specific tags if the common view left title/artist out.
        func tag(in items: [AVMetadataItem], key: AVMetadataKey) async -> String? {
            for item in items where item.commonKey == key {
                guard let text = try? await item.load(.stringValue) else { continue }
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { return String(cleaned.prefix(240)) }
            }
            return nil
        }
        var titleTag = await tag(in: common, key: .commonKeyTitle)
        var artistTag = await tag(in: common, key: .commonKeyArtist)
        if titleTag == nil || artistTag == nil {
            for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
                let items = (try? await asset.loadMetadata(for: format)) ?? []
                if titleTag == nil { titleTag = await tag(in: items, key: .commonKeyTitle) }
                if artistTag == nil { artistTag = await tag(in: items, key: .commonKeyArtist) }
                if titleTag != nil && artistTag != nil { break }
            }
        }
        let stem = LyricsTitle.localLookupTitle(url.deletingPathExtension().lastPathComponent)
        var guessedArtist: String?
        var guessedTitle = stem
        if let split = stem.range(of: " - ") {
            let left = String(stem[..<split.lowerBound])
            let right = String(stem[split.upperBound...])
            // Do not treat "Song - Live" as "Artist - Song".
            if let artistTag {
                if LyricsArtistName.key(left) == LyricsArtistName.key(artistTag) { guessedTitle = right }
            } else if LyricsTitle.versionTags(in: right).isEmpty {
                guessedArtist = left
                guessedTitle = right
            }
        }
        let title = titleTag ?? guessedTitle
        let artist = artistTag ?? guessedArtist ?? ""
        let album = await tag(in: common, key: .commonKeyAlbumName) ?? ""
        let hash = SHA256.hash(data: Data(relative.utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let id = Int.min / 2 + Int(hash & ((1 << 60) - 1))
        return Track(localID: id, relativePath: relative, title: title,
                     artists: LyricsMatching.artists(in: artist).map { ArtistRef(id: 0, name: $0) },
                     albumName: album, seconds: duration)
    }

    nonisolated private static func readText(_ url: URL) -> String? {
        guard url.resolvingSymlinksInPath().path == url.path,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size > 0, size <= 524_288 else { return nil }
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: nil) { coordinated in
            if let h = try? FileHandle(forReadingFrom: coordinated) {
                defer { try? h.close() }
                data = try? h.read(upToCount: 524_289)
            }
        }
        guard let data, data.count <= 524_288 else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }

    nonisolated private static func timedLyrics(_ text: String, for track: Track) -> LyricResponse? {
        guard text.utf8.count <= 524_288,
              text.range(of: #"\[\d{1,4}:\d{2}(?:[.:]\d+)?\]"#, options: .regularExpression) != nil else { return nil }
        let response = LyricResponse(lrc: .init(lyric: text), tlyric: nil, romalrc: nil, yrc: nil,
                                     ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil,
                                     nolyric: nil, uncollected: nil)
        return LyricsMatching.qualityScore(response, duration: track.duration, track: track) == nil ? nil : response
    }
}
