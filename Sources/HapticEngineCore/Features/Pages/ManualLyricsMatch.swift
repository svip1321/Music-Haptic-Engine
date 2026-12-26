import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ManualLyricsRequest: Identifiable {
    let id = UUID()
    let track: Track

    @MainActor var isLocalRecording: Bool {
        LocalMusicLibrary.isLocal(track)
    }

    @MainActor func storageKey() async -> String? {
        guard let file = LocalMusicLibrary.shared.fileURL(for: track) else { return nil }
        return await Task.detached(priority: .utility) {
            guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                  size > 0, let handle = try? FileHandle(forReadingFrom: file) else { return nil as String? }
            defer { try? handle.close() }
            do {
                let chunk = 32_768
                var hash = SHA256()
                hash.update(data: Data("\(size):".utf8))
                hash.update(data: try handle.read(upToCount: chunk) ?? Data())
                if size > chunk {
                    try handle.seek(toOffset: UInt64(max(chunk, size - chunk)))
                    hash.update(data: try handle.read(upToCount: chunk) ?? Data())
                }
                return "local:" + hash.finalize().map { String(format: "%02x", $0) }.joined()
            } catch { return nil }
        }.value
    }
}

extension Notification.Name {
    static let manualTrackArtworkChanged = Notification.Name("manualTrackArtworkChanged")
    static let localAutomaticArtworkChanged = Notification.Name("localAutomaticArtworkChanged")
}

@MainActor
enum ManualTrackArtwork {
    private static var residentAddresses: [MusicAlignmentTrackKey:(Date,URL)] = [:]
    static func cachedAddress(for track:Track) -> URL? {
        let key=MusicAlignmentTrackKey(track)
        guard let item=residentAddresses[key],Date().timeIntervalSince(item.0)<1800 else { return nil }
        return LocalArtworkStorage.rebased(item.1.absoluteString)
    }
    static func invalidateCachedAddresses() { residentAddresses.removeAll() }

    static func saved(for track: Track) async -> URL? {
        let request = ManualLyricsRequest(track: track)
        guard request.isLocalRecording, await ManualLyricsStore.shared.hasSavedMatches(),
              let key = await request.storageKey(), !Task.isCancelled,
              request.isLocalRecording else { return nil }
        let address=await ManualLyricsStore.shared.artwork(key)
        guard !Task.isCancelled else { return nil }
        let identity=MusicAlignmentTrackKey(track)
        if let address {
            if residentAddresses.count>=128,let first=residentAddresses.min(by:{$0.value.0<$1.value.0})?.key {
                residentAddresses[first]=nil
            }
            residentAddresses[identity]=(Date(),address)
        } else { residentAddresses[identity]=nil }
        return address
    }

    static func source(for candidate: LyricsCandidate, duration: TimeInterval) async -> URL? {
        if let url = safeURL(candidate.artworkURL) { return url }
        guard let album = candidate.album, !LyricsMatching.normalized(album).isEmpty else { return nil }
        let projection = Track(localID: 0, relativePath: "", title: candidate.title,
                               artists: candidate.artists.map { ArtistRef(id: 0, name: $0) },
                               albumName: album, seconds: duration)
        return safeURL(await AlternativeLyricsAPI.matchingArtwork(for: projection, requiringAlbum: true))
    }

    static func safeURL(_ value: String?) -> URL? {
        guard let url = value?.resizedImageURL(512), url.scheme == "https",
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func jpeg(for url: URL) async -> Data? {
        guard let image = await ImageCache.shared.image(for: url), !Task.isCancelled,
              image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, 512 / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.84) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return data.count <= 512 * 1024 ? data : nil
    }
}

