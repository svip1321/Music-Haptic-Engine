import Foundation
import Testing
@testable import HapticEngineCore

@Suite struct DurableManualCacheTests {
    @Test func separateStoreSurvivesOrdinaryClearReopenAndExactIndividualRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manual-retention-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = AudioCache(cacheDirectory: root.appendingPathComponent("ordinary"))
        let manualPath = root.appendingPathComponent("manual")
        let durable = AudioCache(cacheDirectory: manualPath, retainsUntilRemoval: true)
        let transient = try await temporary.beginWrite(trackID: 1, requestedQuality: "exhigh", servedQuality: "exhigh",
                                                       source: .netease, fileExtension: "mp3", maximumSizeMB: 1)
        try Data(repeating: 11, count: 32).write(to: transient.partialFileURL)
        guard case .retained(_, let temporaryLease) = try await temporary.commitAndRetain(transient, byteCount: 32,
                                                                                          contentType: "audio/mpeg") else {
            Issue.record("Expected ordinary cache fixture to be retained"); return
        }
        try await temporary.release(temporaryLease)
        let wanted = try await write(trackID: 1, into: durable)
        try await temporary.clear()
        try await durable.clear()
        #expect(try await temporary.cachedTrackIDs().isEmpty)
        let reopened = AudioCache(cacheDirectory: manualPath, retainsUntilRemoval: true)
        #expect(try await reopened.cachedTrackIDs() == [1])
        #expect(try manualPath.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try await reopened.acquireExplicitFile(trackID: 1, quality: "exhigh",
            accountScope: "other:789", fileName: wanted.metadata.fileName) == nil)
        #expect(try await reopened.acquireExplicitFile(trackID: 1, quality: "exhigh",
            accountScope: "netease:123", fileName: "wrong-generation.mp3") == nil)
        let (entry, lease) = try #require(try await reopened.acquireExplicitFile(trackID: 1, quality: "exhigh",
            accountScope: "netease:123", fileName: wanted.metadata.fileName))
        try await reopened.removeExplicitFile(trackID: 1, quality: "exhigh", accountScope: "netease:123",
                                              fileName: wanted.metadata.fileName)
        #expect(try await reopened.cachedTrackIDs().isEmpty)
        #expect(FileManager.default.fileExists(atPath: entry.fileURL.path))
        try await reopened.release(lease)
        #expect(!FileManager.default.fileExists(atPath: entry.fileURL.path))
    }

    @Test func onlineCapZeroDoesNotBlockManualOrEvictExistingSongs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manual-quota-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let durable = AudioCache(cacheDirectory: root, retainsUntilRemoval: true)
        _ = try await write(trackID: 1, into: durable, size: 600_000)
        try await durable.enforce(maximumSizeMB: 0)
        let second = try await durable.beginManualWrite(trackID: 2, quality: "exhigh", accountScope: "netease:123",
                                                       format: "mp3", requestedAt: .now)
        try Data(repeating: 11, count: 600_000).write(to: second.partialFileURL)
        let outcome = try await durable.commitAndRetain(second, byteCount: 600_000, contentType: "audio/mpeg")
        guard case .retained(let entry, let lease) = outcome else { Issue.record("Online cap blocked a manual song"); return }
        #expect(entry.metadata.byteCount == 600_000)
        try await durable.release(lease)
        try await durable.enforce(maximumSizeMB: 0)
        #expect(try await durable.cachedTrackIDs() == [1, 2])
        let first = try await durable.promotableEntry(trackID: 1, quality: "exhigh", accountScope: "netease:123")
        #expect(first?.metadata.byteCount == 600_000)
        #expect(try await durable.usage().bytes >= 1_200_000)
        let transient = AudioCache(cacheDirectory: root.appendingPathComponent("temporary"))
        let ordinary = try await transient.beginWrite(trackID: 2, requestedQuality: "exhigh", servedQuality: "exhigh",
                                                       source: .netease, fileExtension: "mp3", maximumSizeMB: 0)
        try Data(repeating: 11, count: 600_000).write(to: ordinary.partialFileURL)
        guard case .rejectedForCurrentLimit = try await transient.commitAndRetain(ordinary, byteCount: 600_000, contentType: "audio/mpeg")
        else { Issue.record("Ordinary cache incorrectly ignored its disabled quota"); return }
    }

    private func write(trackID: Int, into store: AudioCache, size: Int = 32) async throws -> AudioCacheEntry {
        let session = try await store.beginManualWrite(trackID: trackID, quality: "exhigh", accountScope: "netease:123",
                                                       format: "mp3", requestedAt: .now)
        try Data(repeating: 11, count: size).write(to: session.partialFileURL)
        switch try await store.commitAndRetain(session, byteCount: Int64(size), contentType: "audio/mpeg") {
        case .retained(let entry, let lease):
            try await store.release(lease)
            return entry
        default: throw CocoaError(.fileWriteOutOfSpace)
        }
    }
}

