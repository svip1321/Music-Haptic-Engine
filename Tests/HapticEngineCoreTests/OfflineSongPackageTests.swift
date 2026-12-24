import CryptoKit
import Foundation
import Testing
@testable import HapticEngineCore

@Suite("Per-song Downloads export")
struct OfflineSongPackageTests {
    @Test(arguments: OfflineAudioFormat.allCases)
    func storesRealAudioWithSafeSidecars(_ format: OfflineAudioFormat) async throws {
        let fixture = try OfflineAudioFixture(format)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("song-package-\(UUID())")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let storage = root.appendingPathComponent("private", isDirectory: true)
        let store = OfflineStore(directory: storage, minimumFreeBytes: 0, exportDirectory: downloads)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("input.\(format.rawValue)")
        try fixture.data.write(to: source)
        let id = fixture.descriptor.identity.id
        try await store.importDownload(at: source, descriptor: fixture.descriptor, displayName: "../Artist / Song")
        let reopened = OfflineStore(directory: storage, minimumFreeBytes: 0, exportDirectory: downloads)
        let lease = try #require(try await reopened.acquire(accountScope: "test-account", trackID: 1, preferredQuality: "exhigh"))
        let folder = lease.url.deletingLastPathComponent()
        #expect(folder.deletingLastPathComponent().standardizedFileURL.path == downloads.standardizedFileURL.path)
        #expect(lease.url.pathExtension == format.rawValue)
        #expect(try Data(contentsOf: lease.url) == fixture.data)
        let lyrics = Data("[00:10.00]test\n".utf8)
        let lrc = lease.url.deletingPathExtension().appendingPathExtension("lrc")
        try await reopened.writeExportSidecars(id: id, lrc: lyrics, artwork: nil)
        #expect(try Data(contentsOf: lrc) == lyrics)
        try await reopened.writeExportSidecars(id: id, lrc: Data("ignored".utf8), artwork: nil)
        #expect(try Data(contentsOf: lrc) == lyrics)
        let privateNote = folder.appendingPathComponent("keep-this.txt")
        try Data("user content".utf8).write(to: privateNote)
        try await reopened.remove(id: id)
        #expect(fm.fileExists(atPath: lease.url.path))
        try await reopened.release(lease)
        #expect(!fm.fileExists(atPath: lease.url.path))
        #expect(!fm.fileExists(atPath: lrc.path))
        #expect(fm.fileExists(atPath: privateNote.path))
    }

    @Test func movedFolderAndReplacementSymlinkAreNeverDeleted() async throws {
        let fixture = try OfflineAudioFixture()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("moved-download-\(UUID())")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let storage = root.appendingPathComponent("private", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let input = root.appendingPathComponent("input.mp3")
        try fixture.data.write(to: input)
        let store = OfflineStore(directory: storage, minimumFreeBytes: 0, exportDirectory: downloads)
        try await store.importDownload(at: input, descriptor: fixture.descriptor)
        let lease = try #require(try await store.acquire(accountScope: "test-account", trackID: 1, preferredQuality: "exhigh"))
        try await store.release(lease)
        let original = lease.url.deletingLastPathComponent()
        let moved = root.appendingPathComponent("User kept music")
        try fm.moveItem(at: original, to: moved)
        try fm.createSymbolicLink(at: original, withDestinationURL: moved)
        try await store.remove(id: fixture.descriptor.identity.id)
        #expect(try Data(contentsOf: moved.appendingPathComponent(lease.url.lastPathComponent)) == fixture.data)
        #expect(try fm.destinationOfSymbolicLink(atPath: original.path) == moved.path)
    }

    @Test func manualSavedFileRemainsAccountScopedAndAcquiresOnlyTheExactAsset() async throws {
        let fixture = try OfflineAudioFixture()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("scoped-manual-download-\(UUID())")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let storage = root.appendingPathComponent("private", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.mp3")
        try fixture.data.write(to: source)
        let descriptor = OfflineAudioDescriptor(identity: .init(accountScope: "netease:123", trackID: 1,
            source: OfflineAudioIdentity.manualSavedSource, quality: "exhigh", format: .mp3,
            contentMD5: fixture.descriptor.identity.contentMD5), byteCount: fixture.descriptor.byteCount, duration: 3)
        let store = OfflineStore(directory: storage, minimumFreeBytes: 0, exportDirectory: downloads)
        try await store.importDownload(at: source, descriptor: descriptor)
        #expect(try await store.adoptScope("device").isEmpty)
        let reopened = OfflineStore(directory: storage, minimumFreeBytes: 0, exportDirectory: downloads)
        #expect(try await reopened.acquireManualCache(assetID: descriptor.identity.id, trackID: 1, accountScope: "device", quality: "exhigh") == nil)
        #expect(try await reopened.acquireManualCache(assetID: descriptor.identity.id, trackID: 1, accountScope: "netease:456", quality: "exhigh") == nil)
        #expect(try await reopened.acquireManualCache(assetID: descriptor.identity.id, trackID: 2, accountScope: "netease:123", quality: "exhigh") == nil)
        #expect(try await reopened.acquireManualCache(assetID: descriptor.identity.id, trackID: 1, accountScope: "netease:123", quality: "lossless") == nil)
        let lease = try #require(try await reopened.acquireManualCache(assetID: descriptor.identity.id, trackID: 1, accountScope: "netease:123", quality: "exhigh"))
        #expect(try Data(contentsOf: lease.url) == fixture.data)
        #expect(lease.url.deletingLastPathComponent().deletingLastPathComponent().path == downloads.path)
        try await reopened.release(lease)
    }

    @Test func oldFlatDownloadRemainsPlayableAndIsNotMigrated() async throws {
        let fixture = try OfflineAudioFixture()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("flat-download-\(UUID())")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let storage = root.appendingPathComponent("private", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: storage, withIntermediateDirectories: true)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        let name = "Legacy - \(UUID())"
        let old = downloads.appendingPathComponent("\(name).mp3")
        try fixture.data.write(to: old)
        var record = OfflineAudioRecord(descriptor: fixture.descriptor)
        record.state = .complete
        record.exportedName = name
        record.exportedFileNumber = (try fm.attributesOfItem(atPath: old.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        try OfflineAudioDatabase(url: storage.appendingPathComponent("index.sqlite")).save(record)
        let store = OfflineStore(directory: storage, minimumFreeBytes: 0, exportDirectory: downloads)
        let lease = try #require(try await store.acquire(accountScope: "test-account", trackID: 1, preferredQuality: "exhigh"))
        #expect(lease.url.standardizedFileURL.path == old.standardizedFileURL.path)
        try await store.writeExportSidecars(id: record.id, lrc: Data("[00:01.00]old".utf8), artwork: nil)
        #expect(!fm.fileExists(atPath: old.deletingPathExtension().appendingPathExtension("lrc").path))
        try await store.release(lease)
    }
}