actor ManualLyricsStore {
    static let shared = ManualLyricsStore()
    private struct Saved: Codable {
        let source: LyricsSource
        let response: LyricResponse
        let artworkScope: String?
    }

    private let root: URL
    private var hasMatches: Bool?
    init(root: URL = .applicationSupportDirectory.appendingPathComponent("ManualLyrics-v1", isDirectory: true)) {
        self.root = root
    }

    private func location(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest).appendingPathExtension("json")
    }
    func authoredSourceStamp(_ key: String) -> LyricSourceFileStamp { .init(location(key)) }

    func hasSavedMatches() -> Bool {
        if let hasMatches { return hasMatches }
        let exists = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?.contains {
            $0.hasSuffix(".json")
        } ?? false
        hasMatches = exists
        return exists
    }

    private func record(_ key: String) -> Saved? {
        guard let data = try? Data(contentsOf: location(key)) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    func read(_ key: String) -> LyricsSelection? {
        record(key).map { LyricsSelection(source: $0.source, response: $0.response) }
    }

    private func artworkLocation(_ key: String) -> URL {
        location(key).deletingPathExtension().appendingPathExtension("artwork.json")
    }

    func artwork(_ key: String) -> URL? {
        if let data = try? Data(contentsOf: artworkLocation(key)),
           let scope = try? JSONDecoder().decode(String.self, from: data),
           let url = LocalArtworkStorage.existing(scope) { return url }
        return record(key)?.artworkScope.flatMap(LocalArtworkStorage.existing)
    }

    func saveArtwork(_ cover: Data, key: String) throws {
        guard !cover.isEmpty, cover.count <= 512 * 1024,
              (try? LocalArtworkStorage.load(cover)) != nil else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: cover).map { String(format: "%02x", $0) }.joined()
        let scope = "manual-track-artwork:" + key + ":" + digest
        _ = try LocalArtworkStorage.write(cover, scope: scope)
        try JSONEncoder().encode(scope).write(to: artworkLocation(key), options: .atomic)
        hasMatches = true
    }

    @discardableResult
    func save(_ selection: LyricsSelection, key: String, cover: Data? = nil) throws -> Bool {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var artworkScope = record(key)?.artworkScope
        var addedCover = false
        if let cover, !cover.isEmpty, cover.count <= 512 * 1024,
           (try? LocalArtworkStorage.load(cover)) != nil {
            let digest = SHA256.hash(data: cover).map { String(format: "%02x", $0) }.joined()
            let candidate = "manual-track-artwork:" + key + ":" + digest
            if (try? LocalArtworkStorage.write(cover, scope: candidate)) != nil {
                artworkScope = candidate
                addedCover = true
                try? JSONEncoder().encode(candidate).write(to: artworkLocation(key), options: .atomic)
            }
        }
        let data = try JSONEncoder().encode(Saved(source: selection.source, response: selection.response, artworkScope: artworkScope))
        try data.write(to: location(key), options: .atomic)
        hasMatches = true
        return addedCover
    }
}

/// User-visible offline lyrics. Audio-file digests and platform recording IDs
/// are distinct namespaces; neither filenames nor titles are cache identities.
actor DeviceLyricsFolder {
    static let shared = DeviceLyricsFolder()
    private struct Record: Codable {
        let source: LyricsSource
        let response: LyricResponse
    }

    private let root: URL
    init(root: URL = .documentsDirectory.appendingPathComponent("lyrics", isDirectory: true)) {
        self.root = root
    }

    nonisolated static func downloadKey(for track: Track) -> String {
        "download:" + track.provider.rawValue + ":" + String(track.id)
    }

    private func file(_ key: String, manual: Bool) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent((manual ? "manual-" : "cached-") + hash + ".json")
    }

    func authoredSourceStamps(_ key: String) -> [LyricSourceFileStamp] {
        [.init(file(key, manual: true)), .init(file(key, manual: false))]
    }

    func read(_ key: String, manual: Bool = false) -> LyricsSelection? {
        let path = file(key, manual: manual)
        guard let values = try? path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...4_000_000).contains(size),
              let data = try? Data(contentsOf: path),
              let record = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
        return LyricsSelection(source: record.source, response: record.response)
    }

    func save(_ selection: LyricsSelection, key: String, manual: Bool = false) throws {
        if !manual, read(key) != nil { return }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else { throw CocoaError(.fileWriteInvalidFileName) }
        let data = try JSONEncoder().encode(Record(source: selection.source, response: selection.response))
        guard data.count <= 4_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: file(key, manual: manual), options: .atomic)
    }
}

