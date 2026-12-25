import Foundation

/// Independent app playback boundary. Metadata matches never become playable remote tracks.
enum LocalPlaybackAdmission {
    static func accepts(_ track: Track) -> Bool {
        LocalMusicLibrary.isLocal(track)
    }

    static func acceptsQueue(_ tracks: [Track]) -> Bool {
        !tracks.isEmpty && tracks.allSatisfy(accepts)
    }

    static func acceptsAsset(_ url: URL, track: Track, remoteURL: URL?) -> Bool {
        accepts(track) && url.isFileURL && remoteURL == nil
    }
}
