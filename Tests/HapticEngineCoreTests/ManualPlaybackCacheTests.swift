import Foundation
import Testing
@testable import HapticEngineCore

@Suite struct ManualPlaybackCacheTests {
    private func track() throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(#"{"id":9,"name":"Test Song","ar":[{"id":1,"name":"Artist"}],"al":{"id":1,"name":"Album"},"dt":5000}"#.utf8))
    }

    private func stream(_ change: [String: Any] = [:]) throws -> SongURLData {
        var media: [String: Any] = ["id":9, "code":200, "url":"https://example.invalid/video.m4a",
                                   "size":24000, "type":"m4a", "level":"exhigh",
                                   "md5":"aa998877665544332211ffeeddbbcc00"]
        media.merge(change) { _, next in next }
        return try JSONDecoder().decode(SongURLData.self, from: JSONSerialization.data(withJSONObject: media))
    }

    @Test func usesKnownFullPlaybackBytesWithoutChangingFormat() throws {
        let resource = try ManualPlaybackCache.validatedResource(track: track(), tier: .exhigh,
            accountScope: "test", stream: stream())
        #expect(resource.descriptor.identity.format == .m4a)
        #expect(resource.descriptor.identity.quality == "exhigh")
        #expect(resource.descriptor.byteCount == 24000)
        #expect(resource.descriptor.identity.accountScope == "test")
    }

    @Test func rejectsPreviewProtectedWrongTrackUnknownDigestAndWrongQuality() throws {
        let testTrack = try track()
        for patch: [String: Any] in [
            ["freeTrialInfo":["start":0,"end":10]], ["type":"ncm"], ["id":100],
            ["level":"standard"], ["md5":NSNull()], ["size":0], ["size":24001], ["code":403]
        ] {
            let answer = try stream(patch)
            #expect(throws: ManualPlaybackCache.Failure.self) {
                try ManualPlaybackCache.validatedResource(track: testTrack, tier: .exhigh,
                    accountScope: "test", stream: answer)
            }
        }
    }

    @Test @MainActor func highestUsesProviderOrderNotAnImplicitDowngrade() async throws {
        let recording = try track()
        #expect(ManualPlaybackCache.tiers(upTo: .hires).first == .hires)
        #expect(!ManualPlaybackCache.tiers(upTo: .hires).contains(.jymaster))
        var requests: [AudioQuality] = []
        let selected = try await ManualPlaybackCache.resolveHighestEligible(track: recording,
            candidates: [.lossless, .exhigh, .standard], accountScope: "test") { requested in
                requests.append(requested)
                return try stream()
            }
        #expect(requests == [.lossless, .exhigh])
        #expect(selected.descriptor.identity.quality == "exhigh")
        requests = []
        await #expect(throws: URLError.self) {
            try await ManualPlaybackCache.resolveHighestEligible(track: recording,
                candidates: [.lossless, .exhigh], accountScope: "test") { requested in
                    requests.append(requested)
                    if requested == .lossless { throw URLError(.timedOut) }
                    return try stream()
                }
        }
        #expect(requests == [.lossless])
    }

    @Test func clearWinsPendingNetworkReceiptAndSurvivesReopen() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("manual-cache-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = Date().addingTimeInterval(-60)
        let cache = AudioCache(cacheDirectory: dir)
        try await cache.clear()
        _ = try await cache.usage()
        let reopened = AudioCache(cacheDirectory: dir, retainsUntilRemoval: true)
        await #expect(throws: ManualPlaybackCache.Failure.self) {
            try await reopened.beginManualWrite(trackID: 9, quality: "exhigh", accountScope: "test",
                format: "m4a", requestedAt: old)
        }
        let retry = try await reopened.beginManualWrite(trackID: 9, quality: "exhigh", accountScope: "test",
            format: "m4a", requestedAt: Date().addingTimeInterval(30))
        try await reopened.discard(retry)
    }
}

