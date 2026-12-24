import Darwin
import Foundation

/// An open read handle keeps the exact recording available if a stream cache
/// drops its directory entry during a switch. Only the worker reads the handle.
final class MusicAlignmentCapture: @unchecked Sendable {
    enum Failure: Error { case invalidSource, changedDuringCopy }
    let original: URL
    let originalStamp: MusicReplayFingerprint.Stamp?
    private let file: FileHandle
    private let starting: stat

    init(original: URL) throws {
        guard original.isFileURL else { throw Failure.invalidSource }
        self.original = original
        let file = try FileHandle(forReadingFrom: original)
        var current = stat()
        guard fstat(file.fileDescriptor, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
              current.st_size > 0 else { try? file.close(); throw Failure.invalidSource }
        self.starting = current
        self.file = file
        self.originalStamp = MusicReplayFingerprint.stamp(from: current)
    }

    deinit { try? file.close() }

    func snapshot(in folder: URL) throws -> URL {
        defer { try? file.close() }
        let ext = original.pathExtension.lowercased()
        let safeExtension = (1...8).contains(ext.utf8.count) && ext.utf8.allSatisfy {
            (48...57).contains($0) || (97...122).contains($0)
        } ? ext : "audio"
        let target = folder.appendingPathComponent("recording." + safeExtension)
        guard FileManager.default.createFile(atPath: target.path, contents: nil,
              attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var bytes = 0
        while let chunk = try file.read(upToCount: 512 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            bytes += chunk.count
            guard bytes <= starting.st_size else { throw Failure.changedDuringCopy }
            try output.write(contentsOf: chunk)
        }
        var end = stat()
        guard fstat(file.fileDescriptor, &end) == 0, bytes == starting.st_size,
              end.st_size == starting.st_size, end.st_ino == starting.st_ino, end.st_dev == starting.st_dev,
              end.st_mtimespec.tv_sec == starting.st_mtimespec.tv_sec,
              end.st_mtimespec.tv_nsec == starting.st_mtimespec.tv_nsec,
              end.st_nlink != starting.st_nlink ||
                (end.st_ctimespec.tv_sec == starting.st_ctimespec.tv_sec &&
                 end.st_ctimespec.tv_nsec == starting.st_ctimespec.tv_nsec)
        else { throw Failure.changedDuringCopy }
        try Task.checkCancellation()
        return target
    }
}

enum MusicAlignmentScratch {
    static func root() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("HapticEngineAlignmentJobs-v1", isDirectory: true)
    }

    static func make(_ id: UUID, root: URL = Self.root()) throws -> URL {
        if FileManager.default.fileExists(atPath: root.path) {
            try validateRoot(root)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try validateRoot(root)
        }
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    @discardableResult
    static func remove(_ id: UUID, root: URL = Self.root()) -> Bool {
        guard (try? validateRoot(root)) != nil else {
            return !FileManager.default.fileExists(atPath: root.path)
        }
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) { return true }
        return removeOwnedDirectory(directory)
    }

    @discardableResult
    static func cleanAfterRelaunch(root: URL = Self.root()) -> Int {
        guard (try? validateRoot(root)) != nil,
              let items = try? FileManager.default.contentsOfDirectory(at: root,
                includingPropertiesForKeys: [.isSymbolicLinkKey,.isDirectoryKey]) else { return 0 }
        return items.filter {
            UUID(uuidString: $0.lastPathComponent) != nil && removeOwnedDirectory($0)
        }.count
    }

    private static func validateRoot(_ root: URL) throws {
        let values = try root.resourceValues(forKeys: [.isSymbolicLinkKey,.isDirectoryKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
    }

    @discardableResult
    private static func removeOwnedDirectory(_ directory: URL) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey,.isDirectoryKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return false }
        do { try FileManager.default.removeItem(at: directory); return true }
        catch { return false }
    }
}
