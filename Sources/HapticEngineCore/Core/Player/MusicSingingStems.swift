import AVFoundation
import CryptoKit
import Darwin
import Foundation

/// Private, content-addressed storage. Only an atomic directory publication
/// containing both verified tracks is visible to the playback engine.
enum MusicSingingStems {
    static let sampleRate = 44_100
    struct Pair: Sendable, Equatable {
        let vocal: URL
        let accompaniment: URL
        let frameCount: Int64
    }
    struct VocalTrack: Sendable, Equatable {
        let vocal: URL
        let frameCount: Int64
        let recordingSHA256: String
        let modelSHA256: String
    }
    enum Failure: Error { case invalidSource, invalidTile, invalidPair, insufficientSpace }
    private struct AnalysisManifest: Codable {
        let schema: Int
        let recordingSHA256: String
        let modelSHA256: String
        let frameCount: Int64
    }
    private struct Manifest: Codable {
        let frameCount: Int64
        let model: String
        let modelSHA256: String?
    }
    private static let legacyKimSHA256 = "ce74ef3b6a6024ce44211a07be9cf8bc6d87728cc852a68ab34eb8e58cde9c8b"
    private static let version = "KimVocal2-stereo-v1"
    private static let files = FileManager.default
    private static let resumeFolder = ".resume-v1"
    private static let analysisFolder = ".analysis-v1"
    private static let tombstonePrefix = ".MusicSingingStems-cleared-"
    private static let resumeTTL: TimeInterval = 7 * 24 * 60 * 60
    private static let resumeBudget: Int64 = 768 << 20
    private static let tileHeaderBytes = 32

    private struct CheckpointIdentity: Codable, Equatable {
        let recording: String
        let modelSHA256: String
        let model: String
        let frameCount: Int
        let sampleRate: Int
        let stride: Int
        let outputSamples: Int
    }

    private final class CacheAccess: @unchecked Sendable {
        let lock = NSLock()
        var generation = 0
        var retained: [URL: Int] = [:]
        func withLock<T>(_ operation: () throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try operation()
        }
    }
    private static let cacheAccess = CacheAccess()

