import Darwin
import Foundation

/// Downloaded audio on disk plus the SQLite index that describes it. Every
/// file arrives whole from a finished transfer, is verified in a staging
/// directory and only then becomes playable.
actor OfflineStore {
    static let shared = OfflineStore(
        directory: HapticEnginePaths.applicationSupport.appendingPathComponent("Offline", isDirectory: true),
        exportDirectory: defaultExportDirectory
    )
    private static var defaultExportDirectory: URL? {
        #if os(iOS)
        return URL.documentsDirectory.appendingPathComponent(LocalMusicLibrary.downloadFolderName, isDirectory: true)
        #else
        return nil
        #endif
    }

    nonisolated let directory: URL
    private let exportDirectory: URL?
    private let minimumFreeBytes: Int64
    private var database: OfflineAudioDatabase?
    /// Assets whose file is being moved into place, so two transfers of the
    /// same asset cannot race each other.
    private var importing: Set<String> = []
    private var leases: [UUID: String] = [:]
    private var validating: Set<String> = []
    private var downloadReservations: [String: Int64] = [:]
    private let validateAudio: @Sendable (URL, OfflineAudioDescriptor) async throws -> Void
    private let freeSpace: @Sendable (URL) throws -> Int64

    init(directory: URL, minimumFreeBytes: Int64? = nil, exportDirectory: URL? = nil,
         validateAudio: @escaping @Sendable (URL, OfflineAudioDescriptor) async throws -> Void = { url, descriptor in
             try await Task.detached(priority: .utility) { try OfflineAudioValidator.validate(url: url, descriptor: descriptor) }.value
         },
         freeSpace: @escaping @Sendable (URL) throws -> Int64 = { url in
             let values = try FileManager.default.attributesOfFileSystem(forPath: url.path)
             guard let free = values[.systemFreeSize] as? NSNumber else { throw OfflineAudioError.insufficientSpace }
             return free.int64Value
         }) {
        self.directory = directory
        self.exportDirectory = exportDirectory
        self.validateAudio = validateAudio
        self.freeSpace = freeSpace
        #if os(macOS)
        self.minimumFreeBytes = minimumFreeBytes ?? 2_000_000_000
        #else
        self.minimumFreeBytes = minimumFreeBytes ?? 1_000_000_000
        #endif
    }

    func record(id: String) throws -> OfflineAudioRecord? { try preparedDatabase().record(id: id) }

    /// Every song that still has audio here, or is about to; their metadata
    /// stays on disk while everything else is pruned.
    func metadataTrackIDs() throws -> [String: Set<Int>] {
        var result: [String: Set<Int>] = [:]
        for record in try preparedDatabase().allRecords() where record.state != .deleting {
            result[record.descriptor.identity.accountScope, default: []].insert(record.descriptor.identity.trackID)
        }
        return result
    }

    func storageFiles() throws -> [AudioStorageFile] {
        try preparedDatabase().allRecords().flatMap { record in
            [AudioStorageFile(url: audioURL(record)), AudioStorageFile(url: stagingURL(record), isStaging: true)]
        }
    }

    /// Reserve disk for a transfer that has not landed yet, alongside every
    /// other transfer still in flight.
    func reserveDownload(token: String, bytes: Int64) throws {
        guard bytes >= 0 else { throw OfflineAudioError.insufficientSpace }
        let others = downloadReservations.filter { $0.key != token }.values.reduce(0, +)
        guard try freeSpace(directory) - others - bytes >= minimumFreeBytes else { throw OfflineAudioError.insufficientSpace }
        downloadReservations[token] = bytes
    }

    func updateDownloadReservation(token: String, remainingBytes: Int64) {
        if let existing = downloadReservations[token] { downloadReservations[token] = min(existing, max(0, remainingBytes)) }
    }

    func releaseDownloadReservation(token: String) { downloadReservations[token] = nil }

    func availableRecords(accountScope: String) throws -> [OfflineAudioRecord] {
        let db = try preparedDatabase()
        return try db.allRecords().filter { $0.descriptor.identity.accountScope == accountScope && $0.state == .complete }
            .compactMap { try availableRecord($0, database: db) }
    }

    func acquireManualCache(assetID: String, trackID: Int, accountScope: String, quality: String) throws -> OfflinePlaybackLease? {
        let db = try preparedDatabase()
        guard let candidate = try db.record(id: assetID), candidate.state == .complete,
              candidate.descriptor.identity.accountScope == accountScope,
              candidate.descriptor.identity.trackID == trackID,
              candidate.descriptor.identity.quality == quality,
              candidate.descriptor.identity.source == OfflineAudioIdentity.manualSavedSource,
              var record = try availableRecord(candidate, database: db) else { return nil }
        record.lastPlayed = Date()
        try db.save(record)
        let token = UUID()
        leases[token] = record.id
        return OfflinePlaybackLease(token: token, descriptor: record.descriptor, url: audioURL(record))
    }

    /// Resolves the exact listed file without updating last-played history.
    func manualCacheInspectionURL(assetID: String, trackID: Int, accountScope: String,
                                  quality: String) throws -> URL? {
        guard let record = try preparedDatabase().record(id: assetID), record.state == .complete,
              record.descriptor.identity.accountScope == accountScope,
              record.descriptor.identity.trackID == trackID,
              record.descriptor.identity.quality == quality,
              record.descriptor.identity.source == OfflineAudioIdentity.manualSavedSource,
              ownsFinalFile(record) else { return nil }
        let url = audioURL(record)
        let actual = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard actual?.isRegularFile == true, actual?.isSymbolicLink != true,
              let size = actual?.fileSize, Int64(size) == record.descriptor.byteCount else { return nil }
        return url
    }

    /// Same filtering as the whole-library scan, for one song only.
    func availableRecords(accountScope: String, trackID: Int) throws -> [OfflineAudioRecord] {
        let db = try preparedDatabase()
        return try db.records(scope: accountScope, trackID: trackID).filter { $0.state == .complete }
            .compactMap { try availableRecord($0, database: db) }
    }

    func reusableDescriptor(accountScope: String, trackID: Int, quality: String, retainingFor owner: String? = nil, exactQuality: Bool = false) throws -> OfflineAudioDescriptor? {
        let db = try preparedDatabase()
        let rank = AudioQuality.allCases.map(\.rawValue)
        guard let requested = rank.firstIndex(of: quality) else { return nil }
        for record in try db.records(scope: accountScope, trackID: trackID) where record.state == .complete {
            guard OfflineAudioIdentity.downloadSources.contains(record.descriptor.identity.source),
                  (exactQuality
                    ? record.descriptor.identity.quality == quality
                    : (rank.firstIndex(of: record.descriptor.identity.quality) ?? -1) >= requested) else { continue }
            if var available = try availableRecord(record, database: db) {
                if let owner { available.retainedBy.insert(owner); try db.save(available) }
                return available.descriptor
            }
        }
        return nil
    }

    /// Background URLSession already owns a whole temporary file. Move it onto
    /// this volume, verify it, then publish it.
    func importDownload(at url: URL, descriptor: OfflineAudioDescriptor, displayName: String? = nil) async throws {
        try descriptor.validate()
        let db = try preparedDatabase()
        let id = descriptor.identity.id
        guard !importing.contains(id), !validating.contains(id) else { throw OfflineAudioError.busy }
        importing.insert(id)
        defer { importing.remove(id) }
        var record: OfflineAudioRecord
        if let existing = try db.record(id: id) {
            guard existing.descriptor == descriptor else { throw OfflineAudioError.changedResource }
            // Removed while it plays: the file goes when playback lets go of it,
            // and this copy has to wait for that.
            guard existing.state != .deleting else { throw OfflineAudioError.busy }
            if existing.state == .complete, try availableRecord(existing, database: db) != nil { return }
            guard !leases.values.contains(id) else { throw OfflineAudioError.busy }
            record = existing
        } else {
            record = OfflineAudioRecord(descriptor: descriptor)
        }
        try makeDirectory(stagingURL(record).deletingLastPathComponent())

        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == descriptor.byteCount else {
            throw OfflineAudioError.incomplete
        }
        // Never overwrite a published file that may have been edited outside
        // the app. New exports always get a new uniquely named destination.
        if record.exportedName != nil {
            let staged = stagingURL(record)
            if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
        } else {
            try removeFiles(record)
        }
        let staging = stagingURL(record)
        try FileManager.default.moveItem(at: url, to: staging)
        if let exportDirectory {
            let name = Self.exportedBasename(displayName)
            guard safeExportParent(exportDirectory), let audioNumber = fileNumber(staging) else {
                throw OfflineAudioError.unavailable
            }
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            guard safeExportParent(exportDirectory) else { throw OfflineAudioError.unavailable }
            let folder = exportDirectory.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            guard let folderNumber = fileNumber(folder, type: .typeDirectory) else { throw OfflineAudioError.unavailable }
            record.exportedName = name
            record.exportedFileNumber = audioNumber
            record.exportedDirectoryFileNumber = folderNumber
            record.exportedSidecars = nil
        }
        record.state = .verifying
        try db.save(record)
        try await verify(record, database: db)
    }

    private func verify(_ candidate: OfflineAudioRecord, database db: OfflineAudioDatabase) async throws {
        var record = candidate
        let id = record.id
        validating.insert(id)
        defer { validating.remove(id) }
        let staging = stagingURL(record)
        do {
            try await validateAudio(staging, record.descriptor)
            // Removal while verifying wins: the file is deleted, not published.
            guard let current = try db.record(id: id), current.state == .verifying else { throw CancellationError() }
            record = current
            try publish(from: staging, record: record)
            record.state = .complete
            record.verifiedModificationDate = try audioURL(record).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try db.save(record)
        } catch {
            try removeFiles(record)
            guard let current = try db.record(id: id) else { throw error }
            record = current
            if record.retainedBy.isEmpty || record.state == .deleting {
                try db.remove(id: id)
            } else {
                // The download still wants this song; only its file is gone.
                record.state = .missing
                try db.save(record)
            }
            throw error
        }
    }

    func acquire(accountScope: String, trackID: Int, preferredQuality: String,
                 allowLowerQuality: Bool = true) throws -> OfflinePlaybackLease? {
        let db = try preparedDatabase()
        let records = try playbackRecords(accountScope: accountScope, trackID: trackID, preferredQuality: preferredQuality)
        let qualities = AudioQuality.allCases.map(\.rawValue)
        for candidate in records {
            if !allowLowerQuality {
                guard let requested = qualities.firstIndex(of: preferredQuality),
                      let stored = qualities.firstIndex(of: candidate.descriptor.identity.quality), stored >= requested else { continue }
            }
            guard var record = try availableRecord(candidate, database: db) else { continue }
            record.lastPlayed = Date()
            try db.save(record)
            let token = UUID()
            leases[token] = record.id
            return OfflinePlaybackLease(token: token, descriptor: record.descriptor, url: audioURL(record))
        }
        return nil
    }

    private func playbackRecords(accountScope: String, trackID: Int, preferredQuality: String) throws -> [OfflineAudioRecord] {
        try preparedDatabase().records(scope: accountScope, trackID: trackID)
            .filter { $0.state == .complete && OfflineAudioIdentity.downloadSources.contains($0.descriptor.identity.source) }
            .sorted {
                let qualities = AudioQuality.allCases.map(\.rawValue)
                let lhs = $0.descriptor.identity.quality, rhs = $1.descriptor.identity.quality
                if (lhs == preferredQuality) != (rhs == preferredQuality) { return lhs == preferredQuality }
                return (qualities.firstIndex(of: lhs) ?? -1) > (qualities.firstIndex(of: rhs) ?? -1)
            }
    }

    /// Completed assets are checked lazily here, so a file edited or truncated
    /// behind the app's back never plays; a full library rehash is unnecessary.
    private func availableRecord(_ candidate: OfflineAudioRecord, database db: OfflineAudioDatabase) throws -> OfflineAudioRecord? {
        var record = candidate
        let url = audioURL(record)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        do {
            guard ownsFinalFile(record), values?.fileSize.map(Int64.init) == record.descriptor.byteCount else { throw OfflineAudioError.incomplete }
            if record.verifiedModificationDate == nil || values?.contentModificationDate != record.verifiedModificationDate {
                try OfflineAudioValidator.validate(url: url, descriptor: record.descriptor)
                record.verifiedModificationDate = values?.contentModificationDate
                try db.save(record)
            }
            return record
        } catch {
            record.state = .missing
            try db.save(record)
            if !leases.values.contains(record.id), record.exportedName == nil { try removeFiles(record) }
            return nil
        }
    }

    /// A file removed while it was playing is deleted once its last lease ends.
    func release(_ lease: OfflinePlaybackLease) throws {
        guard let id = leases.removeValue(forKey: lease.token), !leases.values.contains(id),
              let record = try preparedDatabase().record(id: id), record.state == .deleting else { return }
        try removeFiles(record)
        try preparedDatabase().remove(id: id)
    }

    func retain(id: String, owner: String) throws {
        let db = try preparedDatabase()
        guard !owner.isEmpty, var record = try db.record(id: id), record.state == .complete else { throw OfflineAudioError.unavailable }
        record.retainedBy.insert(owner)
        try db.save(record)
    }

    /// Dropping the last owner deletes the file: nothing keeps audio that no
    /// download refers to any more.
    func removeRetention(id: String, owner: String) throws {
        let db = try preparedDatabase()
        guard var record = try db.record(id: id) else { return }
        record.retainedBy.remove(owner)
        try db.save(record)
        if record.retainedBy.isEmpty { try remove(id: id) }
    }

    /// Deletion intent is durable. A verification still running cannot
    /// resurrect the entry.
    func remove(id: String) throws {
        let db = try preparedDatabase()
        guard var record = try db.record(id: id) else { return }
        guard record.retainedBy.isEmpty else { throw OfflineAudioError.retained }
        record.state = .deleting
        try db.save(record)
        guard !leases.values.contains(id), !validating.contains(id), !importing.contains(id) else { return }
        try removeFiles(record)
        try db.remove(id: id)
    }

    /// Explicit removal from the device clears all download owners for the
    /// selected songs. Commit deletion intent once before touching their files.
    func removeDownloads(trackIDs: Set<Int>, accountScope: String) throws {
        let db = try preparedDatabase()
        var records = try db.allRecords().filter {
            $0.descriptor.identity.accountScope == accountScope && trackIDs.contains($0.descriptor.identity.trackID)
        }
        try db.transaction {
            for i in records.indices {
                records[i].retainedBy.removeAll()
                records[i].state = .deleting
                try db.save(records[i])
            }
        }
        var removed: [String] = []
        var failure: Error?
        for record in records {
            guard !leases.values.contains(record.id), !validating.contains(record.id), !importing.contains(record.id) else { continue }
            do { try removeFiles(record); removed.append(record.id) }
            catch { failure = error }
        }
        try db.transaction { for id in removed { try db.remove(id: id) } }
        if let failure { throw failure }
    }

    /// Downloads once belonged to the account that made them. Moves every
    /// record kept for another account into `target`, merging copies of the
    /// same song, and returns the old asset IDs with their new ones.
    func adoptScope(_ target: String) throws -> [String: String] {
        let db = try preparedDatabase()
        var moved: [String: String] = [:]
        for record in try db.allRecords() where record.descriptor.identity.accountScope != target {
            guard record.descriptor.identity.source != OfflineAudioIdentity.manualSavedSource,
                  record.state != .deleting, record.state != .partial,
                  !leases.values.contains(record.id), !importing.contains(record.id), !validating.contains(record.id) else { continue }
            let old = record.descriptor.identity
            let identity = OfflineAudioIdentity(accountScope: target, trackID: old.trackID, source: old.source,
                                                quality: old.quality, format: old.format, contentMD5: old.contentMD5)
            var adopted = OfflineAudioRecord(descriptor: .init(identity: identity, byteCount: record.descriptor.byteCount,
                                                               duration: record.descriptor.duration))
            adopted.state = record.state
            adopted.retainedBy = record.retainedBy
            adopted.lastPlayed = record.lastPlayed
            adopted.verifiedModificationDate = record.verifiedModificationDate
            adopted.exportedName = record.exportedName
            adopted.exportedFileNumber = record.exportedFileNumber
            adopted.exportedDirectoryFileNumber = record.exportedDirectoryFileNumber
            adopted.exportedSidecars = record.exportedSidecars
            if var existing = try db.record(id: adopted.id) {
                // The same song downloaded under two accounts: keep one file.
                existing.retainedBy.formUnion(record.retainedBy)
                existing.lastPlayed = [existing.lastPlayed, record.lastPlayed].compactMap { $0 }.max()
                if existing.state != .complete, record.state == .complete, existing.descriptor == adopted.descriptor {
                    try removeFiles(existing)
                    try moveFiles(from: record, to: adopted)
                    existing.state = .complete
                    existing.exportedName = adopted.exportedName
                    existing.exportedFileNumber = adopted.exportedFileNumber
                    existing.exportedDirectoryFileNumber = adopted.exportedDirectoryFileNumber
                    existing.exportedSidecars = adopted.exportedSidecars
                    existing.verifiedModificationDate = adopted.verifiedModificationDate
                } else {
                    try removeFiles(record)
                }
                try db.transaction { try db.save(existing); try db.remove(id: record.id) }
            } else {
                try moveFiles(from: record, to: adopted)
                try db.transaction { try db.save(adopted); try db.remove(id: record.id) }
            }
            moved[record.id] = adopted.id
        }
        return moved
    }

    private func moveFiles(from source: OfflineAudioRecord, to destination: OfflineAudioRecord) throws {
        for (from, to) in [(audioURL(source), audioURL(destination)), (stagingURL(source), stagingURL(destination))]
        where from != to && FileManager.default.fileExists(atPath: from.path) {
            try makeDirectory(to.deletingLastPathComponent())
            try FileManager.default.moveItem(at: from, to: to)
        }
    }

    /// Audio no download owns. Earlier builds kept such files as a playback
    /// cache; they go once the download catalog has claimed what it recognises.
    /// `keeping` names assets a job still refers to, retained or not.
    func removeUnretained(keeping: Set<String> = []) throws {
        for record in try preparedDatabase().allRecords()
        where record.retainedBy.isEmpty && record.state != .deleting && !keeping.contains(record.id) {
            guard !importing.contains(record.id), !validating.contains(record.id) else { continue }
            try remove(id: record.id)
        }
    }

    private func preparedDatabase() throws -> OfflineAudioDatabase {
        if let database { return database }
        try makeDirectory(directory)
        let db = try OfflineAudioDatabase(url: directory.appendingPathComponent("index.sqlite"))
        // Recover interrupted verifications and discard deletion tombstones.
        for var record in try db.allRecords() {
            switch record.state {
            case .deleting:
                try removeFiles(record)
                try db.remove(id: record.id)
            case .verifying:
                let final = audioURL(record)
                let candidate = ownsFinalFile(record) && FileManager.default.fileExists(atPath: final.path)
                    ? final : stagingURL(record)
                do {
                    try OfflineAudioValidator.validate(url: candidate, descriptor: record.descriptor)
                    if candidate != final { try publish(from: candidate, record: record) }
                    else if record.exportedName == nil { try protect(final) }
                    record.state = .complete
                    record.verifiedModificationDate = try final.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    try db.save(record)
                } catch {
                    try removeFiles(record)
                    if record.retainedBy.isEmpty { try db.remove(id: record.id) }
                    else {
                        record.state = .missing
                        try db.save(record)
                    }
                }
            case .partial:
                // Streamed partial files from earlier builds are never resumed.
                try removeFiles(record)
                if record.retainedBy.isEmpty { try db.remove(id: record.id) }
                else {
                    record.state = .missing
                    try db.save(record)
                }
            case .complete, .missing:
                break
            }
        }
        try removeOrphans(database: db)
        database = db
        return db
    }

    private func removeOrphans(database: OfflineAudioDatabase) throws {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles]) else { return }
        for case let url as URL in files {
            guard ["audio", "staging"].contains(url.deletingLastPathComponent().lastPathComponent),
                  (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            let id = url.deletingPathExtension().lastPathComponent
            guard id.count == 64, id.allSatisfy({ $0.isASCII && $0.isHexDigit }), try database.record(id: id) == nil else { continue }
            try FileManager.default.removeItem(at: url)
        }
    }

    private func audioURL(_ record: OfflineAudioRecord) -> URL {
        if let parent = exportDirectory, let name = record.exportedName, Self.validExportedBasename(name) {
            let location = record.exportedDirectoryFileNumber == nil
                ? parent : parent.appendingPathComponent(name, isDirectory: true)
            return location.appendingPathComponent("\(name).\(record.descriptor.identity.format.rawValue)")
        }
        return directory.appendingPathComponent(record.descriptor.identity.scopeDirectory)
            .appendingPathComponent("audio/\(record.id).\(record.descriptor.identity.format.rawValue)")
    }

    private func stagingURL(_ record: OfflineAudioRecord) -> URL {
        directory.appendingPathComponent(record.descriptor.identity.scopeDirectory)
            .appendingPathComponent("staging/\(record.id).\(record.descriptor.identity.format.rawValue)")
    }

    private func removeFiles(_ record: OfflineAudioRecord) throws {
        let final = audioURL(record)
        let unmodified = record.exportedName == nil || record.verifiedModificationDate == nil ||
            (try? final.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) == record.verifiedModificationDate
        let paths = ownsFinalFile(record) && unmodified ? [stagingURL(record), final] : [stagingURL(record)]
        for url in paths where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        if let folder = ownedExportFolder(record), let name = record.exportedName {
            for (filename, ownership) in record.exportedSidecars ?? [:]
                where filename == "\(name).lrc" || filename == "cover.jpg" {
                let url = folder.appendingPathComponent(filename)
                guard fileNumber(url) == ownership.fileNumber,
                      (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) == ownership.modified else { continue }
                try FileManager.default.removeItem(at: url)
            }
            // Never recursively delete contents a person added via Files.
            folder.path.withCString { _ = Darwin.rmdir($0) }
        }
    }

    private func fileNumber(_ url: URL, type: FileAttributeType = .typeRegular) -> UInt64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == type else { return nil }
        return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    private func ownsFinalFile(_ record: OfflineAudioRecord) -> Bool {
        guard record.exportedName != nil else { return true }
        guard let name = record.exportedName, Self.validExportedBasename(name),
              let exportDirectory, let expected = record.exportedFileNumber,
              safeExportParent(exportDirectory) else { return false }
        guard record.exportedDirectoryFileNumber == nil || ownedExportFolder(record) != nil else { return false }
        return fileNumber(audioURL(record)) == expected
    }

    private func ownedExportFolder(_ record: OfflineAudioRecord) -> URL? {
        guard let root = exportDirectory, safeExportParent(root),
              let name = record.exportedName, Self.validExportedBasename(name),
              let expected = record.exportedDirectoryFileNumber else { return nil }
        let folder = root.appendingPathComponent(name, isDirectory: true)
        guard safeExportParent(folder), fileNumber(folder, type: .typeDirectory) == expected else { return nil }
        return folder
    }

    /// Export auxiliary files without replacing user edits or delaying audio
    /// publication. Flat exports remain unchanged; all inputs are optional.
    func writeExportSidecars(id: String, lrc: Data?, artwork: Data?) throws {
        let db = try preparedDatabase()
        guard var record = try db.record(id: id), record.state == .complete,
              let folder = ownedExportFolder(record), ownsFinalFile(record),
              let name = record.exportedName else { return }
        let acceptedLyrics = lrc.flatMap { $0.count <= 1_048_576 && !$0.isEmpty ? $0 : nil }
        let acceptedArtwork = artwork.flatMap {
            $0.count <= 5_242_880 && $0.starts(with: [0xff, 0xd8, 0xff]) ? $0 : nil
        }
        for (filename, payload) in [("\(name).lrc", acceptedLyrics), ("cover.jpg", acceptedArtwork)] {
            guard let payload else { continue }
            let target = folder.appendingPathComponent(filename)
            // Avoid replacing anything already in Files. Write a private
            // temporary file and use the same non-overwriting move as audio.
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            let temp = stagingURL(record).deletingLastPathComponent()
                .appendingPathComponent("\(UUID().uuidString).sidecar")
            defer { try? FileManager.default.removeItem(at: temp) }
            try makeDirectory(temp.deletingLastPathComponent())
            try payload.write(to: temp, options: .withoutOverwriting)
            try protect(temp)
            guard let number = fileNumber(temp),
                  let date = try temp.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  ownedExportFolder(record) != nil else { throw OfflineAudioError.unavailable }
            try FileManager.default.moveItem(at: temp, to: target)
            if record.exportedSidecars == nil { record.exportedSidecars = [:] }
            record.exportedSidecars?[filename] = .init(fileNumber: number, modified: date)
            try db.save(record)
        }
    }

    private nonisolated static func exportedBasename(_ displayName: String?) -> String {
        let blocked = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)
        let raw = (displayName ?? "").components(separatedBy: blocked).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var title = ""
        for character in raw {
            guard title.utf8.count + String(character).utf8.count <= 115 else { break }
            title.append(character)
        }
        let id = UUID().uuidString.lowercased()
        return title.isEmpty ? "Coda \(id)" : "\(title) - \(id)"
    }

    private nonisolated static func validExportedBasename(_ name: String) -> Bool {
        name.utf8.count <= 155 && !name.hasPrefix(".") &&
        name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)) == nil &&
        UUID(uuidString: String(name.suffix(36))) != nil
    }

    // Support system aliases like /var -> /private/var. Never follow a
    // symlink at the user-visible download directory itself.
    private func safeExportParent(_ parent: URL) -> Bool {
        let documents = parent.deletingLastPathComponent().resolvingSymlinksInPath()
        return parent.resolvingSymlinksInPath().path == documents
            .appendingPathComponent(parent.lastPathComponent).path
    }

    private func publish(from staging: URL, record: OfflineAudioRecord) throws {
        let final = audioURL(record)
        let parent = final.deletingLastPathComponent()
        if record.exportedName != nil {
            guard let exportDirectory, safeExportParent(exportDirectory),
                  let expected = record.exportedFileNumber, fileNumber(staging) == expected else {
                throw OfflineAudioError.unavailable
            }
            if record.exportedDirectoryFileNumber != nil {
                guard ownedExportFolder(record) == parent else { throw OfflineAudioError.unavailable }
            } else {
                // Crash recovery may still finish a verification from an
                // older build that published a flat file.
                guard parent == exportDirectory else { throw OfflineAudioError.unavailable }
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                guard safeExportParent(parent) else { throw OfflineAudioError.unavailable }
            }
            // Protect before publication. Both folders are in the same app
            // sandbox; moveItem fails rather than overwriting a user file.
            try protect(staging)
            try FileManager.default.moveItem(at: staging, to: final)
        } else {
            try makeDirectory(parent)
            try FileManager.default.moveItem(at: staging, to: final)
            try protect(final)
        }
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try protect(url)
    }

    private func protect(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }
}
