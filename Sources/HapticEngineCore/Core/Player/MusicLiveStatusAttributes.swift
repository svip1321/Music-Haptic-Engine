#if os(iOS)
import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct MusicLiveStatusAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case downloading, downloaded, cancelled, aligned, failed, alignmentFailed, alignmentCancelled, playQueued, alignmentQueued }
        var phase: Phase
        var percent: Int?
        var remaining: Int
        var detail: String?
    }
}
#endif
