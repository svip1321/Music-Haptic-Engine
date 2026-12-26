// Adapted from WXRIW/Lyricify-Lyrics-Helper (Apache-2.0).
// Swift port of QQMusic/LRCLIB/Kugou providers and KRC decoding; see ThirdPartyNotices.
import Foundation
import zlib

enum LyricsSource: String, Codable, CaseIterable, Identifiable {
    case automatic, netease, qqMusic, kugou, qishui, bodian, lrclib
    static let providers: [Self] = [.netease, .qqMusic, .kugou, .bodian, .lrclib]
    // Local files do not require a platform account. The explicit source
    // choices use the same strict recording filter as automatic matching.
    static let localChoices: [Self] = [.automatic, .qqMusic, .lrclib]
    static let localPreferred: Self = .qqMusic
    static let localFallback: [Self] = [.netease, .lrclib, .kugou, .bodian]
    static let manualProviders: [Self] = [.qqMusic, .netease, .lrclib, .kugou, .bodian]
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "自动优选"
        case .netease: return "网易云音乐"
        case .qqMusic: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .qishui: return "汽水音乐"
        case .bodian: return "波点音乐"
        case .lrclib: return "LRCLIB"
        }
    }
    static func saved(for trackID: Int, defaults: UserDefaults = .standard) -> Self {
        let sources = defaults.dictionary(forKey: "lyrics.trackSources") as? [String: String] ?? [:]
        return sources[String(trackID)].flatMap(Self.init(rawValue:)) ?? .automatic
    }
    func save(for trackID: Int, defaults: UserDefaults = .standard) {
        var sources = defaults.dictionary(forKey: "lyrics.trackSources") as? [String: String] ?? [:]
        sources[String(trackID)] = self == .automatic ? nil : rawValue
        defaults.set(sources, forKey: "lyrics.trackSources")
    }
}

extension LyricsSource {
    /// The toast for a failed lyrics load. A source with no lyrics for the
    /// song is only worth saying when the user picked that source; automatic
    /// loads on every track change stay quiet about it.
    func failureToast(for error: Error, userInitiated: Bool, keptLyrics: Bool) -> String? {
        guard (error as? AlternativeLyricsAPI.Failure) == .noMatch else {
            return HapticL10n.string( "\(title)：\(error.localizedDescription)")
        }
        guard userInitiated else { return nil }
        if self == .automatic { return HapticL10n.string( "未找到这首歌的同步歌词") }
        return keptLyrics
            ? HapticL10n.string( "\(title)没有这首歌的歌词，已保留当前歌词")
            : HapticL10n.string( "\(title)没有这首歌的歌词，可尝试其他来源")
    }
}

enum AlternativeLyricsAPI {
    enum Failure: LocalizedError {
        case noMatch, invalidResponse
        var errorDescription: String? {
            switch self {
            case .noMatch: return "此来源没有找到匹配的同步歌词，请尝试其他来源。"
            case .invalidResponse: return "歌词来源暂时不可用，请稍后重试或切换来源。"
            }
        }
    }

    static func resolve(track: Track, source: LyricsSource,
                        onUpdate: (@Sendable (LyricsSelection) async -> Void)? = nil) async throws -> LyricsSelection {
        try Task.checkCancellation()
        if track.localRelativePath != nil {
            // Only the search projection changes. Valid embedded/sidecar
            // lyrics are already handled by the player before online lookup.
            let track = track.localLyricsLookupTrack
            guard LyricsSource.localChoices.contains(source),
                  track.duration > 0, !track.artists.isEmpty else { throw Failure.noMatch }
            if source != .automatic {
                guard let result = LyricsMatching.best(try await candidates(track:track,source:source).filter { $0.source == source && strictCandidate($0, track: track) }, for: track)
                else { throw Failure.noMatch }
                return result
            }
            if let cached = await LyricsSelectionCache.shared.value(for: track) { return cached }
            let selected = try await localAutomatic(track: track) { provider in
                if provider == .netease { return try await localNeteaseLyrics(track) }
                return try await candidates(track: track, source: provider)
            }
            try Task.checkCancellation()
            await LyricsSelectionCache.shared.store(selected, for: track)
            return selected
        }
        if source == .automatic {
            if let cached = await LyricsSelectionCache.shared.value(for: track) { return cached }
            let selection = try await automatic(track: track, onUpdate: onUpdate) { source in
                try await candidates(track: track, source: source)
            }
            try Task.checkCancellation()
            await LyricsSelectionCache.shared.store(selection, for: track)
            return selection
        }
        let results = try await candidates(track: track, source: source)
        try Task.checkCancellation()
        guard let selection = LyricsMatching.best(results, for: track) else { throw Failure.noMatch }
        return selection
    }

