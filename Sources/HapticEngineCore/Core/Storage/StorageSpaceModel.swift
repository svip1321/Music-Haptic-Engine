import Foundation

@MainActor
final class StorageSpaceModel: ObservableObject {
    @Published private(set) var snapshot: StorageUsageSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var isClearing = false
    @Published private(set) var clearingCategory: StorageCategory?
    @Published private(set) var message: String?
    private let reader: StorageUsageReader
    private let images: ImageCache
    private var reloadRequested = false
    private var measuring = false

    init(reader: StorageUsageReader? = nil, images: ImageCache = .shared) {
        self.images = images
        let musicCaches = Self.musicCacheDirectories
        let musicFiles = LocalMusicStoragePaths(documents: .documentsDirectory,
            musicFolder: LocalMusicLibrary.musicDirectory.lastPathComponent,
            downloadFolder: LocalMusicLibrary.downloadFolderName, extensions: LocalMusicLibrary.audioExtensions)
        let cacheRoot: URL? = HapticEnginePaths.isOfflineUITest ? nil : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        self.reader = reader ?? StorageUsageReader(
            roots: HapticEnginePaths.storageRoots + [images.directory, Bundle.main.bundleURL] + musicCaches,
            imageDirectory: images.directory, musicCacheDirectories: musicCaches,
            downloadDirectory: HapticEnginePaths.applicationSupport.appendingPathComponent("Offline/downloads"),
            volumeURL: HapticEnginePaths.applicationSupport, appDataLocations: Self.appDataLocations,
            musicFiles: musicFiles, cacheRoot: cacheRoot)
    }

    /// The song cache the player on this platform actually writes to.
    static var musicCacheDirectories: [URL] {
        [MusicSingingStems.directory]
    }

    /// Where each kind of app data lives. Paths not listed count as `.other`.
    static var appDataLocations: [AppDataLocation] {
        let support = HapticEnginePaths.applicationSupport
        let network = HapticEnginePaths.networkCache
        func at(_ kind: AppDataKind, _ base: URL, _ names: String...) -> [AppDataLocation] {
            names.map { AppDataLocation(kind: kind, url: base.appendingPathComponent($0)) }
        }
        let extraLocations = [
            AppDataLocation(kind: .temporary, url: FileManager.default.temporaryDirectory),
            // The model manager reads ONNX, config and dictionary files here.
            // Unlike legacy support/Models, user-installed files are read-only in Storage.
            AppDataLocation(kind: .localModels, url: .documentsDirectory.appendingPathComponent("model", isDirectory: true))
        ]
        return extraLocations

            + at(.networkCache, network, "Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData")
            + at(.analysis, support, "Analysis")
            + at(.models, support, "Models")
            + at(.diagnostics, support, "Diagnostics", "seamtraces", "taps", "automix-feedback.jsonl")


            + [AppDataLocation(kind: .application, url: Bundle.main.bundleURL)]
    }

    @Published private(set) var clearingAppData: AppDataKind?

    /// Files written this recently may belong to a song that is playing or a
    /// download in flight, so clearing leaves them for the next time.
    static let inUseWindow: TimeInterval = 10 * 60

    func clear(_ item: StorageItem) async {
        switch item {
        case .cache(let category): await clear(category)
        case .appData(let kind): await clear(kind)
        }
    }

    /// Deletes one rebuildable kind of app data. Folders are emptied rather
    /// than removed, so stores that created them at launch keep writing.
    func clear(_ kind: AppDataKind) async {
        guard kind.isDeletable, !isClearing, !measuring else { return }
        isClearing = true
        clearingAppData = kind
        message = nil
        defer { isClearing = false; clearingAppData = nil }
        if kind == .networkCache { URLCache.shared.removeAllCachedResponses() }
        let urls = Self.appDataLocations.filter { $0.kind == kind }.map(\.url)
        let keepAfter: Date? = kind == .temporary ? Date().addingTimeInterval(-Self.inUseWindow) : nil
        let failed = await Task.detached(priority: .userInitiated) {
            Self.remove(urls, keepingModifiedAfter: keepAfter, sparing: [])
        }.value
        message = failed ? HapticL10n.string( "部分数据未能删除") : HapticL10n.string( "已删除\(kind.title)")
        await reload(clearMessage: false)
    }

    /// Empties folders and removes files. With a cutoff, recently written
    /// files are kept, and folders are entered rather than removed whole.
    nonisolated static func remove(_ urls: [URL], keepingModifiedAfter cutoff: Date? = nil, sparing: [URL] = []) -> Bool {
        let manager = FileManager.default
        let spared = Set(sparing.map(\.standardizedFileURL.path))
        var failed = false
        func delete(_ target: URL) {
            do { try manager.removeItem(at: target) } catch {
                if (error as NSError).code != NSFileNoSuchFileError { failed = true }
            }
        }
        func empty(_ directory: URL) {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
            for child in (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? [] {
                guard !spared.contains(child.standardizedFileURL.path) else { continue }
                let info = try? child.resourceValues(forKeys: Set(keys))
                guard let cutoff else { delete(child); continue }
                if info?.isDirectory == true, info?.isSymbolicLink != true {
                    empty(child)
                    if (try? manager.contentsOfDirectory(atPath: child.path))?.isEmpty == true { try? manager.removeItem(at: child) }
                } else if (info?.contentModificationDate ?? .distantFuture) < cutoff {
                    delete(child)
                }
            }
        }
        for url in urls {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue { empty(url) } else { delete(url) }
        }
        return failed
    }

    func reload(clearMessage: Bool = true, quiet: Bool = false) async {
        guard !Task.isCancelled else { return }
        guard !measuring else { reloadRequested = true; return }
        if clearMessage && message != nil {message=nil}
        measuring = true
        let showLoading = !quiet || snapshot == nil
        if showLoading { isLoading = true }
        defer { measuring = false; if showLoading {isLoading = false} }
        repeat {
            reloadRequested = false
            let measured = await reader.read(audioFiles: [])
            guard !Task.isCancelled else { return }
            if snapshot?.hasSameSettingsPresentation(as:measured) != true {snapshot=measured}
        } while reloadRequested && !Task.isCancelled
    }

    func clear(_ category: StorageCategory) async {
        guard !isClearing, !measuring else { return }
        isClearing = true
        clearingCategory = category
        message = nil
        defer { isClearing = false; clearingCategory = nil }
        do {
            switch category {
            case .imageCache:
                try await images.clear()
                message = HapticL10n.string( "图片缓存已清除")
            case .musicCache:
                PlayerService.shared.invalidateSingingCache()
                let clearedStems = await Task.detached(priority: .userInitiated) {
                    MusicSingingStems.clearCache()
                }.value
                PlayerService.shared.invalidateSingingCache()
                if clearedStems { MusicAlignmentJobs.shared.display.clearPausedStems() }
                MusicAlignmentJobs.shared.display.singingCacheDidChange()
                guard clearedStems else { throw CocoaError(.fileWriteUnknown) }
                message = HapticL10n.string( "歌曲缓存已清除")
            default: return
            }
        } catch { message = HapticL10n.string( "缓存清除失败") }
        await reload(clearMessage: false)
    }
}
