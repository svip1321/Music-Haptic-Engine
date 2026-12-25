import AVFoundation
import CryptoKit
import Foundation
import ImageIO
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
    private var pairingQueue: [Track] = []
    private var pairingTask: Task<Void,Never>?
    private var pairingAttempts: [String:Date] = [:]
    private static let retryInterval: TimeInterval = 15 * 60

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
                    covers[track] = nil
                    if let path = track.localRelativePath { pairingAttempts[path] = nil }
                }
                let changed = entries.count != change.entries.count || !change.invalidatedCovers.isEmpty
                entries = change.entries
                if tracks != change.tracks { tracks = change.tracks }
                if unreadableFileCount != change.unreadable { unreadableFileCount = change.unreadable }
                if changed { NotificationCenter.default.post(name: .hapticEngineStorageFootprintDidChange, object: nil) }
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
                  pairingAttempts[path].map({now.timeIntervalSince($0) >= Self.retryInterval}) ?? true else {continue}
            let indexed=entry.track
            if prioritize {
                pairingQueue.removeAll { $0.localRelativePath == path }
                pairingQueue.insert(indexed,at:0)
                queued.insert(path)
            } else if queued.insert(path).inserted {
                pairingQueue.append(indexed)
            }
        }
        guard pairingTask == nil, !pairingQueue.isEmpty else {return}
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
                  pairingAttempts[path].map({Date().timeIntervalSince($0) >= Self.retryInterval}) ?? true else {continue}
            pairingAttempts[path]=Date()
            await pairAutomatically(track)
            // Give foreground touches and audio/animation transactions a
            // scheduling opportunity before another catalog request.
            await Task.yield()
        }
    }

    private func pairAutomatically(_ track:Track) async {
        let request=ManualLyricsRequest(track: track)
        guard let path=track.localRelativePath, let key=await request.storageKey(),
              !Task.isCancelled, entries[path]?.track == track else {return}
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
        guard projection.duration > 0, !projection.artists.isEmpty else {return}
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
           let hit=await AlternativeLyricsAPI.matchingArtwork(for:projection,requiringAlbum: !LyricsMatching.normalized(projection.album.name).isEmpty),
           let remote=ManualTrackArtwork.safeURL(hit),
           let jpeg=await ManualTrackArtwork.jpeg(for:remote),
           !Task.isCancelled, entries[path]?.track == track,
           await request.storageKey() == key,
           await ManualLyricsStore.shared.artwork(key) == nil {
            let scope=Self.automaticArtworkScope(key)
            if (try? LocalArtworkStorage.write(jpeg,scope:scope)) != nil {
                gotArtwork=true
                NotificationCenter.default.post(name:.localAutomaticArtworkChanged,object:track.id)
            }
        }
        if gotLyrics || gotArtwork {
            NotificationCenter.default.post(name:.hapticEngineStorageFootprintDidChange,object:nil)
            await PlayerService.shared.reloadAutomaticLocalMetadata(for:track,lyricsReady:gotLyrics,artworkReady:gotArtwork)
        }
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