    /// Each provider runs independently with a deadline. Arrival order does not
    /// affect ranking, and a missing or broken provider cannot discard good hits.
    static func automatic(track: Track, timeout: TimeInterval = 12, sources: [LyricsSource] = LyricsSource.providers,
                          onUpdate: (@Sendable (LyricsSelection) async -> Void)? = nil,
                          localTimingPriority: Bool = false,
                          loader: @escaping @Sendable (LyricsSource) async throws -> [LyricsCandidate]) async throws -> LyricsSelection {
        let results = await withTaskGroup(of: [LyricsCandidate].self) { group in
            for source in sources {
                group.addTask {
                    await withTaskGroup(of: [LyricsCandidate].self) { race in
                        race.addTask { (try? await loader(source)) ?? [] }
                        race.addTask {
                            try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                            return []
                        }
                        let first = await race.next() ?? []
                        race.cancelAll()
                        return first
                    }
                }
            }
            var all: [LyricsCandidate] = []
            var previousSource: LyricsSource?
            for await candidates in group {
                all.append(contentsOf: candidates)
                if !Task.isCancelled, let best = LyricsMatching.best(all, for: track, localTimingPriority: localTimingPriority), best.source != previousSource {
                    previousSource = best.source
                    await onUpdate?(best)
                }
            }
            return all
        }
        try Task.checkCancellation()
        guard let selection = LyricsMatching.best(results, for: track, localTimingPriority: localTimingPriority) else { throw Failure.noMatch }
        return selection
    }

    static func manualCandidates(for track: Track, source requested: LyricsSource = .automatic) async -> [LyricsCandidate] {
        await withTaskGroup(of: [LyricsCandidate].self) { group in
            for source in (requested == .automatic ? LyricsSource.manualProviders : LyricsSource.manualProviders.filter { $0 == requested }) {
                group.addTask {
                    await withTaskGroup(of: [LyricsCandidate].self) { race in
                        race.addTask {
                            if source == .netease {
                                return (try? await localNeteaseLyrics(track)) ?? []
                            }
                            return (try? await candidates(track: track, source: source)) ?? []
                        }
                        race.addTask {
                            try? await Task.sleep(nanoseconds: 8_000_000_000)
                            return []
                        }
                        let result = await race.next() ?? []
                        race.cancelAll()
                        return result
                    }
                }
            }
            var all: [LyricsCandidate] = []
            for await result in group { all += result }
            guard !Task.isCancelled else { return [] }
            var seen = Set<String>()
            return Array(all.compactMap { candidate -> (LyricsCandidate, Double)? in
                guard strictCandidate(candidate, track: track), let score = LyricsMatching.score(candidate, for: track)
                else { return nil }
                return (candidate, score)
            }.sorted {
                let lqq = $0.0.source == .qqMusic, rqq = $1.0.source == .qqMusic
                if lqq != rqq { return lqq }
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                if $0.0.source != $1.0.source { return $0.0.source.id < $1.0.source.id }
                return $0.0.id < $1.0.id
            }.map(\.0).filter { seen.insert($0.source.id + ":" + $0.id).inserted }.prefix(12))
        }
    }

    static func localAutomatic(track: Track, preferredTimeout: TimeInterval = 6,
                               fallbackTimeout: TimeInterval = 8,
                               loader: @escaping @Sendable (LyricsSource) async throws -> [LyricsCandidate]) async throws -> LyricsSelection {
        // QQ wins only after strict recording validation; no missing or
        // mismatched QQ result may prevent other providers from matching.
        if let preferred = try? await automatic(track: track, timeout: preferredTimeout, sources: [LyricsSource.localPreferred], localTimingPriority: true, loader: { source in
            try await loader(source).filter { $0.source == source && strictCandidate($0, track: track) }
        }) { return preferred }
        try Task.checkCancellation()
        return try await automatic(track: track, timeout: fallbackTimeout, sources: LyricsSource.localFallback, localTimingPriority: true) { source in
            try await loader(source).filter { $0.source == source && strictCandidate($0, track: track) }
        }
    }