struct ManualLyricsMatchSheet: View {
    let request: ManualLyricsRequest
    let coverOnly: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var searchSource:LyricsSource = .automatic
    @Environment(\.locale) private var locale
    @State private var candidates: [LyricsCandidate] = []
    @State private var selected: Int?
    @State private var selectedArtwork: URL?
    @State private var task: Task<Void, Never>?
    @State private var working = false
    @State private var notice: String?

    init(request: ManualLyricsRequest, coverOnly: Bool = false) {
        self.request = request
        self.coverOnly = coverOnly
        _title = State(initialValue: LyricsTitle.localLookupTitle(request.track.name))
        _artist = State(initialValue: request.track.artistNames)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("输入歌曲信息") {
                    TextField("歌曲名称", text: $title).accessibilityIdentifier("manualLyricTitle").hapticSettingsInk()
                    TextField("歌手名称", text: $artist).accessibilityIdentifier("manualLyricArtist").hapticSettingsInk()
                    Picker(HapticL10n.raw("歌词来源",locale:locale),selection:$searchSource) {
                        ForEach(LyricsSource.localChoices) { option in
                            Text(verbatim:HapticL10n.raw(option.title,locale:locale)).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    .hapticSettingsInk(.button)
                    .accessibilityIdentifier("manualLyricsSearchSource")
                    Button(coverOnly ? "搜索封面" : "搜索歌词", action: search)
                        .disabled(working || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).appPageControlMotion()
                    if working { ProgressView().accessibilityLabel("正在查找歌词").hapticSettingsInk(.button) }
                    if let notice { Text(HapticL10n.raw(notice)).foregroundStyle(.secondary).hapticSettingsInk() }
                }
                if !candidates.isEmpty {
                    Section("选择匹配版本") {
                        ForEach(candidates.indices, id: \.self) { index in
                            let candidate = candidates[index]
                            Button {
                                selected = index
                            } label: {
                                HStack {
                                    let cover = selected == index ? selectedArtwork ?? ManualTrackArtwork.safeURL(candidate.artworkURL) : ManualTrackArtwork.safeURL(candidate.artworkURL)
                                    CachedAsyncImage(url: cover, animated: false) {
                                        Image(systemName: "music.note").foregroundStyle(.secondary)
                                    }
                                    .frame(width: 42, height: 42)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                    .hapticSettingsInk(.card)
                                    .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(candidate.title).foregroundStyle(.primary).hapticSettingsInk()
                                        let details = [candidate.artists.joined(separator: " / "), HapticL10n.raw(candidate.source.title,locale:locale),
                                                       durationLabel(candidate.duration), candidate.album ?? ""].filter { !$0.isEmpty }
                                        Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).hapticSettingsInk()
                                        if let excerpt = LyricsParser.parse(candidate.response).lines.first(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.text {
                                            Text(excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(2).hapticSettingsInk()
                                        }
                                    }
                                    Spacer()
                                    if selected == index { Image(systemName: "checkmark.circle.fill").hapticSettingsInk(.button) }
                                }
                            }
                            .accessibilityAddTraits(selected == index ? .isSelected : [])
                        }
                    }
                }
            }
            .hapticSettingsForm()
            .hapticSettingsDetailTitle(coverOnly ? "匹配专辑封面" : "手动匹配歌词", forceLocal: true)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.appPageControlMotion() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(selected == nil || working).appPageControlMotion()
                }
            }
        }
        // The separate sheet owns its own entry cue; never make the retained
        // Settings stack spring behind it or replay the parent's last tap.
        .environment(\.appPageElementCue, nil)
        .environment(\.appPageSongMotionChannel, nil)
        .environment(\.pushedDestination, nil)
        .onChange(of: title) { _ in discardCandidates() }
        .onChange(of: artist) { _ in discardCandidates() }
        .onChange(of: searchSource) { _ in discardCandidates() }
        .task(id: selected) {
            selectedArtwork = nil
            guard let selected, candidates.indices.contains(selected) else { return }
            let url = await ManualTrackArtwork.source(for: candidates[selected], duration: request.track.duration)
            if !Task.isCancelled { selectedArtwork = url }
        }
        .onDisappear { task?.cancel() }
    }

    private func durationLabel(_ duration: TimeInterval?) -> String {
        guard let duration, duration.isFinite, duration > 0, duration < 86_400 else { return "" }
        return String(format: "%d:%02d", Int(duration) / 60, Int(duration) % 60)
    }

    private func discardCandidates() {
        task?.cancel()
        working = false
        candidates = []
        selected = nil
        selectedArtwork = nil
        notice = nil
    }

    private func search() {
        discardCandidates()
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artists = LyricsMatching.artists(in: artist).map { ArtistRef(id: 0, name: $0) }
        guard !name.isEmpty, !artists.isEmpty else { return }
        let projected = Track(localID: request.track.id, relativePath: "", title: name, artists: artists,
                              albumName: "", seconds: request.track.duration)
        working = true
        let selectedSource=searchSource
        task = Task {
            let results = await AlternativeLyricsAPI.manualCandidates(for: projected,source:selectedSource)
            guard !Task.isCancelled else { return }
            candidates = results
            working = false
            notice = results.isEmpty ? "没有找到时长和版本相符的歌词；可检查歌手和歌名后重试。" : nil
        }
    }

    private func save() {
        guard let selected, candidates.indices.contains(selected), request.isLocalRecording else {
            notice = "歌曲已经变更，请重新打开。"
            return
        }
        let result = candidates[selected]
        working = true
        task = Task {
            guard let key = await request.storageKey(), request.isLocalRecording else {
                working = false
                notice = "歌曲已经变更，请重新打开。"
                return
            }
            guard !Task.isCancelled else { return }
            do {
                let url: URL?
                if let selectedArtwork { url = selectedArtwork }
                else { url = await ManualTrackArtwork.source(for: result, duration: request.track.duration) }
                let cover: Data?
                if let url { cover = await ManualTrackArtwork.jpeg(for: url) } else { cover = nil }
                guard !Task.isCancelled, request.isLocalRecording else {
                    working = false
                    return
                }
                if coverOnly {
                    guard let cover else {
                        working = false
                        notice = "未找到可用的专辑封面，请选择其他版本。"
                        return
                    }
                    try await ManualLyricsStore.shared.saveArtwork(cover, key: key)
                    ManualTrackArtwork.invalidateCachedAddresses(); NotificationCenter.default.post(name: .manualTrackArtworkChanged, object: nil)
                    await PlayerService.shared.reloadManualLyrics(for: request, lyricsChanged: false)
                    ToastCenter.shared.show("封面已保存，歌词保持不变")
                    dismiss()
                    return
                }
                let addedCover = try await ManualLyricsStore.shared.save(
                    LyricsSelection(source: result.source, response: result.response), key: key, cover: cover)
                if key.hasPrefix("local:") {
                    try await DeviceLyricsFolder.shared.save(
                        LyricsSelection(source: result.source, response: result.response), key: key, manual: true)
                }
                guard !Task.isCancelled else { return }
                if addedCover { ManualTrackArtwork.invalidateCachedAddresses(); NotificationCenter.default.post(name: .manualTrackArtworkChanged, object: nil) }
                await PlayerService.shared.reloadManualLyrics(for: request)
                ToastCenter.shared.show(addedCover ? "歌词和封面已保存" : "歌词已保存，保留原封面")
                dismiss()
            } catch {
                working = false
                notice = HapticL10n.string("保存失败：\(error.localizedDescription)")
            }
        }
    }
}

struct LocalSongDirectory: Identifiable {
    let id = UUID()
    let url: URL
}

/// Use the supported Files picker, with the checked local parent as its initial
/// directory. Merely browsing or selecting does not import or move anything.
struct LocalSongDirectoryBrowser: UIViewControllerRepresentable {
    let directory: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.audio], asCopy: false)
        controller.directoryURL = directory
        controller.allowsMultipleSelection = false
        return controller
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
