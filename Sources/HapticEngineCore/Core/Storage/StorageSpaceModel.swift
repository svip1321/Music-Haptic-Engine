import Foundation

@MainActor
final class StorageSpaceModel: ObservableObject {
    @Published private(set) var snapshot: StorageUsageSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var isClearing = false
    @Published private(set) var clearingCategory: StorageCategory?
    @Published private(set) var message: String?
    private let reader: StorageUsageReader
    private let audio: OfflineStore
    private let images: ImageCache
    private var reloadRequested = false

    init(reader: StorageUsageReader? = nil, audio: OfflineStore = .shared, images: ImageCache = .shared) {
        self.audio = audio
        self.images = images
        let musicCaches = Self.musicCacheDirectories
        #if os(iOS)
        let musicFiles = LocalMusicStoragePaths(documents: .documentsDirectory,
            musicFolder: LocalMusicLibrary.musicDirectory.lastPathComponent,
            downloadFolder: LocalMusicLibrary.downloadFolderName, extensions: LocalMusicLibrary.audioExtensions)
        let cacheRoot: URL? = HapticEnginePaths.isOfflineUITest ? nil : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        #else
        let musicFiles: LocalMusicStoragePaths? = nil
        let cacheRoot: URL? = nil
        #endif
        self.reader = reader ?? StorageUsageReader(
            roots: HapticEnginePaths.storageRoots + [images.directory, Bundle.main.bundleURL] + musicCaches,
            imageDirectory: images.directory, musicCacheDirectories: musicCaches,
            downloadDirectory: audio.directory.appendingPathComponent("downloads"),
            volumeURL: HapticEnginePaths.applicationSupport, appDataLocations: Self.appDataLocations,
            musicFiles: musicFiles, cacheRoot: cacheRoot, manualMusicRoot: ManualPlaybackCache.libraryRoot)
    }

    /// The song cache the player on this platform actually writes to.
    static var musicCacheDirectories: [URL] {
        // Decrypted Qishui songs are played from the temporary folder.
        #if os(macOS)
        [HapticEngineDirectories.caches("Audio"), QishuiAudio.directory]
        #else
        [AudioCache.shared.directory, QishuiAudio.directory, MusicSingingStems.directory]
        #endif
    }

    /// Where each kind of app data lives. Paths not listed count as `.other`.
    static var appDataLocations: [AppDataLocation] {
        let support = HapticEnginePaths.applicationSupport
        let network = HapticEnginePaths.networkCache
        func at(_ kind: AppDataKind, _ base: URL, _ names: String...) -> [AppDataLocation] {
            names.map { AppDataLocation(kind: kind, url: base.appendingPathComponent($0)) }
        }
        #if os(iOS)
        let extraLocations = [
            AppDataLocation(kind: .temporary, url: FileManager.default.temporaryDirectory),
            // The model manager reads ONNX, config and dictionary files here.
            // Unlike legacy support/Models, user-installed files are read-only in Storage.
            AppDataLocation(kind: .localModels, url: .documentsDirectory.appendingPathComponent("model", isDirectory: true))
        ]
        #else
        let extraLocations: [AppDataLocation] = []
        #endif
        return extraLocations
            + at(.library, support, "playlists", "platform-catalog.json")
            + at(.networkCache, network, "Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData")
            + at(.analysis, support, "Analysis")
            + at(.models, support, "Models")
            + at(.diagnostics, support, "Diagnostics", "seamtraces", "taps", "automix-feedback.jsonl")
            + at(.offlineIndex, support, "Offline")
            + at(.account, support, "cookies.json", "account-snapshot.json", "device-id")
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
        guard kind.isDeletable, !isClearing, !isLoading else { return }
        isClearing = true
        clearingAppData = kind
        message = nil
        defer { isClearing = false; clearingAppData = nil }
        if kind == .networkCache { URLCache.shared.removeAllCachedResponses() }
        let urls = Self.appDataLocations.filter { $0.kind == kind }.map(\.url)
        let keepAfter: Date? = kind == .temporary ? Date().addingTimeInterval(-Self.inUseWindow) : nil
        let failed = await Task.detached(priority: .userInitiated) {
            Self.remove(urls, keepingModifiedAfter: keepAfter, sparing: kind == .temporary ? [QishuiAudio.directory] : [])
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

    func reload(clearMessage: Bool = true) async {
        guard !Task.isCancelled else { return }
        guard !isLoading else { reloadRequested = true; return }
        if clearMessage { message = nil }
        isLoading = true
        defer { isLoading = false }
        repeat {
            reloadRequested = false
            do {
                let files = try await audio.storageFiles()
                let measured = await reader.read(audioFiles: files)
                guard !Task.isCancelled else { return }
                snapshot = measured
            } catch {
                var result = await reader.read(audioFiles: [])
                guard !Task.isCancelled else { return }
                result.partial = true
                result.unavailableCategories = [.musicCache, .downloads, .appData]
                snapshot = result
                message = HapticL10n.string( "部分存储信息不可用")
            }
        } while reloadRequested && !Task.isCancelled
    }

    func clear(_ category: StorageCategory) async {
        guard !isClearing, !isLoading else { return }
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
                #if os(macOS)
                await EngineAudioCache.shared.removeAll()
                #else
                PlayerService.shared.invalidateSingingCache()
                let clearedStems = await Task.detached(priority: .userInitiated) {
                    MusicSingingStems.clearCache()
                }.value
                PlayerService.shared.invalidateSingingCache()
                MusicAlignmentJobs.shared.display.singingCacheDidChange()
                guard clearedStems else { throw CocoaError(.fileWriteUnknown) }
                try await AudioCache.shared.clear()
                #endif
                let cutoff = Date().addingTimeInterval(-Self.inUseWindow)
                _ = await Task.detached(priority: .userInitiated) {
                    Self.remove([QishuiAudio.directory], keepingModifiedAfter: cutoff)
                }.value
                await DownloadManager.shared.refreshCachedTracks()
                message = HapticL10n.string( "歌曲缓存已清除")
            default: return
            }
        } catch { message = HapticL10n.string( "缓存清除失败") }
        await reload(clearMessage: false)
    }
}