    private static func strictCandidate(_ candidate: LyricsCandidate, track: Track) -> Bool {
        !LyricsMatching.isInstrumental(candidate)
            && LyricsMatching.strictRecording(title: candidate.title, artists: candidate.artists, duration: candidate.duration, track: track)
    }

    private static func localNeteaseHits(_ track: Track) async throws -> [Track] {
        let keyword = LyricsTitle.searchKeyword(for: track)
        let combined = (try? await PublicNeteaseLyrics.searchPublicRecording(keyword)) ?? []
        try Task.checkCancellation()
        func matching(_ hits: [Track]) -> [Track] {
            hits.filter {
                $0.id > 0 && LyricsMatching.strictRecording(title: $0.name, artists: $0.artists.map(\.name), duration: $0.duration, track: track)
            }.sorted { left, right in
                let lhs = LyricsMatching.metadataScore(title: left.name, artists: left.artists.map(\.name), album: left.album.name, duration: left.duration, track: track) ?? 0
                let rhs = LyricsMatching.metadataScore(title: right.name, artists: right.artists.map(\.name), album: right.album.name, duration: right.duration, track: track) ?? 0
                return lhs > rhs
            }
        }
        let first = matching(combined)
        if !first.isEmpty || keyword == track.name { return first }
        try Task.checkCancellation()
        // Search broadly once, but authenticate the recording just as strictly.
        return matching(try await PublicNeteaseLyrics.searchPublicRecording(track.name))
    }

    private static func localNeteaseLyrics(_ track: Track) async throws -> [LyricsCandidate] {
        let hits = try await localNeteaseHits(track)
        return await withTaskGroup(of: LyricsCandidate?.self) { group in
            for hit in hits.prefix(3) {
                group.addTask {
                    guard let response = try? await PublicNeteaseLyrics.publicRecordingLyrics(catalogID: hit.id),
                          !Task.isCancelled else { return nil }
                    let candidate = LyricsCandidate(source: .netease, id: String(hit.id), title: hit.name,
                        artists: hit.artists.map(\.name), album: hit.album.name, duration: hit.duration, response: response, artworkURL: hit.album.picUrl)
                    return strictCandidate(candidate, track: track) && LyricsMatching.score(candidate, for: track) != nil ? candidate : nil
                }
            }
            var results: [LyricsCandidate] = []
            for await candidate in group { if let candidate { results.append(candidate) } }
            return results
        }
    }

    static func matchingArtwork(for track: Track, requiringAlbum: Bool = false) async -> String? {
        guard !track.name.isEmpty, let artist = track.artists.first?.name, !artist.isEmpty, track.duration > 0 else { return nil }
        let albumKey = LyricsMatching.normalized(track.album.name)
        guard !requiringAlbum || !albumKey.isEmpty else { return nil }
        async let platform = try? localNeteaseHits(track)
        async let qq = try? qqMetadata(track)
        let (native, qqTracks) = await (platform, qq)
        guard !Task.isCancelled else { return nil }
        struct Hit {
            let title: String
            let artists: [String]
            let album: String
            let duration: TimeInterval
            let cover: String?
        }
        let results = (native ?? []).map { Hit(title: $0.name, artists: $0.artists.map(\.name), album: $0.album.name, duration: $0.duration, cover: $0.album.picUrl) }
            + (qqTracks ?? []).map { Hit(title: $0.title, artists: $0.artists, album: $0.album ?? "", duration: $0.duration ?? 0, cover: $0.cover) }
        return results.compactMap { hit -> (String, Double)? in
            guard !requiringAlbum || LyricsMatching.normalized(hit.album) == albumKey,
                  let cover = hit.cover, let url = URL(string: cover), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
                  LyricsMatching.strictRecording(title: hit.title, artists: hit.artists, duration: hit.duration, track: track),
                  let score = LyricsMatching.metadataScore(title: hit.title, artists: hit.artists, album: hit.album, duration: hit.duration, track: track) else { return nil }
            return (cover, score)
        }.max(by: { $0.1 < $1.1 })?.0
    }

    /// Automatic cover lookup is independent of lyric selection. Keep the
    /// existing manual artwork resolver untouched.
    struct AutomaticArtworkHit: Sendable {
        let title: String
        let artists: [String]
        let album: String
        let duration: Double
        let cover: String?
    }

    struct AutomaticArtworkSelection: Sendable {
        let source: LyricsSource
        let jpeg: Data
    }

