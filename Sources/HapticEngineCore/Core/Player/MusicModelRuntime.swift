#if os(iOS)
import Foundation
import HapticEngineORT

enum MusicSOFALanguage: String, CaseIterable, Identifiable, Sendable {
    case zh, ko, en, ja
    var id: String { rawValue }
    var label: String {
        switch self { case .zh: return "中文"; case .ko: return "韩语"; case .en: return "英语"; case .ja: return "日语" }
    }
    var diagnostic: ModelAlignmentDiagnostics.Model {
        switch self { case .zh: return .sofaMandarin; case .ko: return .sofaKorean; case .en: return .sofaEnglish; case .ja: return .sofaJapanese }
    }
    var fingerprint: (bytes: Int, model: String, config: String) {
        switch self {
        case .zh: return (406668551, "5991ed32ab0e04078afe387fa44fe98f0b5c0aef7c0004da5f8afa86040e9bb4", "ac298de968d2ed72f3939077caa83d512ae2a2cb57620dc01e22a9a944003473")
        case .ko: return (406665951, "25560f98ffdc9bfb1d7127e8342482b9500c7d059ae83b00faa5fdb7fa8d364f", "bcd30a3d38d6e10a207d50d90a0363892600429eca8c0f4a1a14755927443ec5")
        case .en: return (406660751, "df6f21baf49e6486b42526aed344672f4a3731092534f1050a4dccc557b8ae01", "de1ae854ce2425fce52c41b3386d0a1b0497742a2d4e8b6b2a94521512f38d95")
        case .ja: return (406664911, "9a8539e9544b490285ffdccf8f4ebd24b6ad7923f104d49bfca07b6f901acad6", "8b86841adf2abbd90fd80f875485b46a80453a2ffacb7797399e4b716e3a68eb")
        }
    }
}

