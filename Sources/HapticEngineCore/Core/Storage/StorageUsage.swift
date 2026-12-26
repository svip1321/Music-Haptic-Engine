import Foundation

enum StorageCategory: String, CaseIterable, Hashable {
    case imageCache, musicCache, downloads, importedMusic, appData
}

/// What sits inside the "应用数据" total, so the page can say what each part is
/// and offer to delete the parts that are safe to rebuild.
enum AppDataKind: String, CaseIterable, Hashable {
    case temporary, networkCache, analysis, models, localModels, diagnostics, application, other

    /// Removing these only costs a refetch, a re-analysis or a re-download.
    var isDeletable: Bool {
        switch self {
        case .temporary, .networkCache, .analysis, .models, .diagnostics: true
        default: false
        }
    }

    /// Kinds the current platform can produce.
    static var visible: [AppDataKind] {
        allCases.filter { $0 != .analysis && $0 != .models }
    }
}

/// One row of the storage breakdown: a cache or a part of app data.
enum StorageItem: Hashable {
    case cache(StorageCategory)
    case appData(AppDataKind)

    static var visible: [StorageItem] {
        [.cache(.musicCache), .cache(.imageCache)] + AppDataKind.visible.map { .appData($0) }
    }

    var isDeletable: Bool {
        switch self {
        case .cache: true
        case .appData(let kind): kind.isDeletable
        }
    }
}

struct AppDataLocation: Hashable {
    let kind: AppDataKind
    let url: URL
}

struct AudioStorageFile {
    let url: URL
    var isStaging = false
}

struct DeviceStorageCapacity: Equatable {
    let total: Int64
    let available: Int64
    var used: Int64 { max(0, total - max(0, min(total, available))) }

    func detailedFractions(appBytes: Int64, localBytes: Int64, cacheBytes: Int64) -> [Double] {
        guard total > 0 else { return [0, 0, 0, 0, 1] }
        let app = max(0, min(used, appBytes))
        let local = max(0, min(app, localBytes))
        let caches = max(0, min(app - local, cacheBytes))
        return [local, caches, app - local - caches, used - app, total - used].map { Double($0) / Double(total) }
    }

    /// A single common denominator keeps every bar segment truthful.
    func fractions(appBytes: Int64) -> [Double] {
        guard total > 0 else { return [0, 0, 1] }
        let app = max(0, min(used, appBytes))
        let other = max(0, used - app)
        return [Double(app) / Double(total), Double(other) / Double(total), Double(total - used) / Double(total)]
    }
}

struct StorageUsageSnapshot {
    var bytes: [StorageCategory: Int64] = [:]
    var appData: [AppDataKind: Int64] = [:]
    var device: DeviceStorageCapacity?
    var partial = false
    var unavailableCategories: Set<StorageCategory> = []
    var measuredAt = Date()
    var additionalCacheBytes: Int64 = 0

    /// Timestamp-only changes should not invalidate every visible storage row.
    func hasSamePresentation(as other:StorageUsageSnapshot) -> Bool {
        bytes==other.bytes && appData==other.appData && device==other.device &&
        partial==other.partial && unavailableCategories==other.unavailableCategories &&
        additionalCacheBytes==other.additionalCacheBytes
    }

    // Only the app's own bands and data are shown in Settings. Global
    // device free space may change every activation without a visible change.
    func hasSameSettingsPresentation(as other:StorageUsageSnapshot) -> Bool {
        var comparable=other
        comparable.device=device
        return hasSamePresentation(as:comparable)
    }

    var localMusicBytes: Int64 { self[.downloads] + self[.importedMusic] }
    var localModelBytes: Int64 { appData[.localModels] ?? 0 }
    var cacheBytes: Int64 {
        self[.musicCache] + self[.imageCache] + additionalCacheBytes
            + [AppDataKind.temporary, .networkCache, .analysis, .models].reduce(0) { $0 + (appData[$1] ?? 0) }
    }

    subscript(_ category: StorageCategory) -> Int64 { bytes[category] ?? 0 }
    var appBytes: Int64 { bytes.values.reduce(0, +) }

    /// Mutually exclusive buckets. Temporary/network/snapshot caches already
    /// sit inside appData, so subtract them from the remainder exactly once.
    var appStorageBands: [Int64] {
        var remaining = max(0, appBytes)
        func take(_ bytes: Int64) -> Int64 {
            let value = min(remaining, max(0, bytes))
            remaining -= value
            return value
        }
        let local = take(localMusicBytes)
        let songs = take(self[.musicCache])
        let images = take(self[.imageCache])
        let otherCaches = take(max(0, cacheBytes - self[.musicCache] - self[.imageCache]))
        let models = take(localModelBytes)
        return [local, songs, images, otherCaches, models, remaining]
    }
}

