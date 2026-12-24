#if os(iOS)
import CryptoKit
import Foundation

enum MusicVocalModel: String, CaseIterable, Identifiable, Sendable {
    case kimVocal2, original9482
    var id: String { rawValue }
    private static let key = "music.selectedVocalModel.v1"
    static var selected: Self {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .kimVocal2
    }
    static func select(_ model: Self) { UserDefaults.standard.set(model.rawValue, forKey: key) }

    var label: String { self == .kimVocal2 ? "Kim Vocal 2" : "UVR 9482" }
    var filename: String { self == .kimVocal2 ? "Kim_Vocal_2.onnx" : "UVR_MDXNET_9482.onnx" }
    var bytes: Int { self == .kimVocal2 ? 66_759_214 : 29_704_436 }
    var sha: String {
        self == .kimVocal2 ? "ce74ef3b6a6024ce44211a07be9cf8bc6d87728cc852a68ab34eb8e58cde9c8b"
                           : "f4f365207c56deb115bceedff3ad8fe98a751c745f9e370cecec6226b8b47184"
    }
    var separatorID: String {
        self == .kimVocal2 ? MusicAlignmentSidecar.activeSeparatorID
                           : MusicAlignmentSidecar.original9482SeparatorID
    }
    var diagnostic: ModelAlignmentDiagnostics.Model { self == .kimVocal2 ? .kimVocal2 : .uvr9482Original }
    var profile: UVRMDXSignal.Profile { self == .kimVocal2 ? .kimVocal2 : .original9482 }
    static func fromSeparator(_ id: String?) -> Self? { allCases.first { $0.separatorID == id } }

    func file(in directory: URL) -> URL {
        let standard = directory.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: standard.path) { return standard }
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                    options: .skipsHiddenFiles)) ?? []
        return entries.first { $0.lastPathComponent.caseInsensitiveCompare(filename) == .orderedSame } ?? standard
    }
}

actor MusicModelAssets {
    enum State: Equatable, Sendable { case missing, invalid, verified }
    struct VocalRow: Identifiable, Sendable {
        let id: String
        let label: String
        let model: MusicVocalModel?
        let state: State
    }
    static let shared = MusicModelAssets()
    private let directory: URL

    init(directory: URL? = nil) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? HapticEnginePaths.modelDirectory ?? docs.appendingPathComponent("model", isDirectory: true)
    }

    func vocalInventory() -> [VocalRow] {
        let known = MusicVocalModel.allCases.map { model in
            let file = model.file(in: directory)
            let state: State = !FileManager.default.fileExists(atPath: file.path) ? .missing
                : ((try? Self.verify(url: file, bytes: model.bytes, sha: model.sha)) == true ? .verified : .invalid)
            return VocalRow(id: model.id, label: model.label, model: model, state: state)
        }
        let extensions: Set<String> = ["onnx", "ckpt", "pth", "pt", "ort", "mlmodel", "mlpackage", "mlmodelc", "safetensors", "tflite", "gguf"]
        let sofa = Set(MusicSOFALanguage.allCases.map { "sofa-\($0.rawValue).onnx" })
        let names = Set(MusicVocalModel.allCases.map { $0.filename.lowercased() })
        let extras = ((try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles)) ?? []).filter { url in
                let ext = url.pathExtension.lowercased()
                let filename = url.lastPathComponent.lowercased()
                guard extensions.contains(ext), !sofa.contains(filename), !names.contains(filename),
                      let meta = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]),
                      meta.isSymbolicLink != true else { return false }
                return meta.isRegularFile == true || (meta.isDirectory == true && ["mlpackage", "mlmodelc"].contains(ext))
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return known + extras.map {
            VocalRow(id: "file:" + $0.lastPathComponent, label: $0.lastPathComponent, model: nil, state: .invalid)
        }
    }

    static func verify(url: URL, bytes: Int, sha: String) throws -> Bool {
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true, meta.fileSize == bytes else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        var total = 0
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
            total += chunk.count
            if total > bytes { return false }
        }
        return total == bytes && digest.finalize().map { String(format: "%02x", $0) }.joined() == sha
    }
}
#endif
