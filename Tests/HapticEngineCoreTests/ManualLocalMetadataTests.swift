import Foundation
import Testing
@testable import HapticEngineCore

@Suite struct ManualLocalMetadataTests {
    private func track(id: Int) throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data("""
          {"id":\(id),"name":"Local fixture","dt":7000,"al":{"id":1,"name":"Test","picUrl":"https://example.invalid/\(id).png"}}
          """.utf8))
    }

    @Test func retainedCoverAndRealYRCStayScopedAcrossRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("manual-display-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try track(id: 7)
        let different = try track(id: 8)
        let url = try #require(original.album.picUrl.flatMap(URL.init(string:)))
        let art = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a5XkAAAAASUVORK5CYII="))
        let timing = "[1000,1400](1000,600,0)Sing (1600,800,0)now"
        let lyric = try JSONDecoder().decode(LyricResponse.self, from: JSONSerialization.data(withJSONObject: ["yrc":["lyric": timing]]))
        let writer = OfflineMetadataStore(directory: directory)
        try await writer.save(track: original, scope: "netease:81")
        try await writer.saveArtwork(art, url: url, scope: "netease:81")
        try await writer.saveManualLyrics(.init(source: .netease, response: lyric), for: original, scope: "netease:81")
        // Older saved-download migration must not move this row or its files.
        try await writer.adoptScopes(into: DownloadManager.scope, excluding: ["netease:81"])
        let reopened = OfflineMetadataStore(directory: directory)
        #expect(await reopened.manualArtwork(for: original, scope: "netease:81") == art)
        #expect(await reopened.manualArtwork(for: different, scope: "netease:81") == nil)
        #expect(await reopened.manualArtwork(for: original, scope: "netease:82") == nil)
        #expect(await reopened.savedLyrics(for: original, scope: "netease:82") == nil)
        #expect(await reopened.savedLyrics(for: original, scope: DownloadManager.scope) == nil)
        let stored = try #require(await reopened.savedLyrics(for: original, scope: "netease:81"))
        #expect(stored.response.yrc?.lyric == timing)
        #expect(OfflineMetadataStore.exportLRC(stored.response, track: original).map { String(decoding: $0, as: UTF8.self) } == "[00:01.00]Sing now")
    }

    @Test func unauthorizedHydrationDoesNotCreateMetadata() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("manual-no-display-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OfflineMetadataStore(directory: dir)
        let selected = try track(id: 9)
        await store.hydrateManualLocalMetadata(for: selected, scope: "netease:81", isAuthorized: { false })
        #expect(await store.manualArtwork(for: selected, scope: "netease:81") == nil)
        #expect(await store.savedLyrics(for: selected, scope: "netease:81") == nil)
    }
}

