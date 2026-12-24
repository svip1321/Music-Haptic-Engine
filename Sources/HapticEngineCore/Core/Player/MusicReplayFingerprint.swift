import Darwin
import Foundation

/// Process-local only. Use device/inode plus full-resolution change and
/// modification times so replacement and in-place edits both miss the memo.
actor MusicReplayFingerprint {
    struct Result: Sendable {
        let digest: String
        let reused: Bool
    }

    struct Stamp: Equatable, Sendable {
        let device: Int32, inode: UInt64, size: Int64
        let mtime: Int, mtimeNanos: Int
        let ctime: Int, ctimeNanos: Int
    }

    enum Failure: Error { case recordingChanged }
    static let shared = MusicReplayFingerprint()
    private var entries: [URL: (Stamp, String)] = [:]
    private var recency: [URL] = []
    private let capacity: Int

    init(capacity: Int = 48) { self.capacity = max(1, capacity) }

    static func stamp(_ url: URL) -> Stamp? {
        guard url.isFileURL else { return nil }
        var data = stat()
        let result = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.lstat(pointer, &data)
        }
        guard result == 0 else { return nil }
        return stamp(from: data)
    }

    static func stamp(from data: stat) -> Stamp? {
        guard data.st_mode & S_IFMT == S_IFREG, data.st_size > 0 else { return nil }
        return .init(device: data.st_dev, inode: data.st_ino, size: data.st_size,
                     mtime: data.st_mtimespec.tv_sec, mtimeNanos: data.st_mtimespec.tv_nsec,
                     ctime: data.st_ctimespec.tv_sec, ctimeNanos: data.st_ctimespec.tv_nsec)
    }

    func resolve(_ url: URL, forceRead: Bool = false,
                 fingerprint: @Sendable (URL) throws -> String) throws -> Result {
        try Task.checkCancellation()
        let url = url.standardizedFileURL
        let initial = Self.stamp(url)
        if !forceRead, let initial, let hit = entries[url], hit.0 == initial {
            touch(url)
            return .init(digest: hit.1, reused: true)
        }
        // Unknown identity, including a symlink, is never memoized. The
        // caller still runs the original full reading and validation path.
        let digest = try fingerprint(url)
        try Task.checkCancellation()
        if let initial {
            guard Self.stamp(url) == initial else { throw Failure.recordingChanged }
            entries[url] = (initial, digest)
            touch(url)
        }
        return .init(digest: digest, reused: false)
    }

    func remember(_ digest: String, original: URL, unchanged stamp: Stamp?) {
        let url = original.standardizedFileURL
        guard let stamp, Self.stamp(url) == stamp else { return }
        entries[url] = (stamp, digest)
        touch(url)
    }

    private func touch(_ url: URL) {
        recency.removeAll { $0 == url }
        recency.append(url)
        if recency.count > capacity { entries[recency.removeFirst()] = nil }
    }
}