    private static func automaticArtworkHits(for track: Track, source: LyricsSource) async -> [AutomaticArtworkHit] {
        switch source {
        case .qqMusic:
            return ((try? await qqMetadata(track)) ?? []).map {
                .init(title:$0.title, artists:$0.artists, album:$0.album ?? "", duration:$0.duration ?? 0, cover:$0.cover)
            }
        case .netease:
            return ((try? await localNeteaseHits(track)) ?? []).map {
                .init(title:$0.name, artists:$0.artists.map(\.name), album:$0.album.name, duration:$0.duration, cover:$0.album.picUrl)
            }
        case .bodian:
            let keyword = ([track.name] + track.artists.prefix(1).map(\.name)).joined(separator:" ")
            return ((try? await PublicBodianLyrics.search(keyword)) ?? []).map {
                .init(title:$0.title, artists:$0.artists, album:$0.album, duration:$0.duration, cover:$0.cover)
            }
        default: return []
        }
    }

    static func automaticArtwork(for track: Track, requiringAlbum: Bool) async -> AutomaticArtworkSelection? {
        await automaticArtwork(for: track, requiringAlbum: requiringAlbum, lookup: { source in
            await automaticArtworkHits(for: track, source: source)
        }, download: { address in
            guard let url = await ManualTrackArtwork.safeURL(address) else { return nil }
            return await ManualTrackArtwork.jpeg(for: url)
        })
    }

    static func automaticArtwork(for track: Track, requiringAlbum: Bool,
            lookup: @Sendable (LyricsSource) async -> [AutomaticArtworkHit],
            download: @Sendable (String) async -> Data?) async -> AutomaticArtworkSelection? {
        guard !track.name.isEmpty, track.artists.first?.name.isEmpty == false, track.duration > 0 else { return nil }
        let albumKey = LyricsMatching.normalized(track.album.name)
        let sources: [LyricsSource] = [.qqMusic, .netease, .bodian]
        var candidatesBySource: [LyricsSource: [AutomaticArtworkHit]] = [:]
        var attempted = Set<String>()
        // Prefer the same album when known. If its cover cannot be retrieved,
        // an exact recording match may supply art from another edition.
        let passes = requiringAlbum && !albumKey.isEmpty ? [true, false] : [false]
        for exactAlbum in passes {
            for source in sources {
                guard !Task.isCancelled else { return nil }
                let hits: [AutomaticArtworkHit]
                if let cached = candidatesBySource[source] { hits = cached }
                else {
                    hits = await lookup(source)
                    candidatesBySource[source] = hits
                }
                let ranked = hits.compactMap { hit -> (String, Double)? in
                    guard !exactAlbum || LyricsMatching.normalized(hit.album) == albumKey,
                          let cover = hit.cover, let url = URL(string:cover),
                          url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
                          LyricsMatching.strictRecording(title:hit.title, artists:hit.artists, duration:hit.duration, track:track),
                          let score = LyricsMatching.metadataScore(title:hit.title, artists:hit.artists,
                            album:hit.album,duration:hit.duration,track:track) else { return nil }
                    return (cover, score)
                }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
                var tries = 0
                for (address, _) in ranked {
                    guard !Task.isCancelled else { return nil }
                    guard attempted.insert(address).inserted else { continue }
                    tries += 1
                    if let data = await download(address), !Task.isCancelled,
                       !data.isEmpty, data.count <= 512 * 1024,
                       let image = try? LocalArtworkStorage.load(data),
                       image.width >= 32, image.height >= 32 {
                        return .init(source:source, jpeg:data)
                    }
                    if tries >= 3 { break }
                }
            }
        }
        return nil
    }

    private static func candidates(track: Track, source: LyricsSource) async throws -> [LyricsCandidate] {
        try Task.checkCancellation()
        switch source {
        case .automatic: return []
        case .netease: return try await localNeteaseLyrics(track)
        case .qqMusic: return try await qqMusic(track)
        case .kugou: return try await kugou(track)
        case .qishui: return []
        case .bodian: return try await bodian(track)
        case .lrclib: return try await lrclib(track)
        }
    }