actor MusicModelRuntime {
    static let shared = MusicModelRuntime()
    enum Failure: Error { case missing, invalid, load, inference }
    private struct SOFAConfig: Decodable {
        let schemaVersion: Int
        let language: String
        let sampleRate: Int
        let hopLength: Int
        let scaleFactor: Int
        let vocabularySize: Int
        let phonemes: [String: Int]
    }

    private var modelFolder: URL? {
        HapticEnginePaths.modelDirectory
    }

    enum FilePresence: Equatable, Sendable {
        case missing, missingConfig, missingDictionary, unexpectedSize, present
    }

    func phoneModelFiles(_ language: MusicSOFALanguage) -> FilePresence {
        guard let folder = modelFolder else { return .missing }
        func info(_ name: String) -> URLResourceValues? {
            let file = folder.appendingPathComponent(name)
            guard let v = try? file.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                  v.isRegularFile == true, v.isSymbolicLink != true else { return nil }
            return v
        }
        guard let weights = info("SOFA-\(language.rawValue).onnx") else { return .missing }
        guard let config = info("SOFA-\(language.rawValue)-config.json") else { return .missingConfig }
        guard weights.fileSize == language.fingerprint.bytes, let count = config.fileSize,
              (1...65536).contains(count) else { return .unexpectedSize }
        if language == .en {
            guard let dict = info(MusicEnglishPronunciation.filename) else { return .missingDictionary }
            guard dict.fileSize == MusicEnglishPronunciation.expectedBytes else { return .unexpectedSize }
        }
        return .present
    }

    func phoneModelFiles() -> [MusicSOFALanguage: FilePresence] {
        Dictionary(uniqueKeysWithValues: MusicSOFALanguage.allCases.map { ($0, phoneModelFiles($0)) })
    }

    /// Local and explicit; no network requests and no audio playback.
    func checkUVR(_ model: MusicVocalModel) async throws {
        try await logged(model: model.diagnostic) {
            guard let folder = modelFolder else { throw Failure.missing }
            let file = model.file(in: folder)
            guard FileManager.default.fileExists(atPath: file.path) else { throw Failure.missing }
            guard try MusicModelAssets.verify(url: file, bytes: model.bytes, sha: model.sha) else { throw Failure.invalid }
            guard let session = file.path.withCString({ haptic_engine_ort_open($0) }) else { throw Failure.load }
            defer { haptic_engine_ort_close(session) }
            // Use the same signal preparation, ONNX shape and stereo
            // reconstruction as actual alignment, with no playback.
            let rate = UVRMDXSignal.sampleRate
            let pcm = (0..<rate).map { i in
                0.17 * sin(2 * Float.pi * 241 * Float(i) / Float(rate)) +
                0.05 * sin(2 * Float.pi * 437 * Float(i) / Float(rate))
            }
            let output = try await MusicAlignmentInference.separate(left: pcm, right: pcm,
                session: session, model: model, wait: { try Task.checkCancellation() }, progress: nil)
            guard output.count == pcm.count, output.allSatisfy(\.isFinite),
                  output.contains(where: { abs($0) > 0.000001 }) else { throw Failure.inference }
        }
    }

    func checkSOFA(_ language: MusicSOFALanguage) async throws {
        try await logged(model: language.diagnostic) {
            guard let folder = modelFolder else { throw Failure.missing }
            let model = folder.appendingPathComponent("SOFA-\(language.rawValue).onnx")
            let config = folder.appendingPathComponent("SOFA-\(language.rawValue)-config.json")
            guard [model, config].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                throw Failure.missing
            }
            let identity = language.fingerprint
            let props = try config.resourceValues(forKeys: [.fileSizeKey])
            guard let bytes = props.fileSize, (1...65_536).contains(bytes),
                  try MusicModelAssets.verify(url: config, bytes: bytes, sha: identity.config),
                  try MusicModelAssets.verify(url: model, bytes: identity.bytes, sha: identity.model) else {
                throw Failure.invalid
            }
            let cfg = try JSONDecoder().decode(SOFAConfig.self, from: Data(contentsOf: config))
            guard cfg.schemaVersion == 1, cfg.language == language.rawValue,
                  (8_000...48_000).contains(cfg.sampleRate), (1...4_096).contains(cfg.hopLength),
                  (1...16).contains(cfg.scaleFactor), (2...256).contains(cfg.vocabularySize) else { throw Failure.invalid }
            var phones = Array(Set(cfg.phonemes.values.filter { $0 > 1 && $0 < cfg.vocabularySize }))
                .sorted().prefix(3).map(Int64.init)
            guard !phones.isEmpty else { throw Failure.invalid }
            guard let session = model.path.withCString({ haptic_engine_ort_open($0) }) else { throw Failure.load }
            defer { haptic_engine_ort_close(session) }
            let sampleCount = cfg.sampleRate
            let frames = sampleCount * cfg.scaleFactor / cfg.hopLength
            var audio = (0..<sampleCount).map { i -> Float in
                let t = Double(i) / Double(sampleCount)
                return Float(0.05 * sin(2 * .pi * (185 * t + 27 * t * t)))
            }
            var diff = [Float](repeating: 0, count: frames)
            var edges = diff
            var probabilities = [Float](repeating: 0, count: frames * cfg.vocabularySize)
            let ran = audio.withUnsafeMutableBufferPointer { a in
                phones.withUnsafeMutableBufferPointer { p in
                    diff.withUnsafeMutableBufferPointer { d in
                        edges.withUnsafeMutableBufferPointer { e in
                            probabilities.withUnsafeMutableBufferPointer { v in
                                haptic_engine_ort_sofa(session, a.baseAddress, a.count, Int64(frames),
                                              p.baseAddress, p.count, cfg.vocabularySize,
                                              d.baseAddress, e.baseAddress, v.baseAddress)
                            }
                        }
                    }
                }
            }
            guard ran == 1, diff.allSatisfy(\.isFinite), edges.allSatisfy(\.isFinite),
                  probabilities.allSatisfy(\.isFinite) else { throw Failure.inference }
        }
    }

    private func logged(model: ModelAlignmentDiagnostics.Model, execute: () async throws -> Void) async throws {
        let id = UUID()
        let start = ContinuousClock.now
        await ModelAlignmentDiagnostics.shared.record(run: id, model: model, stage: .load, outcome: .started)
        do {
            try Task.checkCancellation()
            try await execute()
            try Task.checkCancellation()
            let ms = Self.milliseconds(start)
            await ModelAlignmentDiagnostics.shared.record(run: id, model: model, stage: .load, outcome: .completed, elapsedMs: ms)
        } catch {
            let reason: ModelAlignmentDiagnostics.Reason
            switch error {
            case Failure.missing, Failure.invalid: reason = .integrityMismatch
            default: reason = .runtime
            }
            let cancelled = Task.isCancelled || error is CancellationError
            await ModelAlignmentDiagnostics.shared.record(run: id, model: model, stage: .load,
                outcome: cancelled ? .cancelled : .failed,
                reason: cancelled ? nil : reason, elapsedMs: Self.milliseconds(start))
            throw error
        }
    }

    private static func milliseconds(_ start: ContinuousClock.Instant) -> Int {
        let c = start.duration(to: .now).components
        return Int(Double(c.seconds) * 1_000 + Double(c.attoseconds) / 1e15)
    }
}
#endif

