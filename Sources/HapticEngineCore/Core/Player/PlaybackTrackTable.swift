import Foundation

enum LocalPlaybackStateError: LocalizedError { case invalidRecord }

struct PlaybackTrackTable {
    private(set) var tracks: [Track] = []
    private var references: [Track: Int] = [:]

    mutating func reference(for track: Track) -> Int {
        if let index = references[track] { return index }
        let index = tracks.count
        references[track] = index
        tracks.append(track)
        return index
    }
}

extension Array where Element == Track {
    func referencedTrack(at index: Int) throws -> Track {
        guard indices.contains(index) else { throw LocalPlaybackStateError.invalidRecord }
        return self[index]
    }
}
