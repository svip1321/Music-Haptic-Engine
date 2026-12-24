import CryptoKit
import Foundation
import ImageIO

/// Small track and artwork data stays separate from audio bytes.
actor OfflineMetadataStore {
    static let shared = OfflineMetadataStore(directory: OfflineStore.shared.directory.appendingPathComponent("metadata"))
    nonisolated let directory: URL
    private var lastCleanup = Date.distantPast

    init(directory: URL) { self.directory = directory }

    static func key(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func folder(_ scope: String) -> URL { directory.appendingPathComponent(Self.key(scope), isDirectory: true) }

    /// Moves display data kept for other accounts into `target`; what
    /// `target` already holds wins.
    func adoptScopes(into target: String, excluding protectedScopes: Set<String> = []) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let destination = folder(target)
        let protected = Set(protectedScopes.map(Self.key))
        for source in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        where source.lastPathComponent != destination.lastPathComponent
            && !protected.contains(source.lastPathComponent)
            && (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                let to = destination.appendingPathComponent(file.lastPathComponent)
                if FileManager.default.fileExists(atPath: to.path) { try FileManager.default.removeItem(at: file) }
                else { try FileManager.default.moveItem(at: file, to: to) }
            }
            try FileManager.default.removeItem(at: source)
        }
    }

    func save(track: Track, scope: String) throws {
        try write(JSONEncoder().encode(track), to: folder(scope).appendingPathComponent("track-\(track.id).json"))
    }

    func track(id: Int, scope: String) -> Track? {
        guard let data = try? Data(contentsOf: folder(scope).appendingPathComponent("track-\(id).json")) else { return nil }
        return try? JSONDecoder().decode(Track.self, from: data)
    }

    func saveArtwork(_ data: Data, url: URL, scope: String) throws {
        guard data.count <= 12 * 1024 * 1024,
              let image = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceCreateImageAtIndex(image, 0, nil) != nil else {
            throw OfflineAudioError.invalidResource
        }
        try write(data, to: artworkURL(url, scope: scope))
    }

    func artwork(url: URL, scope: String) -> Data? { try? Data(contentsOf: artworkURL(url, scope: scope)) }

    func hasDisplayData(track: Track, scope: String) -> Bool {
        let hasArtwork = track.album.picUrl.flatMap(URL.init(string:)).map { artwork(url: $0, scope: scope) != nil } ?? true
        return hasArtwork
    }

    private struct SavedLyrics: Codable {
        let source: LyricsSource
        let response: LyricResponse
    }

    func savedLyrics(for track: Track, scope: String) -> LyricsSelection? {
        let file = folder(scope).appendingPathComponent("lyrics-\(track.id).json")
        guard let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(SavedLyrics.self, from: data)
        else { return nil }
        return LyricsSelection(source: value.source, response: value.response)
    }

    /// Snapshot artwork and synchronized lyrics that are already held locally.
    /// Download completion never requires either sidecar or another transfer.
    func exportSidecars(for track: Track, scope: String, assetID: String, into store: OfflineStore) async throws {
        #if os(iOS)
        guard !Task.isCancelled else { return }
        var selection: LyricsSelection?
        if !track.isCloud, scope == DownloadManager.scope {
            selection = await DeviceLyricsFolder.shared.read(DeviceLyricsFolder.downloadKey(for: track))
        }
        let lrc = selection.flatMap { Self.exportLRC($0.response, track: track) }
            ?? savedLyrics(for: track, scope: scope).flatMap { Self.exportLRC($0.response, track: track) }
        let artworkURL = self.track(id: track.id, scope: scope)?.album.picUrl ?? track.album.picUrl
        let artwork = artworkURL.flatMap(URL.init(string:))
            .flatMap { self.boundedArtwork(url: $0, scope: scope) }
            .flatMap(Self.exportJPEG)
        guard !Task.isCancelled, lrc != nil || artwork != nil else { return }
        try await store.writeExportSidecars(id: assetID, lrc: lrc, artwork: artwork)
        #endif
    }

    nonisolated static func exportLRC(_ response: LyricResponse, track: Track) -> Data? {
        let limit = 1_000_000
        if let text = response.lrc?.lyric, text.utf8.count <= limit,
           let output = text.data(using: .utf8), !LyricsParser.parseLRC(text).isEmpty {
            return output
        }
        // Some providers only supply word-timed lyrics. Export standard LRC
        // using those actual line timestamps, not invented timing for plain text.
        guard let text = response.yrc?.lyric, text.utf8.count <= limit else { return nil }
        let lines = LyricsParser.parse(response, track: track).lines.compactMap { line -> String? in
            guard line.time.isFinite, (0...86400).contains(line.time), !line.text.isEmpty else { return nil }
            let centiseconds = Int((line.time * 100).rounded())
            let value = line.text.components(separatedBy: .newlines).joined(separator: " ")
            return String(format: "[%02d:%02d.%02d]", centiseconds / 6000, centiseconds / 100 % 60, centiseconds % 100) + value
        }
        guard !lines.isEmpty else { return nil }
        let result = Data(lines.joined(separator: "\n").utf8)
        return result.count <= limit ? result : nil
    }

    private func boundedArtwork(url: URL, scope: String) -> Data? {
        let file = artworkURL(url, scope: scope)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...12 * 1024 * 1024).contains(size),
              let data = try? Data(contentsOf: file), data.count == size else { return nil }
        return data
    }

    nonisolated static func exportJPEG(_ data: Data) -> Data? {
        guard data.count <= 12 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
              ] as CFDictionary) else { return nil }
        let compressed = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(compressed, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination), (1...3 * 1024 * 1024).contains(compressed.length) else { return nil }
        return compressed as Data
    }

    /// An admitted manual save may hydrate its private display metadata even
    /// when the audio was copied entirely from an existing complete cache.
    /// Never reuse a previous login's permission or write a global lyric record.
    func hydrateManualLocalMetadata(
        for track: Track,
        scope: String,
        isAuthorized: @escaping @MainActor @Sendable () -> Bool
    ) async {
        guard await isAuthorized(), !Task.isCancelled else { return }
        async let lyrics: Void = hydrateManualLyrics(for: track, scope: scope, isAuthorized: isAuthorized)
        await hydrateManualArtwork(for: track, scope: scope, isAuthorized: isAuthorized)
        await lyrics
    }

    private func hydrateManualLyrics(
        for track: Track,
        scope: String,
        isAuthorized: @escaping @MainActor @Sendable () -> Bool
    ) async {
        guard await isAuthorized(), !Task.isCancelled else { return }
        if savedLyrics(for: track, scope: scope) != nil { return }
        let own: LyricsSource
        switch track.provider {
        case .netease: own = .netease
        case .qq: own = .qqMusic
        case .kugou: own = .kugou
        case .qishui: own = .qishui
        case .bodian: own = .bodian
        }
        guard let selection = try? await MusicProviderContext.scope(track.provider, {
            try await AlternativeLyricsAPI.resolve(track: track, source: own)
        }), await isAuthorized(), !Task.isCancelled else { return }
        // Store the authentic response, including any authored word timing,
        // translations and reading annotations. LRC conversion is export-only.
        try? saveManualLyrics(selection, for: track, scope: scope)
    }

    func saveManualLyrics(_ selection: LyricsSelection, for track: Track, scope: String) throws {
        guard !scope.isEmpty, scope != DownloadManager.scope, scope != "guest", !scope.hasSuffix(":guest"),
              savedLyrics(for: track, scope: scope) == nil else { return }
        let parsed = LyricsParser.parse(selection.response, track: track)
        guard !parsed.isEmpty || parsed.isInstrumental else { return }
        let saved = SavedLyrics(source: selection.source, response: selection.response)
        let data = try JSONEncoder().encode(saved)
        guard data.count <= 4_000_000 else { return }
        try write(data, to: folder(scope).appendingPathComponent("lyrics-\(track.id).json"))
    }

    func manualArtwork(for track: Track, scope: String) -> Data? {
        guard let raw = self.track(id: track.id, scope: scope)?.album.picUrl ?? track.album.picUrl,
              let url = URL(string: raw)
        else { return nil }
        // Retained artwork was validated on write. Decode/downsample once
        // at the consumer; don't re-encode it every time a row reappears.
        return boundedArtwork(url: url, scope: scope)
    }

    private func hydrateManualArtwork(
        for track: Track,
        scope: String,
        isAuthorized: @escaping @MainActor @Sendable () -> Bool
    ) async {
        guard await isAuthorized(), !Task.isCancelled else { return }
        let stored = self.track(id: track.id, scope: scope)
        var candidate = stored?.album.picUrl ?? track.album.picUrl
        if candidate == nil, track.provider == .netease, !track.isCloud, track.id > 0 {
            candidate = try? await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.songDetails(ids: [track.id]).songs.first {
                    $0.id == track.id && $0.provider == .netease
                }?.album.picUrl
            }
            guard await isAuthorized(), !Task.isCancelled else { return }
        }
        guard let candidate, let url = URL(string: candidate),
              boundedArtwork(url: url, scope: scope) == nil,
              let thumbnail = candidate.resizedImageURL(640)?.imageSourceURL,
              thumbnail.scheme?.lowercased() == "https", thumbnail.host != nil,
              thumbnail.user == nil, thumbnail.password == nil,
              let data = await Self.boundedManualArtwork(from: thumbnail),
              await isAuthorized(), !Task.isCancelled, boundedArtwork(url: url, scope: scope) == nil
        else { return }
        do {
            try saveArtwork(data, url: url, scope: scope)
            try save(track: (self.track(id: track.id, scope: scope) ?? track).withArtwork(candidate), scope: scope)
        } catch { return }
    }

    private nonisolated static func boundedManualArtwork(from url: URL) async -> Data? {
        let limit = 6 * 1024 * 1024
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 12
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (body, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.scheme?.lowercased() == "https",
                  http.expectedContentLength <= Int64(limit) else { return nil }
            var data = Data()
            if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
            for try await byte in body {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            guard !Task.isCancelled, !data.isEmpty else { return nil }
            return Self.exportJPEG(data)
        } catch { return nil }
    }

    func fetchDisplayData(track: Track, scope: String) async {
        guard !Task.isCancelled else { return }
        let known = self.track(id: track.id, scope: scope)
        let candidate = track.album.picUrl ?? known?.album.picUrl
        let base = candidate.map { track.withArtwork($0) } ?? track
        if known == nil { try? save(track: base, scope: scope) }
        async let lyrics = retainLyrics(for: track, scope: scope)
        let artwork = if candidate == nil { await AlternativeLyricsAPI.matchingArtwork(for: track) } else { candidate }
        let enriched = artwork.map { track.withArtwork($0) } ?? track
        if !Task.isCancelled, let url = enriched.album.picUrl.flatMap(URL.init(string:)),
           self.artwork(url: url, scope: scope) == nil, let (original, data) = await fetchArtwork(track: enriched) {
            try? saveArtwork(data, url: original, scope: scope)
            try? save(track: enriched, scope: scope)
        }
        _ = await lyrics
    }

    private func retainLyrics(for track: Track, scope: String) async {
        guard !Task.isCancelled else { return }
        #if os(iOS)
        let key = !track.isCloud && scope == DownloadManager.scope ? DeviceLyricsFolder.downloadKey(for: track) : nil
        if let key, await DeviceLyricsFolder.shared.read(key) != nil { return }
        #endif
        if let previous = savedLyrics(for: track, scope: scope) {
            #if os(iOS)
            if let key { try? await DeviceLyricsFolder.shared.save(previous, key: key) }
            #endif
            return
        }
        guard let selection = await AlternativeLyricsAPI.downloadedLyrics(for: track), !Task.isCancelled else { return }
        let file = folder(scope).appendingPathComponent("lyrics-\(track.id).json")
        if let data = try? JSONEncoder().encode(SavedLyrics(source: selection.source, response: selection.response)) {
            try? write(data, to: file)
        }
        #if os(iOS)
        if let key { try? await DeviceLyricsFolder.shared.save(selection, key: key) }
        #endif
    }

    /// What a song the cache holds needs to show offline like a download: its
    /// record and artwork. Artwork is fetched once.
    func keepPlaybackData(track: Track, scope: String) async {
        let existingCover = self.track(id: track.id, scope: scope)?.album.picUrl
        let display = track.album.picUrl == nil ? (existingCover.map { track.withArtwork($0) } ?? track) : track
        try? save(track: display, scope: scope)
        guard let url = display.album.picUrl.flatMap(URL.init(string:)), artwork(url: url, scope: scope) == nil else { return }
        if let (url, data) = await fetchArtwork(track: track), !Task.isCancelled {
            try? saveArtwork(data, url: url, scope: scope)
        }
    }

    /// Keep display data for audio, pending downloads and the current queue.
    /// Recent writes get a short grace period for in-flight playback/download setup.
    func pruneUnused(audio: OfflineStore, protectedTracks: [String: Set<Int>], force: Bool = false) async throws {
        let now = Date()
        guard force || now.timeIntervalSince(lastCleanup) >= 300 else { return }
        let previousCleanup = lastCleanup
        lastCleanup = now
        do {
            var kept = try await audio.metadataTrackIDs()
            for (scope, ids) in protectedTracks { kept[scope, default: []].formUnion(ids) }
            var filesToKeep: [String: Set<String>] = [:]
            for (scope, ids) in kept {
                let key = Self.key(scope)
                for id in ids {
                    filesToKeep[key, default: []].formUnion(["track-\(id).json", "lyrics-\(id).json"])
                    if let cover = track(id: id, scope: scope)?.album.picUrl.flatMap(URL.init(string:)) {
                        filesToKeep[key, default: []].insert(artworkURL(cover, scope: scope).lastPathComponent)
                    }
                }
            }
            guard FileManager.default.fileExists(atPath: directory.path) else { return }
            let folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
            for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let protected = filesToKeep[folder.lastPathComponent] ?? []
                for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) {
                    let name = file.lastPathComponent
                    guard !protected.contains(name), ["track-", "lyrics-", "art-"].contains(where: name.hasPrefix),
                          let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                          modified < now.addingTimeInterval(-60) else { continue }
                    try FileManager.default.removeItem(at: file)
                }
                if try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty { try FileManager.default.removeItem(at: folder) }
            }
        } catch {
            lastCleanup = previousCleanup
            throw error
        }
    }

    private func fetchArtwork(track: Track) async -> (URL, Data)? {
        guard let original = track.album.picUrl.flatMap(URL.init(string:)),
              let url = track.album.picUrl?.resizedImageURL(640),
              let (data, response) = try? await URLSession.shared.data(from: url.imageSourceURL),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return (original, data)
    }

    private func artworkURL(_ url: URL, scope: String) -> URL {
        var components = URLComponents(url: url.imageSourceURL, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems?.filter { $0.name != "param" }
        components?.queryItems = queryItems
        if components?.queryItems?.isEmpty == true { components?.queryItems = nil }
        // http/https and thumbnail sizes refer to the same artwork.
        components?.scheme = "https"
        return folder(scope).appendingPathComponent("art-\(Self.key(components?.string ?? url.absoluteString))")
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }
}
