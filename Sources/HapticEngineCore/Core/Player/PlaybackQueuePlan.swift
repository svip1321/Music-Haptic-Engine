import Foundation
enum PlaySource: Codable, Equatable {
    case none
    // Old source classifications are metadata only. Never reactivate them.
    init(from decoder: Decoder) throws { self = .none }
    func encode(to encoder: Encoder) throws {
        struct None: Encodable { let none = Empty(); struct Empty: Encodable {} }
        try None().encode(to: encoder)
    }
}
struct PlaybackQueueCandidate: Equatable {
    enum Origin: Equatable { case inserted(Int), queue(Int) }
    let track: Track
    let origin: Origin
}

enum PlaybackQueuePlan {
    /// Commits the edited future order into one queue. Priority entries become
    /// ordinary queue entries so dragging across that boundary changes playback
    /// order too. The current song, history, and undisplayed tail stay intact.
    static func reorderingUpcoming(queue: [Track], currentIndex: Int, inserted: [Track],
                                   from offsets: IndexSet, to destination: Int) -> [Track]? {
        guard queue.indices.contains(currentIndex), !offsets.isEmpty else { return nil }
        let future = inserted + Array(queue.dropFirst(currentIndex + 1))
        guard offsets.allSatisfy({ future.indices.contains($0) }),
              (0...future.count).contains(destination) else { return nil }
        let moving = offsets.map { future[$0] }
        var reordered = future.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let insertion = destination - offsets.filter { $0 < destination }.count
        reordered.insert(contentsOf: moving, at: insertion)
        return Array(queue.prefix(currentIndex + 1)) + reordered
    }

    /// One bounded pass through the actual order. The original queue is never
    /// sorted or filtered to produce an offline view of it.
    static func next(queue: [Track], currentIndex: Int, inserted: [Track], repeatAll: Bool, limit: Int = .max) -> [PlaybackQueueCandidate] {
        guard limit > 0 else { return [] }
        var result = inserted.prefix(limit).enumerated().map { PlaybackQueueCandidate(track: $0.element, origin: .inserted($0.offset)) }
        let start = min(queue.count, max(0, currentIndex + 1))
        for index in queue.indices.dropFirst(start).prefix(limit - result.count) {
            result.append(.init(track: queue[index], origin: .queue(index)))
        }
        if repeatAll, queue.indices.contains(currentIndex) {
            for index in (0...currentIndex).prefix(limit - result.count) {
                result.append(.init(track: queue[index], origin: .queue(index)))
            }
        }
        return result
    }
}


enum PlaybackAdvancePlan {
    enum Next: Equatable {
        case playNext
        case queue(index: Int)
        case endOfQueue, idle
    }
    static func next(queueCount: Int, currentIndex: Int, hasPlayNext: Bool, repeatMode: RepeatMode) -> Next {
        if hasPlayNext { return .playNext }
        guard queueCount > 0 else { return .idle }
        let index = currentIndex + 1
        if index < queueCount { return .queue(index: index) }
        guard repeatMode == .all else { return .endOfQueue }
        return .queue(index: 0)
    }
    static func previousIndex(queueCount: Int, currentIndex: Int, repeatMode: RepeatMode) -> Int? {
        guard queueCount > 0 else { return nil }
        let index = currentIndex - 1
        if index >= 0 { return index }
        guard repeatMode == .all, queueCount > 1 else { return nil }
        return queueCount - 1
    }
}