    static let directory: URL = (files.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? files.temporaryDirectory).appendingPathComponent("MusicSingingStems", isDirectory: true)
    private static func valid(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func pair(_ directory: URL, modelSHA256: String? = nil) -> Pair? {
        let vocal = directory.appendingPathComponent("vocals.caf")
        let music = directory.appendingPathComponent("accompaniment.caf")
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard ownedDirectory(directory), let size = regularFileSize(manifestURL), (1...4096).contains(size),
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.model == version, manifest.frameCount > 0,
              valid(manifest.modelSHA256 ?? legacyKimSHA256),
              modelSHA256 == nil || modelSHA256 == (manifest.modelSHA256 ?? legacyKimSHA256),
              regularFileSize(vocal) != nil, regularFileSize(music) != nil,
              let v = try? AVAudioFile(forReading: vocal), let m = try? AVAudioFile(forReading: music),
              [v, m].allSatisfy({ $0.length == manifest.frameCount
                  && $0.fileFormat.sampleRate == Double(sampleRate) && $0.fileFormat.channelCount == 2
                  && $0.fileFormat.isInterleaved && $0.fileFormat.commonFormat == .pcmFormatFloat32 })
        else { return nil }
        return Pair(vocal: vocal, accompaniment: music, frameCount: manifest.frameCount)
    }
    private static func analysisDirectory(_ base:URL,digest:String,modelSHA256:String)->URL {
        base.appendingPathComponent(analysisFolder,isDirectory:true)
            .appendingPathComponent(digest+"-"+modelSHA256,isDirectory:true)
    }
    private static func analysisVocal(_ folder:URL,digest:String,modelSHA256:String)->VocalTrack? {
        let audio=folder.appendingPathComponent("vocals.caf")
        let manifest=folder.appendingPathComponent("manifest.json")
        guard ownedDirectory(folder),let size=regularFileSize(manifest),(1...4096).contains(size),
              let data=try? Data(contentsOf:manifest),
              let identity=try? JSONDecoder().decode(AnalysisManifest.self,from:data),
              identity.schema==1,identity.recordingSHA256==digest,identity.modelSHA256==modelSHA256,
              identity.frameCount>0,regularFileSize(audio) != nil,
              let file=try? AVAudioFile(forReading:audio),file.length==identity.frameCount,
              file.fileFormat.sampleRate==Double(sampleRate),file.fileFormat.channelCount==2,
              file.fileFormat.commonFormat == .pcmFormatFloat32,file.fileFormat.isInterleaved else{return nil}
        return .init(vocal:audio,frameCount:identity.frameCount,recordingSHA256:digest,modelSHA256:modelSHA256)
    }
    /// Exact model + exact original recording only. A valid exported Kim
    /// pair has priority. Analysis-only files are never singing eligibility.
    static func lookupVocal(recordingSHA256:String,modelSHA256:String,base:URL=directory,expectedFrameCount:Int64?=nil)->VocalTrack? {
        guard valid(recordingSHA256),valid(modelSHA256) else{return nil}
        return cacheAccess.withLock{
            if let saved=pair(base.appendingPathComponent(recordingSHA256,isDirectory:true),modelSHA256:modelSHA256),
               expectedFrameCount==nil || saved.frameCount==expectedFrameCount {
                return .init(vocal:saved.vocal,frameCount:saved.frameCount,recordingSHA256:recordingSHA256,modelSHA256:modelSHA256)
            }
            guard let saved=analysisVocal(analysisDirectory(base,digest:recordingSHA256,modelSHA256:modelSHA256),
                                 digest:recordingSHA256,modelSHA256:modelSHA256),
                  expectedFrameCount==nil || saved.frameCount==expectedFrameCount else{return nil}
            return saved
        }
    }
    /// Read original global sample coordinates without ms rounding, resampling,
    /// normalization, stretching or re-applying a seam crossfade.
    static func readVocal(_ track:VocalTrack,range:Range<Int>) throws -> UVRMDXSignal.Stereo {
        try Task.checkCancellation()
        return try cacheAccess.withLock{
            guard range.lowerBound>=0,range.upperBound>range.lowerBound,
                  range.count<=sampleRate*24+MusicVocalBlockPlan.outputSamples,
                  range.lowerBound<Int(track.frameCount),regularFileSize(track.vocal) != nil else{throw Failure.invalidSource}
            let file=try AVAudioFile(forReading:track.vocal,commonFormat:.pcmFormatFloat32,interleaved:false)
            let format=file.processingFormat
            guard file.length==track.frameCount,format.sampleRate==Double(sampleRate),
                  format.channelCount==2 else{throw Failure.invalidSource}
            let end=min(range.upperBound,Int(track.frameCount)),count=end-range.lowerBound
            guard count>0,let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count)) else{throw Failure.invalidTile}
            file.framePosition=AVAudioFramePosition(range.lowerBound)
            try file.read(into:buffer,frameCount:AVAudioFrameCount(count))
            guard Int(buffer.frameLength)==count,let channels=buffer.floatChannelData else{throw Failure.invalidTile}
            let left=Array(UnsafeBufferPointer(start:channels[0],count:count))
            let right=Array(UnsafeBufferPointer(start:channels[1],count:count))
            guard left.allSatisfy(\.isFinite),right.allSatisfy(\.isFinite) else{throw Failure.invalidTile}
            return .init(left:left,right:right)
        }
    }

    static func hasCandidates(base: URL = directory) -> Bool {
        guard let contents = try? files.contentsOfDirectory(atPath: base.path) else { return false }
        return contents.contains(where: valid)
    }
    private static func children(_ root: URL) -> [URL] {
        (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [
            .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey
        ])) ?? []
    }
    private static func ownedDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
    private static func regularFileSize(_ file: URL) -> Int? {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return values.fileSize
    }
    private static func directBytes(_ root: URL) -> Int64 {
        children(root).reduce(0) { $0 + Int64(regularFileSize($1) ?? 0) }
    }
    private static func checkpointName(_ name: String) -> Bool {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { valid(String($0)) }
    }
    static func cacheBytes(base: URL = directory) -> Int64 {
        let official = children(base).filter { valid($0.lastPathComponent) && ownedDirectory($0) }
            .reduce(Int64(0)) { $0 + directBytes($1) }
        let analysis=base.appendingPathComponent(analysisFolder,isDirectory:true)
        let analysisBytes=ownedDirectory(analysis) ? children(analysis).filter{checkpointName($0.lastPathComponent) && ownedDirectory($0)}
            .reduce(Int64(0)){$0+directBytes($1)}:0
        let resume = base.appendingPathComponent(resumeFolder, isDirectory: true)
        guard ownedDirectory(resume) else { return official+analysisBytes }
        return children(resume).filter { checkpointName($0.lastPathComponent) && ownedDirectory($0) }
            .reduce(official+analysisBytes) { $0 + directBytes($1) }
    }

    /// The throwaway CAF assembly is never reused; validated Kim checkpoints are.
    static func cleanAbandonedDrafts(base: URL = directory) -> Int {
        cacheAccess.withLock {
            var removed = pruneCheckpoints(base: base)
            // A previous clear may have been interrupted after its atomic unlink.
            for candidate in children(base.deletingLastPathComponent()) {
                let name = candidate.lastPathComponent
                guard name.hasPrefix(tombstonePrefix), UUID(uuidString: String(name.dropFirst(tombstonePrefix.count))) != nil,
                      ownedDirectory(candidate) else { continue }
                if (try? files.removeItem(at: candidate)) != nil { removed += 1 }
            }
            for candidate in children(base) {
                let name = candidate.lastPathComponent
                guard name.hasPrefix(".draft-"), UUID(uuidString: String(name.dropFirst(7))) != nil,
                      cacheAccess.retained[candidate] == nil, ownedDirectory(candidate) else { continue }
                if (try? files.removeItem(at: candidate)) != nil { removed += 1 }
            }
            if cacheAccess.retained.isEmpty {
                let analysis=base.appendingPathComponent(analysisFolder,isDirectory:true)
                if ownedDirectory(analysis) {
                    for folder in children(analysis) where checkpointName(folder.lastPathComponent) && ownedDirectory(folder) {
                        let recording=String(folder.lastPathComponent.prefix(64)),hash=String(folder.lastPathComponent.suffix(64))
                        guard let saved=analysisVocal(folder,digest:recording,modelSHA256:hash),
                              let exported=pair(base.appendingPathComponent(recording,isDirectory:true),modelSHA256:hash),
                              exported.frameCount==saved.frameCount else{continue}
                        if (try? files.removeItem(at:folder)) != nil {removed+=1}
                    }
                }
            }
            return removed
        }
    }

    /// Under the cache lock. Never remove active/paused drafts, other files, or
    /// final playable tracks. A checkpoint that has served a final pair is redundant.
    @discardableResult
    private static func pruneCheckpoints(base: URL, keeping: URL? = nil, now: Date = .now) -> Int {
        let root = base.appendingPathComponent(resumeFolder, isDirectory: true)
        guard ownedDirectory(root) else { return 0 }
        let candidates = children(root).filter {
            checkpointName($0.lastPathComponent) && ownedDirectory($0)
        }
        let sorted = candidates.map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast, directBytes(url))
        }.sorted { $0.1 < $1.1 }
        var retainedBytes = sorted.reduce(Int64(0)) { $0 + $1.2 }
        var removed = 0
        for (candidate, modified, bytes) in sorted {
            guard candidate != keeping, cacheAccess.retained[candidate] == nil else { continue }
            let recording = String(candidate.lastPathComponent.prefix(64))
            let hash=String(candidate.lastPathComponent.suffix(64))
            if now.timeIntervalSince(modified) > resumeTTL || retainedBytes > resumeBudget
                || pair(base.appendingPathComponent(recording, isDirectory: true),modelSHA256:hash) != nil
                || analysisVocal(analysisDirectory(base,digest:recording,modelSHA256:hash),digest:recording,modelSHA256:hash) != nil {
                if (try? files.removeItem(at: candidate)) != nil {
                    retainedBytes -= bytes
                    removed += 1
                }
            }
        }
        return removed
    }

    @discardableResult
    static func clearCache(base: URL = directory) -> Bool {
        cacheAccess.withLock {
            cacheAccess.generation &+= 1
            cacheAccess.retained.removeAll()
            guard files.fileExists(atPath: base.path) else { return true }
            do {
                // Atomically detach first; failure to recursively remove the
                // detached tree cannot resurrect a usable old checkpoint.
                let detached = base.deletingLastPathComponent()
                    .appendingPathComponent(tombstonePrefix + UUID().uuidString, isDirectory: true)
                try files.moveItem(at: base, to: detached)
                try? files.removeItem(at: detached)
                return true
            } catch { return false }
        }
    }

    static func lookup(recordingSHA256: String, modelSHA256: String? = nil, base: URL = directory) -> Pair? {
        guard valid(recordingSHA256), modelSHA256.map(valid) ?? true else { return nil }
        return cacheAccess.withLock {
            pair(base.appendingPathComponent(recordingSHA256, isDirectory: true), modelSHA256: modelSHA256)
        }
    }
    static func lookup(recording: URL) async -> Pair? {
        guard hasCandidates() else { return nil }
        let verified = try? await MusicReplayFingerprint.shared.resolve(recording) { url in
            try MusicAlignmentAudioClip.fingerprint(url)
        }
        guard let verified, !Task.isCancelled else { return nil }
        return lookup(recordingSHA256: verified.digest)
    }
    static func frameCount(recording: URL) throws -> Int {
        let input = try AVAudioFile(forReading: recording)
        let sourceRate = input.processingFormat.sampleRate
        guard (8_000...192_000).contains(sourceRate),
              MusicStereoLayout.supportsModel(format:input.processingFormat,
                isFLAC:input.fileFormat.streamDescription.pointee.mFormatID==kAudioFormatFLAC), input.length > 0
        else { throw Failure.invalidSource }
        let frames = Double(input.length) * Double(sampleRate) / sourceRate
        guard frames > 0, frames <= Double(sampleRate) * 7200 else { throw Failure.invalidSource }
        return Int(frames.rounded(.down))
    }

    /// Actor-confined storage for one model job. Intermediate tiles do not
    /// keep a song's stereo PCM in RAM or become playable on interruption.
    final class Draft {
        let recordingSHA256: String
        private let root: URL
        private let tiles: URL
        private let publication: URL
        private let generation: Int
        private let identity: CheckpointIdentity
        private let assembly: URL
        let frames: Int
        let analysisOnly: Bool

        init(digest: String, modelSHA256: String, recording: URL, base: URL = MusicSingingStems.directory, analysisOnly:Bool=false) throws {
            guard MusicSingingStems.valid(digest), MusicSingingStems.valid(modelSHA256) else { throw Failure.invalidSource }
            let requestedGeneration = cacheAccess.withLock { cacheAccess.generation }
            let frameCount = try MusicSingingStems.frameCount(recording: recording)
            let modelIdentity = CheckpointIdentity(recording: digest, modelSHA256: modelSHA256,
                model: version, frameCount: frameCount, sampleRate: sampleRate,
                stride: MusicVocalBlockPlan.stride, outputSamples: MusicVocalBlockPlan.outputSamples)
            let resume = base.appendingPathComponent(resumeFolder, isDirectory: true)
            let tileDirectory = resume.appendingPathComponent(digest + "-" + modelSHA256, isDirectory: true)
            let tmp = base.appendingPathComponent(".draft-\(UUID().uuidString)", isDirectory: true)
            let tempOutput = tmp.appendingPathComponent("finished", isDirectory: true)
            let startedGeneration = try cacheAccess.withLock {
                guard requestedGeneration == cacheAccess.generation else { throw Failure.invalidPair }
                try files.createDirectory(at: resume, withIntermediateDirectories: true)
                guard ownedDirectory(base), ownedDirectory(resume) else { throw Failure.invalidPair }
                pruneCheckpoints(base: base, keeping: tileDirectory)
                let manifest = tileDirectory.appendingPathComponent("identity.json")
                if files.fileExists(atPath: tileDirectory.path) {
                    let stored: CheckpointIdentity? = {
                        guard ownedDirectory(tileDirectory), let size = regularFileSize(manifest), (1...4096).contains(size),
                              let data = try? Data(contentsOf: manifest) else { return nil }
                        return try? JSONDecoder().decode(CheckpointIdentity.self, from: data)
                    }()
                    if stored != modelIdentity {
                        guard cacheAccess.retained[tileDirectory] == nil else { throw Failure.invalidPair }
                        try files.removeItem(at: tileDirectory)
                    }
                }
                if !files.fileExists(atPath: tileDirectory.path) {
                    try files.createDirectory(at: tileDirectory, withIntermediateDirectories: false)
                }
                if !files.fileExists(atPath: manifest.path) {
                    try JSONEncoder().encode(modelIdentity).write(to: manifest, options: .atomic)
                }
                // Reserve missing staging + full final float32 stereo pair. A
                // resumed draft is not charged a second time for saved tiles.
                let retained = Self.checkpointPayloadBytes(tileDirectory, frames: frameCount)
                let existingAnalysis=analysisVocal(analysisDirectory(base,digest:digest,modelSHA256:modelSHA256),
                    digest:digest,modelSHA256:modelSHA256)?.frameCount==Int64(frameCount)
                let missingTiles=existingAnalysis ? 0:max(0,Int64(frameCount)*9-retained)
                if let available = try? base.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage,
                   available < Int64(frameCount) * (analysisOnly ? 8:16) + missingTiles + (64 << 20) {
                    throw Failure.insufficientSpace
                }
                try files.createDirectory(at: tempOutput, withIntermediateDirectories: true)
                cacheAccess.retained[tileDirectory, default: 0] += 1
                cacheAccess.retained[tmp, default: 0] += 1
                try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: tileDirectory.path)
                return cacheAccess.generation
            }
            var excluded = base
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)
            self.recordingSHA256 = digest
            self.frames = frameCount
            self.analysisOnly=analysisOnly
            self.root = base
            self.tiles = tileDirectory
            self.assembly = tmp
            self.publication = tempOutput
            self.identity = modelIdentity
            self.generation = startedGeneration
        }

        deinit {
            cacheAccess.withLock {
                guard generation == cacheAccess.generation else { return }
                cacheAccess.retained.removeValue(forKey: assembly)
                try? files.removeItem(at: assembly)
                if cacheAccess.retained[tiles, default: 1] > 1 {
                    cacheAccess.retained[tiles, default: 1] -= 1
                } else {
                    cacheAccess.retained.removeValue(forKey: tiles)
                }
                pruneCheckpoints(base: root)
            }
        }

        private static func compatibleCount(_ n: Int, index: Int, frames: Int) -> Bool {
            let stride = MusicVocalBlockPlan.stride
            let outputs = MusicVocalBlockPlan.outputSamples
            guard index >= 0, index <= (frames - 1) / stride else { return false }
            let remaining = frames - index * stride
            let expected = min(outputs, remaining)
            // End-of-file decoding can differ by one destination frame after resampling.
            return n == expected || (remaining <= outputs && n > 0 && n == expected - 1)
        }
        private static func checkpointPayloadBytes(_ dir: URL, frames: Int) -> Int64 {
            children(dir).reduce(Int64(0)) { sum, file in
                guard file.pathExtension == "f32", let index = Int(file.deletingPathExtension().lastPathComponent),
                      let size = regularFileSize(file), size > tileHeaderBytes,
                      (size - tileHeaderBytes).isMultiple(of: 8),
                      compatibleCount((size - tileHeaderBytes) / 8, index: index, frames: frames) else { return sum }
                return sum + Int64(size - tileHeaderBytes)
            }
        }
        private func tileURL(_ index: Int) -> URL { tiles.appendingPathComponent("\(index).f32") }

        func writeTile(_ index: Int, _ stem: UVRMDXSignal.Stereo) throws {
            guard stem.left.count == stem.right.count,
                  Self.compatibleCount(stem.left.count, index: index, frames: frames),
                  stem.left.allSatisfy(\.isFinite), stem.right.allSatisfy(\.isFinite) else { throw Failure.invalidTile }
            var joined = stem.left
            joined.append(contentsOf: stem.right)
            let payload = joined.withUnsafeBytes { Data($0) }
            var tile = Data(SHA256.hash(data: payload))
            tile.append(payload)
            try cacheAccess.withLock {
                guard generation == cacheAccess.generation else { throw Failure.invalidPair }
                try tile.write(to: tileURL(index), options: .atomic)
            }
        }

        func readTile(_ index: Int) -> UVRMDXSignal.Stereo? {
            cacheAccess.withLock {
                guard generation == cacheAccess.generation,
                      let size = regularFileSize(tileURL(index)), size > tileHeaderBytes,
                      (size - tileHeaderBytes).isMultiple(of: 8) else { return nil }
                let count = (size - tileHeaderBytes) / 8
                guard Self.compatibleCount(count, index: index, frames: frames),
                      let data = try? Data(contentsOf: tileURL(index)), data.count == size else { return nil }
                let payload = data.dropFirst(tileHeaderBytes)
                guard data.prefix(tileHeaderBytes).elementsEqual(SHA256.hash(data: payload)) else { return nil }
                var left = [Float](repeating: 0, count: count)
                var right = left
                _ = left.withUnsafeMutableBytes { data.copyBytes(to: $0, from: tileHeaderBytes..<(tileHeaderBytes + count * 4)) }
                _ = right.withUnsafeMutableBytes { data.copyBytes(to: $0, from: (tileHeaderBytes + count * 4)..<size) }
                guard left.allSatisfy(\.isFinite), right.allSatisfy(\.isFinite) else { return nil }
                return .init(left: left, right: right)
            }
        }
        func makeWriter() throws -> Writer {
            try cacheAccess.withLock {
                guard generation == cacheAccess.generation else { throw Failure.invalidPair }
                return try Writer(directory: publication,writeAccompaniment:!analysisOnly)
            }
        }

        func publish(frameCount: Int) throws {
            try cacheAccess.withLock {
                guard generation == cacheAccess.generation, frameCount == identity.frameCount else { throw Failure.invalidPair }
                let destination:URL
                if analysisOnly {
                    let manifest=AnalysisManifest(schema:1,recordingSHA256:recordingSHA256,
                                                 modelSHA256:identity.modelSHA256,frameCount:Int64(frameCount))
                    try JSONEncoder().encode(manifest).write(to:publication.appendingPathComponent("manifest.json"),options:.atomic)
                    guard analysisVocal(publication,digest:recordingSHA256,modelSHA256:identity.modelSHA256) != nil else{throw Failure.invalidPair}
                    destination=analysisDirectory(root,digest:recordingSHA256,modelSHA256:identity.modelSHA256)
                    let folder=destination.deletingLastPathComponent()
                    try files.createDirectory(at:folder,withIntermediateDirectories:true)
                    guard ownedDirectory(folder) else{throw Failure.invalidPair}
                    if analysisVocal(destination,digest:recordingSHA256,modelSHA256:identity.modelSHA256) != nil{return}
                } else {
                    let manifest = Manifest(frameCount: Int64(frameCount), model: version, modelSHA256: identity.modelSHA256)
                    try JSONEncoder().encode(manifest).write(to: publication.appendingPathComponent("manifest.json"), options: .atomic)
                    guard pair(publication, modelSHA256: identity.modelSHA256) != nil else { throw Failure.invalidPair }
                    destination = root.appendingPathComponent(recordingSHA256, isDirectory: true)
                    if pair(destination, modelSHA256: identity.modelSHA256) != nil { return }
                }
                if files.fileExists(atPath: destination.path) {
                    // Atomically exchange directories; the old tree is now owned by this draft.
                    let result = publication.withUnsafeFileSystemRepresentation { source in
                        destination.withUnsafeFileSystemRepresentation { target -> Int32 in
                            guard let source, let target else { return -1 }
                            return renameatx_np(AT_FDCWD, source, AT_FDCWD, target, UInt32(RENAME_SWAP))
                        }
                    }
                    guard result == 0 else { throw Failure.invalidPair }
                } else {
                    try files.moveItem(at: publication, to: destination)
                }

            }
        }

        final class Writer {
            private let vocal: AVAudioFile
            private let music: AVAudioFile?
            private let format: AVAudioFormat
            init(directory: URL,writeAccompaniment:Bool=true) throws {
                guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 2)
                else { throw Failure.invalidPair }
                self.format = format
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(sampleRate),
                    AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
                self.vocal = try AVAudioFile(forWriting: directory.appendingPathComponent("vocals.caf"),
                    settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
                self.music = writeAccompaniment ? try AVAudioFile(forWriting: directory.appendingPathComponent("accompaniment.caf"),
                    settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false):nil
            }
            func append(vocalLeft: [Float], vocalRight: [Float], source: MusicAlignmentAudioClip, sourceOffset: Int) throws {
                let count = vocalLeft.count
                guard count == vocalRight.count, sourceOffset >= 0, source.left.count >= sourceOffset + count,
                      source.right.count >= sourceOffset + count, count > 0,
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                      let channels = buffer.floatChannelData else { throw Failure.invalidTile }
                buffer.frameLength = AVAudioFrameCount(count)
                for i in 0..<count {
                    channels[0][i] = vocalLeft[i]
                    channels[1][i] = vocalRight[i]
                }
                try vocal.write(from: buffer)
                guard let music else{return}
                for i in 0..<count {
                    channels[0][i] = source.left[sourceOffset + i] - vocalLeft[i]
                    channels[1][i] = source.right[sourceOffset + i] - vocalRight[i]
                }
                try music.write(from: buffer)
            }
        }
    }
}