    private static func bodian(_ track: Track) async throws -> [LyricsCandidate] {
        let keyword = ([track.name] + track.artists.prefix(1).map(\.name)).joined(separator: " ")
        let songs = try await PublicBodianLyrics.search(keyword)
        let matches = await rankedHits(songs,track:track) { ($0.title,$0.artists,$0.album,$0.duration) }
        var results: [LyricsCandidate] = []
        for song in matches.prefix(3) {
            try Task.checkCancellation()
            guard let response = try? await PublicBodianLyrics.lyric(musicID:song.id),response.nolyric != true,
                  let candidate = makeCandidate(source:.bodian,id:song.id,title:song.title,artists:song.artists,
                      album:song.album,duration:song.duration,response:response,track:track,artworkURL:song.cover) else { continue }
            results.append(candidate)
        }
        return results
    }

    private static let anonymousSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    private static func request(_ base: String, query: [String: String] = [:], body: [String: Any]? = nil,
                                referer: String? = nil) async throws -> [String: Any] {
        var components = URLComponents(string: base)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: components.url!, timeoutInterval: 18)
        // Third-party requests never share the music account's cookies.
        request.httpShouldHandleCookies = false
        request.setValue("HapticEngine/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await anonymousSession.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if http.statusCode == 404 { throw Failure.noMatch }
        guard (200..<300).contains(http.statusCode) else { throw Failure.invalidResponse }
        let json = try JSONSerialization.jsonObject(with: data)
        if let object = json as? [String: Any] { return object }
        if let list = json as? [[String: Any]] { return ["results": list] }
        throw Failure.invalidResponse
    }

    static func response(lrc: String, translation: String? = nil, yrc: String? = nil) throws -> LyricResponse {
        guard !LyricsParser.parseLRC(lrc).isEmpty else { throw Failure.noMatch }
        return LyricResponse(lrc: .init(lyric: lrc), tlyric: translation.map { .init(lyric: $0) },
                             romalrc: nil, yrc: yrc.map { .init(lyric: $0) }, ytlrc: nil, yromalrc: nil,
                             lyricUser: nil, transUser: nil, nolyric: nil, uncollected: nil)
    }

    /// The shared instrumental marker, for platforms that flag instrumentals
    /// outside the lyric text (Kugou's language, Qishui's vocal, LRCLIB's
    /// instrumental) or in their own wording (QQ Music).
    static func instrumentalResponse() -> LyricResponse {
        var response = LyricResponse(lrc: .init(lyric: "[00:00.00]纯音乐，请欣赏"), tlyric: nil, romalrc: nil, yrc: nil,
                                     ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil, nolyric: nil, uncollected: nil)
        response.pureMusic = true
        return response
    }

