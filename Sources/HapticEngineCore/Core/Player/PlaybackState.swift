import Foundation

/// Local checkpoints write one complete session. Pre-session files are read only
/// for migration; their queue is never written alongside the current format.
struct PlaybackState: Codable {
    /// Last confirmed badge, independent of a loaded audio engine or stream URL.
    enum AudioQualityBadge: Codable, Equatable {
        case quality(String)
        case externalSource
    }

    let audioQualityBadge: AudioQualityBadge?
    let session: PlaybackSession?
    let savedAt: Date?
    let legacy: Legacy?

    struct Legacy: Decodable {
        let queue: [Track]
        let currentID: Int?
        let shuffle: Bool
        let queueOrder: String?
    }

    init(session: PlaybackSession?, audioQualityBadge: AudioQualityBadge? = nil) {
        self.audioQualityBadge = audioQualityBadge
        self.session = session
        self.savedAt = Date()

        legacy = nil
    }

    private enum CodingKeys: String, CodingKey {
        case session, queue, audioQualityBadge, savedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        audioQualityBadge = try container.decodeIfPresent(AudioQualityBadge.self, forKey: .audioQualityBadge)
        savedAt = try? container.decode(Date.self, forKey: .savedAt)
        session = try? container.decode(PlaybackSession.self, forKey: .session)

        legacy = session == nil && container.contains(.queue) ? try Legacy(from: decoder) : nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(audioQualityBadge, forKey: .audioQualityBadge)
        try container.encodeIfPresent(session, forKey: .session)
        try container.encodeIfPresent(savedAt, forKey: .savedAt)

    }
}

/// Small atomic fallback independent of queue decoding and delayed full checkpoints.
struct LocalResumeCheckpoint: Codable, Equatable {
    let track: Track
    let progress: TimeInterval
    let savedAt: Date
    init(track: Track, progress: TimeInterval, savedAt: Date = Date()) {
        self.track = track
        self.progress = progress.isFinite ? max(0, progress) : 0
        self.savedAt = savedAt
    }
    var isLocal: Bool { LocalPlaybackAdmission.accepts(track) }
    func session() -> PlaybackSession {
        PlaybackSession(queue: [track], orderedQueue: [track], currentIndex: 0,
                        currentTrack: track, playNext: [], source: .none, repeatMode: "off",
                        shuffled: false, progress: progress)
    }
    /// Salvage a local current track even if a previous queue/source schema is invalid.
    static func recover(from data: Data) -> LocalResumeCheckpoint? {
        struct Envelope: Decodable {
            struct Session: Decodable {
                let tracks: [Track]
                let currentTrack: Int
                let progress: Double?
            }
            let session: Session?
            let savedAt: Date?
        }
        guard let envelope=try? JSONDecoder().decode(Envelope.self,from:data),
              let session=envelope.session,session.tracks.indices.contains(session.currentTrack) else {return nil}
        let record=Self(track:session.tracks[session.currentTrack],progress:session.progress ?? 0,
                        savedAt:envelope.savedAt ?? .distantPast)
        return record.isLocal ? record : nil
    }
}
