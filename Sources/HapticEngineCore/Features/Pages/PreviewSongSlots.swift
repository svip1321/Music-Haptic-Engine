import Foundation

/// Pure ordering logic: eight initial positions, never a limit on tracks.
enum PreviewSongSlotOrdering {
    static let minimum = 8
    static func reconcile(_ assigned: [String:String], paths: [String]) -> [String:String] {
        var unique = Set<String>()
        let paths = paths.map { $0.precomposedStringWithCanonicalMapping }.filter { unique.insert($0).inserted }
        let existing = Set(paths)
        let count = max(minimum, paths.count)
        var seen = Set<String>()
        var ordered: [String] = []
        var next: [String:String] = [:]
        for (key, raw) in assigned.sorted(by: { (Int($0.key) ?? Int.max) < (Int($1.key) ?? Int.max) }) {
            let path = raw.precomposedStringWithCanonicalMapping
            guard let slot = Int(key), slot >= 0, existing.contains(path), seen.insert(path).inserted else { continue }
            if paths.count > minimum {
                ordered.append(path)
            } else if slot < count {
                next[String(slot)] = path
            } else {
                ordered.append(path)
            }
        }
        ordered += paths.filter { !seen.contains($0) }
        if paths.count > minimum {
            return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { (String($0.offset), $0.element) })
        }
        var cursor = 0
        for path in ordered {
            while next[String(cursor)] != nil { cursor += 1 }
            next[String(cursor)] = path
            cursor += 1
        }
        return next
    }
}

#if os(iOS)
import SwiftUI
import AVFoundation

@MainActor final class PreviewSongSlots: ObservableObject {
    static let shared = PreviewSongSlots()
    private static let key = "hapticEngine.previewSlots.v1"
    @Published private(set) var assigned: [String:String] =
        UserDefaults.standard.dictionary(forKey: "hapticEngine.previewSlots.v1") as? [String:String] ?? [:]

    func path(for slot: Int) -> String? {
        assigned[String(slot)]
    }
    func track(for slot: Int, library: LocalMusicLibrary) -> Track? {
        guard let path = path(for: slot) else { return nil }
        return library.tracks.first { $0.localRelativePath?.precomposedStringWithCanonicalMapping == path.precomposedStringWithCanonicalMapping }
    }
    /// Files imports and explicit picker imports use the same index. Existing
    /// positions stay stable; fill unassigned slots with newly discovered tracks.
    func reconcile(_ tracks: [Track]) {
        let next = PreviewSongSlotOrdering.reconcile(assigned, paths: tracks.compactMap(\.localRelativePath))
        guard next != assigned else { return }
        assigned = next
        UserDefaults.standard.set(assigned, forKey: Self.key)
    }

    private enum ImportIssue: LocalizedError {
        case unsupportedCodec(String)
        case notIndexed
        var errorDescription: String? {
            switch self {
            case .unsupportedCodec(let ext): return "文件已保存，但系统无法解码此 \(ext.uppercased()) 音频。请检查文件完整性或格式。"
            case .notIndexed: return "文件已保存到音乐目录，暂未完成识别，请回到主页刷新。"
            }
        }
    }

    func importAudio(_ url: URL, into slot: Int, library: LocalMusicLibrary) async throws {
        guard slot >= 0, LocalMusicLibrary.audioExtensions.contains(url.pathExtension.lowercased()) else {
            throw CocoaError(.fileReadUnknown)
        }
        let file = try await Task.detached(priority:.utility) {
            try LocalAudioFileIndex.copyPickedFile(url,documents:.documentsDirectory)
        }.value
        let path=file.path
        guard await LocalAudioFileIndex.duration(file.url) != nil else {
            await library.refresh(afterChange:true)
            throw ImportIssue.unsupportedCodec(url.pathExtension)
        }
        // If the user added files while the picker was open, append rather
        // than overwrite an already assigned track.
        let destination = assigned[String(slot)] == nil ? slot :
            ((assigned.keys.compactMap(Int.init).max() ?? -1) + 1)
        assigned[String(destination)] = path
        UserDefaults.standard.set(assigned, forKey: Self.key)
        await library.refresh(afterChange:true)
        if !library.tracks.contains(where:{$0.localRelativePath?.precomposedStringWithCanonicalMapping==path}) {
            try? await Task.sleep(for:.milliseconds(500))
            await library.refresh(afterChange:true)
        }
        reconcile(library.tracks)
        guard library.tracks.contains(where:{$0.localRelativePath?.precomposedStringWithCanonicalMapping==path}) else {
            throw ImportIssue.notIndexed
        }
    }
}
#endif