/// Scans only the app's own roots and bundle, never the global Caches folder.
/// It neither follows symlinks nor counts overlapping roots twice.
actor StorageUsageReader {
    let roots: [URL]
    let imageDirectory: URL
    let musicCacheDirectories: [URL]
    let downloadDirectory: URL
    let volumeURL: URL
    let appDataLocations: [AppDataLocation]
    let musicFiles: LocalMusicStoragePaths?
    let manualMusicRoot: URL?
    let cacheRoot: URL?

    init(roots: [URL], imageDirectory: URL, musicCacheDirectories: [URL], downloadDirectory: URL, volumeURL: URL,
         appDataLocations: [AppDataLocation] = [], musicFiles: LocalMusicStoragePaths? = nil, cacheRoot: URL? = nil,
         manualMusicRoot: URL? = nil) {
        self.musicFiles = musicFiles
        self.manualMusicRoot = manualMusicRoot?.resolvingSymlinksInPath().standardizedFileURL
        self.cacheRoot = cacheRoot?.resolvingSymlinksInPath().standardizedFileURL
        self.roots = roots.filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true }.map { $0.resolvingSymlinksInPath().standardizedFileURL }
        self.imageDirectory = imageDirectory.resolvingSymlinksInPath().standardizedFileURL
        self.musicCacheDirectories = musicCacheDirectories.map { $0.resolvingSymlinksInPath().standardizedFileURL }
        self.downloadDirectory = downloadDirectory.resolvingSymlinksInPath().standardizedFileURL
        self.volumeURL = volumeURL
        self.appDataLocations = appDataLocations.map { .init(kind: $0.kind, url: $0.url.resolvingSymlinksInPath().standardizedFileURL) }
    }

    func read(audioFiles: [AudioStorageFile]) -> StorageUsageSnapshot {
        var snapshot = StorageUsageSnapshot()
        if let values = try? volumeURL.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity, total > 0 {
            snapshot.device = .init(total: Int64(total), available: Int64(available))
        }
        let assets = Dictionary(audioFiles.map { ($0.url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent($0.url.lastPathComponent).standardizedFileURL.path, $0) }, uniquingKeysWith: { first, _ in first })
        var visited: Set<String> = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]

        func count(_ url: URL) {
            let path = url.standardizedFileURL.path
            guard visited.insert(path).inserted else { return }
            do {
                let info = try url.resourceValues(forKeys: keys)
                guard info.isSymbolicLink != true, info.isRegularFile == true else { return }
                let size = Int64(max(0, info.totalFileAllocatedSize ?? info.fileAllocatedSize ?? info.fileSize ?? 0))
                let category: StorageCategory
                if Self.contains(url, in: imageDirectory) {
                    category = .imageCache
                } else if musicCacheDirectories.contains(where: { Self.contains(url, in: $0) }) {
                    category = .musicCache
                } else if let asset = assets[path], !asset.isStaging || musicFiles == nil {
                    category = .downloads
                } else if let manualMusicRoot, Self.contains(url, in: manualMusicRoot),
                          LocalMusicLibrary.audioExtensions.contains(url.pathExtension.lowercased()) {
                    category = .importedMusic
                } else if let musicFiles, let bucket = musicFiles.category(for: url) {
                    category = bucket
                } else if musicFiles == nil, Self.contains(url, in: downloadDirectory), ["audio", "resume"].contains(url.pathExtension) {
                    category = .downloads
                } else {
                    category = .appData
                    let kind: AppDataKind
                    if assets[path]?.isStaging == true || (musicFiles != nil && Self.contains(url, in: downloadDirectory)) {
                        kind = .temporary
                    } else {
                        kind = appDataLocations.first { Self.contains(url, in: $0.url) }?.kind ?? .other
                    }
                    if let cacheRoot, Self.contains(url, in: cacheRoot),
                       ![AppDataKind.temporary, .networkCache, .analysis, .models, .localModels].contains(kind) {
                        snapshot.additionalCacheBytes += size
                    }
                    snapshot.appData[kind, default: 0] += size
                }
                snapshot.bytes[category, default: 0] += size
            } catch {
                let error = error as NSError
                if error.domain != NSCocoaErrorDomain || error.code != NSFileReadNoSuchFileError { snapshot.partial = true }
            }
        }

        for root in roots {
            if Task.isCancelled { break }
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            if (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            count(root)
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [], errorHandler: { _, error in
                    if (error as NSError).code != NSFileReadNoSuchFileError { snapshot.partial = true }
                    return true
                }) else { continue }
            for case let url as URL in files {
                if Task.isCancelled { break }
                // Foundation does not descend into symbolic links; count rejects
                // the link itself. skipDescendants() on a file can skip a real sibling.
                count(url)
            }
        }
        snapshot.measuredAt = Date()
        return snapshot
    }

    private static func contains(_ url: URL, in root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path == root.path || path.hasPrefix(root.path + "/")
    }
}

/// Classifies only supported music directly in Documents, the Music tree or
/// the managed download folder. Hidden files, sidecars and staging aren't songs.
struct LocalMusicStoragePaths {
    let documents: URL
    let musicFolder: String
    let downloadFolder: String
    let extensions: Set<String>

    private let prefix: String

    init(documents: URL, musicFolder: String, downloadFolder: String, extensions: Set<String>) {
        self.documents = documents
        self.musicFolder = musicFolder
        self.downloadFolder = downloadFolder
        self.extensions = extensions
        prefix = documents.resolvingSymlinksInPath().standardizedFileURL.path + "/"
    }

    func category(for url: URL) -> StorageCategory? {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix), extensions.contains(url.pathExtension.lowercased()) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/")
        guard !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") }) else { return nil }
        if parts.count == 1 { return .importedMusic }
        if parts[0] == musicFolder { return .importedMusic }
        if parts[0] == downloadFolder {
            if parts.count == 2 { return .downloads } // Earlier flat exports.
            if parts.count == 3, UUID(uuidString: String(parts[1].suffix(36))) != nil {
                return .downloads
            }
        }
        return nil
    }
}

extension Notification.Name {
    static let hapticEngineStorageFootprintDidChange = Notification.Name("hapticEngine.storageFootprintDidChange")
}