    /// Ranks search hits by metadata. When some hit names the song but none
    /// is accepted, the track's catalog aliases are loaded once (cached per
    /// artist) and the hits ranked again: "李闰珉" may be "Yiruma".
    static func rankedHits<Hit>(_ hits: [Hit], track: Track,
                                metadata: (Hit) -> (title: String, artists: [String], album: String?, duration: Double?)) async -> [Hit] {
        func ranked() -> [Hit] {
            hits.compactMap { hit -> (Hit, Double)? in
                let item = metadata(hit)
                if track.localRelativePath != nil,
                   !LyricsMatching.strictRecording(title: item.title, artists: item.artists, duration: item.duration, track: track) { return nil }
                return LyricsMatching.metadataScore(title: item.title, artists: item.artists, album: item.album,
                                                    duration: item.duration, track: track).map { (hit, $0) }
            }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        let first = ranked()
        guard first.isEmpty, hits.contains(where: { LyricsMatching.titleMatch(metadata($0).title, track: track) != nil }) else {
            return first
        }
        return ranked()
    }

    static func matchScore(title: String, artist: String, duration: Double, track: Track) -> Double? {
        guard LyricsMatching.metadataScore(title: title, artists: [artist], album: nil, duration: duration,
                                          track: track, instrumental: false) != nil else { return nil }
        return abs(duration - track.duration)
    }

    private static func makeCandidate(source: LyricsSource, id: String, title: String, artists: [String],
                                      album: String?, duration: Double?, response: LyricResponse, track: Track,
                                      matchedByID: Bool = false, artworkURL: String? = nil) -> LyricsCandidate? {
        let candidate = LyricsCandidate(source: source, id: id, title: title, artists: artists,
                                        album: album, duration: duration, response: response, matchedByID: matchedByID, artworkURL: artworkURL)
        return LyricsMatching.score(candidate, for: track) == nil ? nil : candidate
    }

    private static func lrclib(_ track: Track) async throws -> [LyricsCandidate] {
        // Search exposes album and duration for every recording. The exact get
        // endpoint can hide a better album match behind its single result.
        let search = try await request("https://lrclib.net/api/search", query: ["track_name": track.name,
            "artist_name": track.artists.first?.name ?? track.artistNames])
        return (search["results"] as? [[String: Any]] ?? []).compactMap { item in
            let instrumental = item["instrumental"] as? Bool == true
            guard let response = instrumental ? instrumentalResponse()
                    : try? response(lrc: item["syncedLyrics"] as? String ?? "") else { return nil }
            return makeCandidate(source: .lrclib, id: String(describing: item["id"] ?? ""),
                title: item["trackName"] as? String ?? "", artists: [item["artistName"] as? String ?? ""],
                album: item["albumName"] as? String, duration: (item["duration"] as? NSNumber)?.doubleValue,
                response: response, track: track)
        }
    }

    private struct QQMetadata {
        let id: Int?
        let mid: String
        let title: String
        let artists: [String]
        let album: String?
        let duration: Double?
        let cover: String?
    }
    private static func qqMetadata(_ track: Track) async throws -> [QQMetadata] {
        let body: [String: Any] = ["req_1": ["method": "DoSearchForQQMusicDesktop", "module": "music.search.SearchCgiService",
            "param": ["num_per_page": 20, "page_num": 1, "query": "\(track.name) \(track.artistNames)", "search_type": 0]]]
        let json = try await request("https://u6.y.qq.com/cgi-bin/musicu.fcg", body: body, referer: "https://c.y.qq.com/")
        let req = json["req_1"] as? [String: Any]
        let data = req?["data"] as? [String: Any]
        let bodyData = data?["body"] as? [String: Any]
        let songs = ((bodyData?["song"] as? [String: Any])?["list"] as? [[String: Any]] ?? []).filter { $0["mid"] is String }
        func artists(_ song: [String: Any]) -> [String] {
            (song["singer"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        }
        func album(_ song: [String: Any]) -> String? { (song["album"] as? [String: Any])?["name"] as? String }
        func artwork(_ song: [String: Any]) -> String? {
            guard let info = song["album"] as? [String: Any],
                  let mid = (info["mid"] ?? info["albumMID"]) as? String, !mid.isEmpty,
                  mid.utf8.count <= 64, mid.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
            return "https://y.gtimg.cn/music/photo_new/T002M000\(mid).jpg"
        }
        return songs.compactMap { song in
            guard let mid = song["mid"] as? String else { return nil }
            return QQMetadata(id: (song["id"] as? NSNumber)?.intValue, mid: mid,
                title: song["title"] as? String ?? "", artists: artists(song), album: album(song),
                duration: (song["interval"] as? NSNumber)?.doubleValue, cover: artwork(song))
        }
    }

    private static func qqMusic(_ track: Track) async throws -> [LyricsCandidate] {
        let songs = try await qqMetadata(track)
        let matches = await rankedHits(songs, track: track) {
            ($0.title, $0.artists, $0.album, $0.duration)
        }
        var results: [LyricsCandidate] = []
        for song in matches.prefix(3) {
            try Task.checkCancellation()
            let mid = song.mid
            do {
                let response = try await qqLyrics(songID: song.id, mid: mid)
                if let candidate = makeCandidate(source: .qqMusic, id: mid, title: song.title,
                    artists: song.artists, album: song.album,
                    duration: song.duration, response: response, track: track, artworkURL: song.cover) {
                    results.append(candidate)
                }
            } catch { try Task.checkCancellation() }
        }
        return results
    }

    private static func qqLyrics(songID: Int?, mid: String) async throws -> LyricResponse {
        if let songID {
            for requestsQRC in [true, false] {
                do {
                    let payload = try await qqPlayLyricInfo(songID: songID, mid: mid, requestsQRC: requestsQRC)
                    let response = try qqLyricsResponse(payload, base64Encoded: true)
                    guard response.yrc != nil else { return response }
                    // QQ's line timeline may differ from its QRC timeline.
                    // Preserve both so the shared parser can align translations.
                    var fallbackLRC: String?
                    do {
                        let fallback = try await qqPlayLyricInfo(songID: songID, mid: mid, requestsQRC: false)
                        fallbackLRC = try qqLyricsResponse(fallback, base64Encoded: true).lrc?.lyric
                    } catch { try Task.checkCancellation() }
                    return try qqLyricsResponse(payload, base64Encoded: true, fallbackLRC: fallbackLRC)
                } catch { try Task.checkCancellation() }
            }
        }
        let json = try await request("https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg",
            query: ["songmid": mid, "format": "json", "nobase64": "1", "g_tk": "5381", "platform": "yqq"],
            referer: "https://c.y.qq.com/")
        return try qqLyricsResponse(json, base64Encoded: false)
    }

    private static func qqPlayLyricInfo(songID: Int, mid: String, requestsQRC: Bool) async throws -> [String: Any] {
        // Request QRC first, following MeloX's QQ Music client profile.
        let body: [String: Any] = ["comm": ["ct": 11, "cv": "1003006", "uin": 0, "tmeAppID": "qqmusiclight"],
            "req_0": ["module": "music.musichallSong.PlayLyricInfo", "method": "GetPlayLyricInfo",
                      "param": ["songID": songID, "songMID": mid, "crypt": 1, "ct": 19, "cv": 2111,
                                "trans": 1, "roma": 0, "qrc": requestsQRC ? 1 : 0,
                                "qrc_t": 0, "lrc_t": 0, "trans_t": 0, "type": 0]]]
        let data = try JSONSerialization.data(withJSONObject: body)
        let json = try await request("https://u.y.qq.com/cgi-bin/musicu.fcg",
            query: ["data": String(decoding: data, as: UTF8.self)], referer: "https://y.qq.com/")
        guard (json["code"] as? Int) == 0,
              let result = json["req_0"] as? [String: Any], (result["code"] as? Int) == 0,
              let lyrics = result["data"] as? [String: Any] else { throw Failure.invalidResponse }
        return lyrics
    }

    static func qqLyricsResponse(_ json: [String: Any], base64Encoded: Bool,
                                 fallbackLRC: String? = nil) throws -> LyricResponse {
        guard let original = json["lyric"] as? String else { throw Failure.invalidResponse }
        func decoded(_ text: String) -> String? {
            if !base64Encoded { return decodeEntities(text) }
            // QRC remains encrypted hex even when the response says crypt=0.
            if let decoded = QQMusicLyricDecoder.decode(text) { return decoded }
            guard let data = Data(base64Encoded: text), let value = String(data: data, encoding: .utf8) else { return nil }
            return decodeEntities(value)
        }
        guard let lrc = decoded(original) else { throw Failure.invalidResponse }
        // QQ Music marks instrumentals with its own sentence, at "[00:00:00]".
        if isQQInstrumental(lrc) { return instrumentalResponse() }
        let translation = (json["trans"] as? String).flatMap(decoded).map { text in
            text.components(separatedBy: .newlines).filter { line in
                line.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines) != "//"
            }.joined(separator: "\n")
        }
        let yrc = QRCLyricNormalizer.normalize(lrc)
        if !yrc.isEmpty {
            let lines = LyricsParser.parseYRC(yrc)
            guard lines.contains(where: { $0.words?.isEmpty == false }) else { throw Failure.invalidResponse }
            let generatedLRC = lines.map { line in
                let milliseconds = Int((line.time * 1000).rounded())
                return String(format: "[%02d:%02d.%03d]%@", milliseconds / 60000,
                              milliseconds / 1000 % 60, milliseconds % 1000, line.text)
            }.joined(separator: "\n")
            return try response(lrc: fallbackLRC ?? generatedLRC, translation: translation, yrc: yrc)
        }
        return try response(lrc: lrc, translation: translation)
    }

    private static func decodeEntities(_ text: String) -> String {
        var value = text
        for (entity, replacement) in [("&#39;", "'"), ("&apos;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: entity, with: replacement)
        }
        return value
    }

    static func isQQInstrumental(_ lyric: String) -> Bool {
        let lines = lyric.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.count <= 10 && lines.contains { $0.contains("没有填词的纯音乐") || $0.contains("纯音乐，请欣赏") }
    }

    private static func kugou(_ track: Track) async throws -> [LyricsCandidate] {
        let json = try await request("https://lyrics.kugou.com/search", query: ["ver": "1", "man": "yes", "client": "pc",
            "keyword": LyricsTitle.searchKeyword(for: track), "duration": String(track.durationMS)])
        let matches = await rankedHits(json["candidates"] as? [[String: Any]] ?? [], track: track) {
            ($0["song"] as? String ?? "", [$0["singer"] as? String ?? ""], nil,
            (($0["duration"] as? NSNumber)?.doubleValue).map { $0 / 1000 })
        }.map { ($0, false) }
        var results: [LyricsCandidate] = []
        for (item, byHash) in matches.prefix(3) {
            try Task.checkCancellation()
            guard let id = item["id"] as? String, let key = item["accesskey"] as? String else { continue }
            let title = byHash ? track.name : item["song"] as? String ?? ""
            let artists = byHash ? track.artists.map(\.name) : [item["singer"] as? String ?? ""]
            let duration = ((item["duration"] as? NSNumber)?.doubleValue).map { $0 / 1000 }
            do {
                // Kugou flags instrumentals on the candidate; their lyric files
                // are often user uploads of unrelated prose, so never read them.
                let response: LyricResponse
                if item["language"] as? String == "纯音乐" {
                    response = instrumentalResponse()
                } else {
                    let download = try await request("https://lyrics.kugou.com/download", query: ["ver": "1", "client": "pc", "id": id,
                        "accesskey": key, "fmt": "krc", "charset": "utf8"])
                    guard let content = download["content"] as? String else { continue }
                    response = try decodeKRC(content)
                }
                if let candidate = makeCandidate(source: .kugou, id: id, title: title, artists: artists, album: nil,
                    duration: duration, response: response, track: track, matchedByID: byHash) {
                    results.append(candidate)
                }
            } catch { try Task.checkCancellation() }
        }
        return results
    }

    static func decodeKRC(_ content: String) throws -> LyricResponse {
        guard let data = Data(base64Encoded: content), data.starts(with: [0x6b, 0x72, 0x63, 0x31]) else { throw Failure.invalidResponse }
        let key: [UInt8] = [0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47, 0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69]
        let compressed = data.dropFirst(4).enumerated().map { $0.element ^ key[$0.offset % key.count] }
        var output = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
        var size = uLongf(output.count)
        let status = compressed.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { out in uncompress(out.baseAddress!, &size, input.baseAddress!, uLong(compressed.count)) }
        }
        guard status == Z_OK, let text = String(bytes: output.prefix(Int(size)), encoding: .utf8) else { throw Failure.invalidResponse }
        return try parseKRC(text)
    }

    static func parseKRC(_ text: String) throws -> LyricResponse {
        let translations = krcTranslations(text)
        var lrc: [String] = [], yrc: [String] = [], translatedLRC: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\u{feff}", with: "")
            guard let head = line.firstMatch(of: #/^\[(\d+),(\d+)\]/#), let start = Int(head.output.1) else { continue }
            let words = line.matches(of: #/<(\d+),(\d+),\d+>(.*?)(?=<\d+,\d+,\d+>|$)/#)
            guard !words.isEmpty else { continue }
            let plain = words.map { String($0.output.3) }.joined()
            let timestamp = String(format: "[%02d:%02d.%03d]", start / 60000, start / 1000 % 60, start % 1000)
            // KRC translations align by lyric-line index, including empty or
            // “//” placeholders. Never compact them before matching timestamps.
            let lineIndex = lrc.count
            if lineIndex < translations.count,
               let translation = translations[lineIndex], !translation.isEmpty, translation != "//" {
                translatedLRC.append(timestamp + translation)
            }
            lrc.append(timestamp + plain)
            let timed = words.compactMap { word -> String? in
                guard let offset = Int(word.output.1), offset <= Int.max - start else { return nil }
                return "(\(start + offset),\(word.output.2),0)\(word.output.3)"
            }
            guard timed.count == words.count else { continue }
            yrc.append("[\(start),\(head.output.2)]\(timed.joined())")
        }
        return try response(lrc: lrc.joined(separator: "\n"),
                            translation: translatedLRC.isEmpty ? nil : translatedLRC.joined(separator: "\n"),
                            yrc: yrc.joined(separator: "\n"))
    }

    private static func krcTranslations(_ text: String) -> [String?] {
        guard let tag = text.range(of: "[language:"),
              let end = text[tag.upperBound...].firstIndex(of: "]"),
              let data = Data(base64Encoded: String(text[tag.upperBound..<end])),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]],
              // Type 0 contains pronunciation; type 1 contains translations.
              let translation = content.first(where: { ($0["type"] as? Int) == 1 }),
              let rows = translation["lyricContent"] as? [Any] else { return [] }
        return rows.map { row in
            ((row as? [Any])?.first as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
