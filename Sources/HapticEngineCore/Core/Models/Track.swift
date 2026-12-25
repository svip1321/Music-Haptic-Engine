import Foundation

struct ArtistRef: Codable, Hashable, Identifiable {
    let id: Int
    let name: String

    init(id: Int, name: String) {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
    }
}

struct AlbumRef: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let picUrl: String?

    init(id: Int, name: String, picUrl: String?) {
        self.id = id
        self.name = name
        self.picUrl = picUrl
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        picUrl = try? c.decode(String.self, forKey: .picUrl)
    }
}

/// A unified track model that decodes both the "v3" song shape (`ar`/`al`/`dt`)
/// and the legacy shape (`artists`/`album`/`duration`).
struct Track: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let localRelativePath: String?
    private var providerRecordingISRC: String? = nil

    var recordingISRC: String? { providerRecordingISRC }
    let artists: [ArtistRef]
    private(set) var album: AlbumRef
    let durationMS: Int
    let alias: [String]
    let transNames: [String]
    let trackNo: Int
    let disc: String?

    func withArtwork(_ url: String?) -> Self {
        var result = self
        result.album = AlbumRef(id: album.id, name: album.name, picUrl: url)
        return result
    }

    /// The platform this song comes from.
    var provider: MusicProvider { .netease }
    var artistNames: String { artists.map(\.name).joined(separator: " / ") }
    var duration: TimeInterval { TimeInterval(durationMS) / 1000 }
    var subtitle: String? { transNames.first ?? alias.first }

    private enum CodingKeys: String, CodingKey {
        case id, name, localRelativePath
        case isrc, upperISRC = "ISRC"
        case ar, artists
        case al, album
        case dt, duration
        case alia, alias
        case tns, no, cd
    }

    init(localID: Int, relativePath: String, title: String, artists: [ArtistRef], albumName: String, seconds: TimeInterval) {
        id = localID
        name = title

        localRelativePath = relativePath
        self.artists = artists
        album = AlbumRef(id: 0, name: albumName, picUrl: nil)
        durationMS = Int((seconds * 1_000).rounded())
        alias = []
        transNames = []


        trackNo = 0
        disc = nil



    }

    /// Search projection only: preserve the displayed title, file, and queue identity.
    var localLyricsLookupTrack: Self {
        guard let localRelativePath else { return self }
        let title = LyricsTitle.localLookupTitle(name)
        guard title != name else { return self }
        return Self(localID: id, relativePath: localRelativePath, title: title, artists: artists,
                    albumName: album.name, seconds: duration)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        localRelativePath = try c.decodeIfPresent(String.self, forKey: .localRelativePath)
        artists = (try? c.decode([ArtistRef].self, forKey: .ar))
            ?? (try? c.decode([ArtistRef].self, forKey: .artists)) ?? []
        album = (try? c.decode(AlbumRef.self, forKey: .al))
            ?? (try? c.decode(AlbumRef.self, forKey: .album))
            ?? AlbumRef(id: 0, name: "", picUrl: nil)
        durationMS = (try? c.decode(Int.self, forKey: .dt))
            ?? (try? c.decode(Int.self, forKey: .duration)) ?? 0
        alias = (try? c.decode([String].self, forKey: .alia))
            ?? (try? c.decode([String].self, forKey: .alias)) ?? []
        transNames = (try? c.decode([String].self, forKey: .tns)) ?? []


        trackNo = (try? c.decode(Int.self, forKey: .no)) ?? 0
        disc = try? c.decode(String.self, forKey: .cd)



        providerRecordingISRC = RecordingISRC.validated((try? c.decode(String.self, forKey: .isrc))
                                                          ?? (try? c.decode(String.self, forKey: .upperISRC)))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)

        try c.encodeIfPresent(localRelativePath, forKey: .localRelativePath)
        try c.encodeIfPresent(providerRecordingISRC, forKey: .isrc)
        try c.encode(artists, forKey: .ar)
        try c.encode(album, forKey: .al)
        try c.encode(durationMS, forKey: .dt)
        try c.encode(alias, forKey: .alia)
        try c.encode(transNames, forKey: .tns)


        try c.encode(trackNo, forKey: .no)
        try c.encodeIfPresent(disc, forKey: .cd)



    }
}

