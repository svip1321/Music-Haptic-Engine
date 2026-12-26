import BackgroundTasks
import Combine
import CryptoKit
import Foundation
import UIKit

struct LyricSourceFileStamp: Equatable, Sendable {
    let modified: Date?
    let bytes: Int?
    static let missing = Self(modified: nil, bytes: nil)
    private init(modified: Date?, bytes: Int?) { self.modified = modified; self.bytes = bytes }
    init(_ file: URL) {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey,
                                                       .isRegularFileKey, .isSymbolicLinkKey])
        if values?.isRegularFile == true, values?.isSymbolicLink != true {
            self.init(modified: values?.contentModificationDate, bytes: values?.fileSize)
        } else { self = .missing }
    }
}

struct MusicAlignmentTrackKey: Hashable, Sendable {
    let provider: String
    let trackID: Int
    let localPath: String?

    private var identity:String {
        MusicAlignmentBadgePolicy.identity(provider:provider,trackID:trackID,localPath:localPath)
    }
    var historyID: String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func ==(lhs:Self,rhs:Self)->Bool {lhs.identity==rhs.identity}
    func hash(into hasher:inout Hasher){hasher.combine(identity)}

    init(_ track: Track) {
        provider = track.provider.rawValue
        trackID = track.id
        localPath = track.localRelativePath
    }
}

/// History is for badges only. Playback still validates recording and authored lyrics.
actor MusicAlignmentBadgeHistory {
    static let shared = MusicAlignmentBadgeHistory()
    private let root: URL
    private var bindings: [String: String]?
    private var legacyNames: [String: [String]]?
    private let indexName = "song-badge-index-v1.json"
    private let singingIndexName = "singing-badge-index-v1.json"
    private var singingBindings: [String: String]?

    init(root: URL? = nil) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.root = root ?? docs.appendingPathComponent("lyric/aligned", isDirectory: true)
    }

    private func readIndex() -> [String: String] {
        if let bindings { return bindings }
        let url = root.appendingPathComponent(indexName)
        let all = (try? Data(contentsOf: url)).flatMap {
            $0.count <= 8_000_000 ? try? JSONDecoder().decode([String: String].self, from: $0) : nil
        } ?? [:]
        bindings = all
        return all
    }

    private func filename(_ path: String) -> String? {
        let prefix = "lyric/aligned/"
        guard path.hasPrefix(prefix) else { return nil }
        let name = String(path.dropFirst(prefix.count))
        return source(for: name) == nil ? nil : name
    }

    private func source(for name: String) -> MusicAlignmentSidecar.Source? {
        guard name.hasSuffix(".json"), name.utf8.count == 134 else { return nil }
        let parts = name.dropLast(5).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let recording = String(parts[0]), lyrics = String(parts[1])
        guard MusicAlignmentSidecar.validDigest(recording), MusicAlignmentSidecar.validDigest(lyrics) else { return nil }
        return .init(recordingSHA256: recording, authoredLyricsSHA256: lyrics)
    }

    private func regularFile(_ name: String) -> URL? {
        guard source(for: name) != nil else { return nil }
        let url = root.appendingPathComponent(name)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...16_000_000).contains(size) else { return nil }
        return url
    }

    func hasSaved(_ key: String) -> Bool {
        guard let name = readIndex()[key] else { return false }
        return regularFile(name) != nil
    }

    private func readSingingIndex() -> [String: String] {
        if let singingBindings { return singingBindings }
        let file = root.appendingPathComponent(singingIndexName)
        let entries = (try? Data(contentsOf: file)).flatMap {
            $0.count <= 8_000_000 ? try? JSONDecoder().decode([String: String].self, from: $0) : nil
        } ?? [:]
        singingBindings = entries
        return entries
    }

    func hasSingingPair(_ key: String) -> Bool {
        let digest = readSingingIndex()[key] ?? readIndex()[key].flatMap { source(for: $0)?.recordingSHA256 }
        guard let digest else { return false }
        return MusicSingingStems.lookup(recordingSHA256: digest, modelSHA256: MusicVocalModel.kimVocal2.sha) != nil
    }

    func recordSingingPair(_ key: String, digest: String) {
        guard MusicAlignmentSidecar.validDigest(key), MusicAlignmentSidecar.validDigest(digest) else { return }
        var next = readSingingIndex()
        next[key] = digest
        singingBindings = next
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: root.appendingPathComponent(singingIndexName), options: .atomic)
        } catch {
            // Badge storage must not invalidate a published pair.
        }
    }

    func coverage(_ key: String) -> (done: Int, completed:Int, total: Int, exact: Bool)? {
        guard let name = readIndex()[key], let path = regularFile(name),
              let expected = source(for: name),
              let data = try? Data(contentsOf: path),
              let saved = try? JSONDecoder().decode(MusicAlignmentSidecar.self, from: data),
              saved.schemaVersion == 1, saved.source == expected,
              ["zh", "ja", "ko", "en"].contains(saved.language) else { return nil }
        let done = Set(saved.rows.filter { !$0.words.isEmpty }.map(\.lineID)).count
        let fallback = Set(saved.authoredFallbackLineIDs ?? [])
        guard done > 0 || !fallback.isEmpty else { return nil }
        let total = saved.totalLines ?? (done + fallback.count)
        guard (1...10_000).contains(total), done <= total else { return nil }
        // Use the identical completion rule on a restored/cache-read badge
        // and on a just-finished song. Do not confuse a completed visual
        // anchor correction with an unfinished word estimate.
        let exact = saved.rows.count==done && MusicAlignmentSidecarStore.allRowsCompleted(total:saved.totalLines,
            rows:saved.rows.map(\.words),fallback:fallback)
        let completed=Set(saved.rows.filter{MusicAlignmentSidecarStore.isConfirmed($0.words)}.map(\.lineID)).count
        return (done,completed,total,exact)
    }

    func record(_ key: String, relativePath: String) {
        guard MusicAlignmentSidecar.validDigest(key), let name = filename(relativePath),
              regularFile(name) != nil else { return }
        var next = readIndex()
        guard next[key] != name else { return }
        next[key] = name
        bindings = next
        do {
            try JSONEncoder().encode(next).write(to: root.appendingPathComponent(indexName), options: .atomic)
        } catch {
            // An index write failure must not change the original alignment.
        }
    }

    func hasLegacyCandidates() -> Bool { !legacyFiles().isEmpty }

    private func legacyFiles() -> [String: [String]] {
        if let legacyNames { return legacyNames }
        let index = Set(readIndex().values)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var grouped: [String: [String]] = [:]
        for name in names where !index.contains(name) {
            if let source = source(for: name) {
                grouped[source.recordingSHA256, default: []].append(name)
            }
        }
        legacyNames = grouped
        return grouped
    }

    func recover(_ key: String, recording: URL) async -> Bool {
        if hasSaved(key) { return true }
        guard hasLegacyCandidates(),
              let digest = try? await MusicReplayFingerprint.shared.resolve(recording, fingerprint: MusicAlignmentAudioClip.fingerprint),
              !Task.isCancelled else { return false }
        for name in legacyFiles()[digest.digest] ?? [] {
            guard let url = regularFile(name), let expected = source(for: name),
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(MusicAlignmentSidecar.self, from: data),
                  decoded.schemaVersion == 1, decoded.source == expected,
                  ["zh", "ja", "ko", "en"].contains(decoded.language),
                  decoded.rows.contains(where: { !$0.words.isEmpty }) else { continue }
            record(key, relativePath: MusicAlignmentSidecar.relativePath(expected))
            return true
        }
        return false
    }
}

@MainActor
final class MusicModelAlignmentDisplay: ObservableObject {
    enum State: Equatable {
        case hidden, queued, running(Int, Int), paused(Int, Int), aligned, fullyAligned, partial(Int, Int), failed, interrupted

        var hasVerifiedResult: Bool {
            switch self {
            case .aligned, .fullyAligned, .partial, .failed: return true
            default: return false
            }
        }

        static func verified(done: Int, total: Int?, exact: Bool = false, completed:Int?=nil) -> Self {
            if done == 0 { return .failed }
            if exact, let total, done > 0, total == done { return .fullyAligned }
            let finished=max(0,min(done,completed ?? done))
            if let total,total>finished {return .partial(finished,total)}
            return .aligned
        }
    }
    /// Independent source coverage. Do not write a fake model-result state
    /// or history entry just because original lyrics carry their own timings.
    enum AuthoredCoverage: Equatable { case checking, incomplete, complete }
    @Published private(set) var authoredCoverage: [MusicAlignmentTrackKey: AuthoredCoverage] = [:]

    func authoredStatus(for key: MusicAlignmentTrackKey) -> AuthoredCoverage {
        authoredCoverage[key] ?? .checking
    }

    func setAuthoredStatus(_ value: AuthoredCoverage, for key: MusicAlignmentTrackKey) {
        guard authoredStatus(for: key) != value else { return }
        if value == .checking { authoredCoverage[key] = nil }
        else { authoredCoverage[key] = value }
    }

    static func badgeState(model: State, authored: AuthoredCoverage) -> State {
        authored == .complete ? .fullyAligned : model
    }

    func badgeState(for key: MusicAlignmentTrackKey) -> State {
        Self.badgeState(model: state(for: key), authored: authoredStatus(for: key))
    }

    @Published private(set) var states: [MusicAlignmentTrackKey: State] = [:]
    @Published private(set) var stemStages: [MusicAlignmentTrackKey: MusicStemDisplayProgress] = [:]
    @Published private(set) var pausedStemStages: [MusicAlignmentTrackKey: MusicStemDisplayProgress] = [:]
    @Published private(set) var pausingStemKeys = Set<MusicAlignmentTrackKey>()

    func stemMenuAction(for key: MusicAlignmentTrackKey, canGenerate: Bool) -> MusicStemMenuAction {
        MusicStemMenuAction.resolve(active: stemStages[key] != nil, pausing: pausingStemKeys.contains(key),
                                    paused: pausedStemStages[key] != nil, canGenerate: canGenerate)
    }

    func setStemPausing(_ value: Bool, for key: MusicAlignmentTrackKey) {
        guard pausingStemKeys.contains(key) != value else { return }
        if value { pausingStemKeys.insert(key) } else { pausingStemKeys.remove(key) }
    }

    func setPausedStemStage(_ stage: MusicStemDisplayProgress?, for key: MusicAlignmentTrackKey) {
        if pausedStemStages[key] != stage { pausedStemStages[key] = stage }
    }

    func clearPausedStems() {
        if !pausedStemStages.isEmpty { pausedStemStages.removeAll() }
    }
    @Published private(set) var manuallyPausedKeys = Set<MusicAlignmentTrackKey>()

    func setManuallyPaused(_ paused: Bool, for key: MusicAlignmentTrackKey) {
        guard manuallyPausedKeys.contains(key) != paused else { return }
        if paused { manuallyPausedKeys.insert(key) }
        else { manuallyPausedKeys.remove(key) }
    }

    @Published private(set) var continuationKeys = Set<MusicAlignmentTrackKey>()
    @Published private(set) var singingCacheRevision: UInt = 0
    @Published private(set) var modelTaskRunning = false

    func setModelTaskRunning(_ running: Bool) {
        if modelTaskRunning != running { modelTaskRunning = running }
    }

    func singingCacheDidChange() { singingCacheRevision &+= 1 }


    func hasContinuation(for key: MusicAlignmentTrackKey) -> Bool {
        continuationKeys.contains(key) || state(for: key).hasVerifiedResult || state(for: key) == .interrupted
    }

    func setContinuation(_ exists: Bool, for key: MusicAlignmentTrackKey) {
        if exists, !continuationKeys.contains(key) { continuationKeys.insert(key) }
        if !exists, continuationKeys.contains(key) { continuationKeys.remove(key) }
    }

    func setStemStage(_ stage: MusicStemDisplayProgress?, for key: MusicAlignmentTrackKey) {
        if stemStages[key] != stage { stemStages[key] = stage }
    }

    private var readEpochs:[MusicAlignmentTrackKey:UInt]=[:]
    func readEpoch(for key:MusicAlignmentTrackKey)->UInt {readEpochs[key] ?? 0}
    func invalidateRead(for key:MusicAlignmentTrackKey){readEpochs[key,default:0] &+= 1}
    func state(for key: MusicAlignmentTrackKey) -> State { states[key] ?? .hidden }
    func set(_ state:State,for key:MusicAlignmentTrackKey,advanceEpoch:Bool=true) {
        guard self.state(for:key) != state else{return}
        if advanceEpoch {invalidateRead(for:key)}
        if state == .hidden { states[key] = nil }
        else { states[key] = state }
    }
}

@MainActor
final class MusicAlignmentJobs {
    static let shared = MusicAlignmentJobs()
    typealias Output = Swift.Result<MusicSongModelAligner.Result, Error>
    private var execution = MusicAlignmentExecutionPolicy()
    private var legacyTime: UIBackgroundTaskIdentifier = .invalid
    private var legacyID: UUID?
    private var continuedID: String?
    private var continuedFinish: ((Bool) -> Void)?
    private var continuedProgress: ((Int, Int) -> Void)?
    private var continuedPauseTitle: (() -> Void)?

    private struct Request {
        let id: UUID
        let key: MusicAlignmentTrackKey
        let capture: MusicAlignmentCapture
        let songTitle:String?
        let gate: MusicAlignmentForegroundGate
        let lines: [MusicSongModelAligner.Line]
        let durationMs: Int
        let language: MusicSOFALanguage
        let vocalModel: MusicVocalModel
        let intent: MusicAlignmentSidecarStore.Intent
        let models: URL
        let before: MusicModelAlignmentDisplay.State
        let completion: (Output) -> Void
    }

    enum Submission { case accepted, duplicate, busy, authoredComplete, authoredChecking }
    let display = MusicModelAlignmentDisplay()
    private let stemGate = MusicAlignmentForegroundGate()
    private var stemWorker: Task<Void, Never>?
    private var stemKey: MusicAlignmentTrackKey?
    private var selfTestBusy = false

    private func publishPickerLock() {
        display.setModelTaskRunning(active != nil || stemWorker != nil || selfTestBusy)
    }

    func beginSelfTest() -> Bool {
        guard !display.modelTaskRunning else { return false }
        selfTestBusy = true
        publishPickerLock()
        return true
    }

    func endSelfTest() {
        selfTestBusy = false
        startNext()
        publishPickerLock()
    }

    func generateSingingStems(key: MusicAlignmentTrackKey, original: URL, models: URL, songTitle: String,
                              completion: @escaping (Swift.Result<Void, Error>) -> Void) throws -> Bool {
        guard !display.modelTaskRunning, UIApplication.shared.applicationState == .active else { return false }
        let id = UUID()
        let trace = ModelAlignmentDiagnostics.StemTrace(run: id, songTitle: songTitle, recordingKey: key.historyID)
        let capture: MusicAlignmentCapture
        do { capture = try MusicAlignmentCapture(original: original) }
        catch {
            Task { await trace.note("capture", stage: .vocalAudioRead, outcome: .failed,
                                    reason: .unreadableAudio, error: error) }
            throw error
        }
        let gate = stemGate
        prepareForLaunch()
        let startup = prepared
        stemGate.setActive(true)
        stemKey = key
        display.setStemPausing(false, for:key)
        display.setPausedStemStage(nil, for:key)
        display.setStemStage(.preparing, for: key)
        stemWorker = Task.detached(priority: .utility) { [weak self] in
            await startup?.value
            let output: Swift.Result<Void, Error>
            var phase = "foregroundWait"
            do {
                let ext = original.pathExtension.lowercased()
                let safeExt = (1...8).contains(ext.utf8.count) && ext.utf8.allSatisfy {
                    (48...57).contains($0) || (97...122).contains($0)
                } ? ext : "unknown"
                await trace.note("start", stage: .singingStemWrite,
                    attributes: ["format": safeExt, "localTrack": key.localPath == nil ? "false" : "true"])
                try await gate.wait()
                phase = "scratchDirectory"
                let folder = try MusicAlignmentScratch.make(id)
                phase = "recordingSnapshot"
                let source = try capture.snapshot(in: folder)
                phase = "recordingFingerprint"
                let digest = try MusicAlignmentAudioClip.fingerprint(source)
                await trace.note("snapshotReady", stage: .vocalAudioRead, outcome: .completed,
                                 attributes: ["sha256": digest],
                                 metrics: ["sourceBytes": Int64((try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)])
                phase = "draftCreate"
                let inference = MusicAlignmentInference(vocalModel: .kimVocal2, waitForForeground: { try await gate.wait() })
                try await inference.beginSingingStems(recording: source, digest: digest, trace: trace)
                phase = "stemPipeline"
                let saved = try await inference.finishSingingStems(recording: source, directory: models, digest: digest, trace: trace) { [weak self] done, total in
                    await self?.reportSingingStage(done == total ? .verifying : .segments(done, total), key: key)
                }
                guard saved else { throw MusicSingingStems.Failure.invalidPair }
                await MusicAlignmentBadgeHistory.shared.recordSingingPair(key.historyID, digest: digest)
                await trace.note("complete", stage: .singingStemWrite, outcome: .completed)
                output = .success(())
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                await trace.note(phase, stage: .singingStemWrite,
                                 outcome: cancelled ? .cancelled : .failed,
                                 reason: cancelled ? nil : .runtime, error: error)
                output = .failure(error)
            }
            _ = MusicAlignmentScratch.remove(id)
            await self?.finishSinging(key: key, output: output, completion: completion)
        }
        publishPickerLock()
        return true
    }

    private func reportSingingStage(_ stage: MusicStemDisplayProgress, key: MusicAlignmentTrackKey) {
        guard stemKey == key else { return }
        display.setStemStage(stage, for: key)
    }

    func cancelSingingGeneration(for key: MusicAlignmentTrackKey) {
        guard stemKey == key, !display.pausingStemKeys.contains(key) else { return }
        display.setStemPausing(true, for:key)
        stemWorker?.cancel()
        // Keep the slot and picker locked until the worker exits.
    }

    private func finishSinging(key: MusicAlignmentTrackKey, output: Swift.Result<Void, Error>,
                               completion: (Swift.Result<Void, Error>) -> Void) {
        guard stemKey == key else { return }
        let pauseRequested = display.pausingStemKeys.contains(key)
        let reported: Swift.Result<Void, Error>
        switch output {
        case .success:
            display.setPausedStemStage(nil,for:key)
            display.singingCacheDidChange()
            reported = output
        case .failure(let error):
            if pauseRequested || error is CancellationError {
                display.setPausedStemStage(display.stemStages[key] ?? .preparing,for:key)
                reported = .failure(CancellationError())
            } else {
                display.setPausedStemStage(nil,for:key)
                reported = output
            }
        }
        stemWorker = nil
        stemKey = nil
        display.setStemStage(nil, for: key)
        display.setStemPausing(false,for:key)
        completion(reported)
        startNext()
        publishPickerLock()
    }
    private var queued: [Request] = []
    // Park a worker only after it acknowledges a computation boundary.
    // A suspended task retains its snapshot and intermediate results, but never
    // runs inference until it owns the active slot again.
    private var parked: [MusicAlignmentTrackKey: Request] = [:]
    private var suspended: [UUID: (task: Task<Void, Never>, done: Int, total: Int)] = [:]
    private var pauseRequested: UUID?
    private var active: Request?
    private var worker: Task<Void, Never>?
    private var stoppingID: UUID?
    private var prepared: Task<Void, Never>?

    func prepareForLaunch() {
        guard prepared == nil else { return }
        prepared = Task.detached(priority: .utility) {
            let removed = MusicAlignmentScratch.cleanAfterRelaunch() + MusicSingingStems.cleanAbandonedDrafts()
            if removed > 0 {
                await ModelAlignmentDiagnostics.shared.record(run: UUID(), model: .kimVocal2,
                    stage: .alignmentScratchCleanup, outcome: .completed, outputCount: removed)
            }
        }
    }

    func didBecomeActive() {
        stemGate.setActive(true)
        execution.foreground()
        if let request = active {
            refreshExecution(reason: .foregroundResumed)
            armBackground(for: request)
        }
        startNext()
    }

    func didEnterBackground() {
        stemGate.setActive(false)
        execution.background()
        refreshExecution(reason: .backgroundPaused)
    }

    private func refreshExecution(reason: ModelAlignmentDiagnostics.Reason) {
        guard let request = active, stoppingID != request.id else { return }
        request.gate.setActive(execution.mayCompute || pauseRequested == request.id)
        guard pauseRequested != request.id else { return }
        let status = display.state(for: request.key)
        if execution.mayCompute, case let .paused(done, total) = status {
            display.set(.running(done, total), for: request.key)
            recordLifecycle(request, outcome: .started, reason: reason)
        } else if !execution.mayCompute, case let .running(done, total) = status {
            display.set(.paused(done, total), for: request.key)
            recordLifecycle(request, outcome: .deferred, reason: reason)
        }
    }

    private func armBackground(for request: Request) {
        guard execution.inForeground, stoppingID != request.id, active?.id == request.id,
              continuedID == nil, continuedFinish == nil, legacyTime == .invalid else { return }
        let leaseID = UUID()
        let id = request.id
        legacyID = leaseID
        legacyTime = UIApplication.shared.beginBackgroundTask(withName: "Music lyric alignment") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.legacyID == leaseID else { return }
                self.backgroundExpired(id: id, reason: .legacyTimeExpiration)
            }
        }
        if legacyTime != .invalid { execution.acquire() }
        else { legacyID = nil }
        if #available(iOS 26.0, *) { submitContinued(for: request) }
    }

    @available(iOS 26.0, *)
    private func submitContinued(for request: Request) {
        guard let bundle = Bundle.main.bundleIdentifier,
              let registered = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
              registered.contains(bundle + ".music-align.*") else { return }
        let id = request.id
        let key = bundle + ".music-align." + UUID().uuidString.lowercased()
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier: key, using: .main, launchHandler: { [weak self] systemTask in
            guard let task = systemTask as? BGContinuedProcessingTask else {
                systemTask.setTaskCompleted(success: false)
                return
            }
            MainActor.assumeIsolated {
                guard let self, self.active?.id == id, self.continuedID == key,
                      self.stoppingID != id, !self.execution.waitsForForeground else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.continuedFinish = { task.setTaskCompleted(success: $0) }
                self.continuedPauseTitle = {
                    task.updateTitle("歌词对齐已暂停", subtitle: "进度已保留，回到 Music 继续")
                }
                self.continuedProgress = { done, total in
                    task.progress.totalUnitCount = Int64(max(1, total))
                    task.progress.completedUnitCount = Int64(min(max(0, done), max(1, total)))
                }
                if case let .running(done, total) = self.display.state(for: request.key) {
                    self.continuedProgress?(done, total)
                }
                task.expirationHandler = { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.continuedID == key else { return }
                        self.backgroundExpired(id: id, reason: .continuedTaskExpiration)
                    }
                }
                self.execution.acquire()
                self.endLegacyTime()
                self.refreshExecution(reason: .backgroundPermissionGranted)
            }
        }) else { return }
        let systemRequest = BGContinuedProcessingTaskRequest(identifier: key, title: "Music 歌词对齐",
                                                            subtitle: request.language.label + " · 正在处理")
        systemRequest.strategy = .fail
        continuedID = key
        do { try scheduler.submit(systemRequest) }
        catch { continuedID = nil }
    }

    private func endLegacyTime() {
        legacyID = nil
        let token = legacyTime
        legacyTime = .invalid
        if token != .invalid { UIApplication.shared.endBackgroundTask(token) }
    }

    private func releaseBackground(success: Bool, paused: Bool = false) {
        let key = continuedID
        let finish = continuedFinish
        let pauseTitle = continuedPauseTitle
        continuedID = nil
        continuedFinish = nil
        continuedProgress = nil
        continuedPauseTitle = nil
        if paused { pauseTitle?() }
        if let finish { finish(success) }
        else if let key, #available(iOS 26.0, *) { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: key) }
        endLegacyTime()
    }

    private func backgroundExpired(id: UUID, reason: ModelAlignmentDiagnostics.Reason) {
        guard let request = active, request.id == id, stoppingID != id else { return }
        if UIApplication.shared.applicationState == .background { execution.background() }
        execution.expire()
        // Freeze the same worker at its next safe boundary. Keep its scratch
        // recording and verified results; only the system grant has ended.
        refreshExecution(reason: reason)
        if execution.mayCompute { recordLifecycle(request, outcome: .deferred, reason: reason) }
        releaseBackground(success: false, paused: true)
    }

    func pauseAlignment(for key: MusicAlignmentTrackKey) {
        if let request = active, request.key == key, stoppingID != request.id {
            pauseRequested = request.id
            display.setManuallyPaused(true, for: key)
            // Wake an OS-paused worker so it can park without computing.
            request.gate.setActive(true)
        } else if let index = queued.firstIndex(where: { $0.key == key }) {
            let request = queued.remove(at: index)
            parked[key] = request
            let progress = suspended[request.id]
            display.set(.paused(progress?.done ?? 0, progress?.total ?? 1), for: key)
            display.setManuallyPaused(true, for: key)
        }
    }

    func continueAlignment(for key: MusicAlignmentTrackKey) {
        guard display.authoredStatus(for: key) != .complete else { return }
        if let request = active, request.key == key, pauseRequested == request.id, stoppingID != request.id {
            pauseRequested = nil
            display.setManuallyPaused(false, for: key)
            refreshExecution(reason: .foregroundResumed)
        } else if let request = parked.removeValue(forKey: key) {
            display.setManuallyPaused(false, for: key)
            queued.append(request)
            display.set(.queued, for: key)
            startNext()
        }
    }

    func stopAlignment(for key: MusicAlignmentTrackKey) {
        if let request = active, request.key == key, stoppingID != request.id {
            stoppingID = request.id
            worker?.cancel()
            recordLifecycle(request, outcome: .cancelled, reason: .userStoppedAlignment)
        } else if let request = parked.removeValue(forKey: key) {
            cancelWaiting(request)
        } else if let index = queued.firstIndex(where: { $0.key == key }) {
            cancelWaiting(queued.remove(at: index))
        }
    }

    private func cancelWaiting(_ request: Request) {
        if let saved = suspended.removeValue(forKey: request.id) {
            saved.task.cancel()
            recordLifecycle(request, outcome: .cancelled, reason: .userStoppedAlignment)
        }
        display.setManuallyPaused(false, for: request.key)
        // A parked alignment and standalone Kim worker may share the key.
        // Cancelling only the redundant alignment must not erase Kim progress.
        if stemKey != request.key { display.setStemStage(nil, for: request.key) }
        display.set(request.before, for: request.key)
        request.completion(.failure(CancellationError()))
        startNext()
    }

    private func checkpoint(id: UUID, gate: MusicAlignmentForegroundGate) async throws {
        while true {
            try Task.checkCancellation()
            if let request = active, request.id == id {
                if pauseRequested == id { parkActive(request) }
                else if execution.mayCompute { return }
            }
            try await gate.wait()
        }
    }

    private func parkActive(_ request: Request) {
        guard let worker else { return }
        let progress: (Int, Int)
        switch display.state(for: request.key) {
        case let .running(done, total), let .paused(done, total): progress = (done, total)
        default: progress = (0, 1)
        }
        request.gate.setActive(false)
        suspended[request.id] = (worker, progress.0, progress.1)
        parked[request.key] = request
        pauseRequested = nil
        self.worker = nil
        active = nil
        execution.release()
        releaseBackground(success: false)
        display.set(.paused(progress.0, progress.1), for: request.key)
        startNext()
        publishPickerLock()
    }

    private func recordLifecycle(_ request: Request, outcome: ModelAlignmentDiagnostics.Outcome,
                                 reason: ModelAlignmentDiagnostics.Reason) {
        Task {
            await ModelAlignmentDiagnostics.shared.record(run: request.id, model: request.language.diagnostic,
                stage: .taskLifecycle, outcome: outcome, reason: reason)
        }
    }

    private struct AuthoredLocalStamp: Equatable, Sendable {
        let audio: LyricSourceFileStamp
        let lrc: LyricSourceFileStamp
        let json: LyricSourceFileStamp
    }
    private struct AuthoredReadCache: Sendable {
        let local: AuthoredLocalStamp
        let storageKey: String?
        let manual: LyricSourceFileStamp
        let cached: [LyricSourceFileStamp]
        let complete: Bool
    }
    private var authoredCache: [MusicAlignmentTrackKey: AuthoredReadCache] = [:]
    private var authoredReads: [MusicAlignmentTrackKey: (UUID, Task<Void, Never>)] = [:]
    private var authoredScan: Task<Void, Never>?

    /// The playback source is authoritative when it actually loads; a
    /// concurrent library lookup from before a manual replacement must lose.
    func publishAuthoredTiming(for track: Track, complete: Bool) {
        let key = MusicAlignmentTrackKey(track)
        authoredReads.removeValue(forKey: key)?.1.cancel()
        if authoredCache[key]?.complete != complete { authoredCache[key] = nil }
        acceptAuthoredTiming(complete, for: key)
    }

    private func acceptAuthoredTiming(_ complete: Bool, for key: MusicAlignmentTrackKey) {
        display.setAuthoredStatus(complete ? .complete : .incomplete, for: key)
        if complete, hasJob(key) { stopAlignment(for: key) }
    }

    /// Same precedence as playback: manual match, local file/embedded text,
    /// then automatic cache. No network, writes, or model inference here.
    private static func readAuthoredTiming(for track: Track, previous: AuthoredReadCache?) async -> AuthoredReadCache? {
        guard LocalMusicLibrary.isLocal(track),
              let file = LocalMusicLibrary.shared.fileURL(for: track) else { return nil }
        let local = await Task.detached(priority: .utility) { () -> AuthoredLocalStamp in
            let stem = file.deletingPathExtension()
            return .init(audio: .init(file), lrc: .init(stem.appendingPathExtension("lrc")),
                         json: .init(stem.appendingPathExtension("json")))
        }.value
        guard !Task.isCancelled else { return nil }
        let storageKey: String?
        if let previous, previous.local.audio == local.audio { storageKey = previous.storageKey }
        else { storageKey = await ManualLyricsRequest(track: track).storageKey() }
        let manual: LyricSourceFileStamp
        let cached: [LyricSourceFileStamp]
        if let storageKey {
            manual = await ManualLyricsStore.shared.authoredSourceStamp(storageKey)
            cached = await DeviceLyricsFolder.shared.authoredSourceStamps(storageKey)
        } else { manual = .missing; cached = [] }
        if let previous, previous.local == local, previous.storageKey == storageKey,
           previous.manual == manual, previous.cached == cached { return previous }
        let response: LyricResponse?
        if let storageKey, let matched = await DeviceLyricsFolder.shared.read(storageKey, manual: true) {
            response = matched.response
        } else if let storageKey, let matched = await ManualLyricsStore.shared.read(storageKey) {
            response = matched.response
        } else if let local = await LocalMusicLibrary.shared.lyricsResponse(for: track) {
            response = local
        } else if let storageKey, let matched = await DeviceLyricsFolder.shared.read(storageKey) {
            response = matched.response
        } else { response = nil }
        guard !Task.isCancelled else { return nil }
        let complete: Bool
        if let response {
            complete = await Task.detached(priority: .utility) {
                MusicAuthoredLyricCoverage.complete(response: response, track: track)
            }.value
        } else { complete = false }
        return .init(local: local, storageKey: storageKey, manual: manual, cached: cached, complete: complete)
    }

    func recoverAuthoredTiming(for track: Track, recheck: Bool = false) async {
        let key = MusicAlignmentTrackKey(track)
        if let (_, existing) = authoredReads[key] { await existing.value; return }
        guard recheck || display.authoredStatus(for: key) == .checking else { return }
        let token = UUID()
        let previous = authoredCache[key]
        let task = Task { @MainActor [weak self] in
            let result = await Self.readAuthoredTiming(for: track, previous: previous)
            guard let self, !Task.isCancelled,
                  self.authoredReads[key]?.0 == token else { return }
            self.authoredReads[key] = nil
            self.authoredCache[key] = result
            let player = PlayerService.shared
            if player.currentTrack.map(MusicAlignmentTrackKey.init) == key, let loaded = player.lyrics {
                // A deliberately selected playback source can differ from
                // disk fallback precedence. Do not overwrite its decision.
                guard !player.lyricsSourceLoading else { return }
                self.acceptAuthoredTiming(loaded.hasCompleteAuthoredWordTiming, for: key)
            } else {
                self.acceptAuthoredTiming(result?.complete == true, for: key)
            }
        }
        authoredReads[key] = (token, task)
        await task.value
    }

    /// Called on any actual source replacement for this recording, even if
    /// it is not currently playing. Do not carry a stale green ring forward.
    func authoredLyricsChanged(for track: Track) {
        let key = MusicAlignmentTrackKey(track)
        authoredReads.removeValue(forKey: key)?.1.cancel()
        authoredCache[key] = nil
        display.setAuthoredStatus(.checking, for: key)
        Task { await recoverAuthoredTiming(for: track, recheck: true) }
    }

    /// A scanner pass may discover edited sidecars with the same audio
    /// filename. Inspect all indexed tracks serially; unchanged timestamps
    /// reuse verified coverage and never re-parse or publish new state.
    func scanAuthoredTiming(for tracks: [Track]) {
        authoredScan?.cancel()
        authoredScan = Task { @MainActor [weak self] in
            guard let self else { return }
            for track in tracks {
                guard !Task.isCancelled else { return }
                await self.recoverAuthoredTiming(for: track, recheck: true)
                await Task.yield()
            }
        }
    }

    private var checkingHistory: Set<MusicAlignmentTrackKey> = []
    private var lastHistoryCheck: [MusicAlignmentTrackKey: Date] = [:]

    func recoverBadge(for track: Track) async {
        let key = MusicAlignmentTrackKey(track)
        guard !hasJob(key),
              lastHistoryCheck[key].map({ Date().timeIntervalSince($0) > 12 }) != false,
              checkingHistory.insert(key).inserted else { return }
        if lastHistoryCheck.count>=512 {lastHistoryCheck.removeAll(keepingCapacity:true)}
        lastHistoryCheck[key]=Date()
        let epoch=display.readEpoch(for:key)
        defer { checkingHistory.remove(key) }
        let history = MusicAlignmentBadgeHistory.shared
        if await history.hasSaved(key.historyID) {
            if let coverage=await history.coverage(key.historyID) {
                restoreBadge(key,state:.verified(done:coverage.done,total:coverage.total,exact:coverage.exact,completed:coverage.completed),epoch:epoch)
            }
            return
        }
        guard await history.hasLegacyCandidates(), !Task.isCancelled else { return }
        guard let local = LocalMusicLibrary.shared.fileURL(for: track) else { return }
        let restored = await history.recover(key.historyID, recording: local)
        guard !Task.isCancelled else { return }
        if restored,let coverage=await history.coverage(key.historyID) {
            restoreBadge(key,state:.verified(done:coverage.done,total:coverage.total,exact:coverage.exact,completed:coverage.completed),epoch:epoch)
        }
    }

    @discardableResult
    private func restoreBadge(_ key:MusicAlignmentTrackKey,state:MusicModelAlignmentDisplay.State,epoch:UInt,authoritative:Bool=false)->Bool {
        guard MusicAlignmentBadgePolicy.acceptsRead(started:epoch,current:display.readEpoch(for:key),hasJob:hasJob(key)) else{return false}
        // The recording/lyrics-verified playback read outranks a history
        // badge lookup. History must not invalidate an in-flight verified read.
        if authoritative {display.invalidateRead(for:key)}
        display.set(state,for:key,advanceEpoch:false)
        return true
    }

    func hasJob(_ key: MusicAlignmentTrackKey) -> Bool {
        active?.key == key || parked[key] != nil || queued.contains { $0.key == key }
    }

    func showCachedResult(_ relativePath:String,done:Int,total:Int?,exact:Bool,completed:Int,for key:MusicAlignmentTrackKey,epoch:UInt) {
        guard restoreBadge(key,state:.verified(done:done,total:total,exact:exact,completed:completed),epoch:epoch,authoritative:true) else{return}
        lastHistoryCheck[key]=Date()
        let accepted=display.readEpoch(for:key)
        Task {
            guard !hasJob(key),display.readEpoch(for:key)==accepted else{return}
            await MusicAlignmentBadgeHistory.shared.record(key.historyID,relativePath:relativePath)
        }
    }

    func enqueue(key: MusicAlignmentTrackKey, original: URL, lines: [MusicSongModelAligner.Line],
                 durationMs: Int, language: MusicSOFALanguage, vocalModel: MusicVocalModel, models: URL,
                 intent: MusicAlignmentSidecarStore.Intent = .resume,songTitle:String?=nil,
                 completion: @escaping (Output) -> Void) throws -> Submission {
        guard display.authoredStatus(for: key) != .complete else { return .authoredComplete }
        guard display.authoredStatus(for: key) != .checking else { return .authoredChecking }
        guard !hasJob(key) else { return .duplicate }
        guard queued.count < 5 else { return .busy }
        let request = Request(id: UUID(), key: key, capture: try MusicAlignmentCapture(original: original),songTitle:songTitle,
            gate: MusicAlignmentForegroundGate(),
            lines: lines, durationMs: durationMs, language: language, vocalModel: vocalModel, intent: intent, models: models,
            before: display.state(for: key), completion: completion)
        prepareForLaunch()
        queued.append(request)
        display.set(.queued, for: key)
        startNext()
        return .accepted
    }

    private func startNext() {
        guard active == nil, stemWorker == nil, !selfTestBusy, !queued.isEmpty,
              UIApplication.shared.applicationState == .active else { return }
        let request = queued.removeFirst()
        active = request
        publishPickerLock()
        let saved = suspended.removeValue(forKey: request.id)
        worker = saved?.task
        display.set(.running(saved?.done ?? 0, saved?.total ?? 1), for: request.key)
        execution.foreground()
        request.gate.setActive(true)
        armBackground(for: request)
        if saved == nil { run(id: request.id) }
    }

    private func run(id: UUID) {
        guard let request = active, request.id == id, worker == nil else { return }
        let startup = prepared
        let gate = request.gate
        let capture = request.capture
        let lines = request.lines
        let duration = request.durationMs
        let language = request.language
        let vocalModel = request.vocalModel
        let intent = request.intent
        let songTitle=request.songTitle
        let models = request.models
        let historyID = request.key.historyID
        worker = Task.detached(priority: .background) { [weak self] in
            await startup?.value
            let output: Output
            do {
                guard let self else { throw CancellationError() }
                try await self.checkpoint(id: id, gate: gate)
                let directory = try MusicAlignmentScratch.make(id)
                let recording = try capture.snapshot(in: directory)
                let runner = MusicSongModelAligner()
                let result = try await runner.run(recording: recording, lines: lines, durationMs: duration,
                    directory: models, language: language, vocalModel: vocalModel, intent: intent,songTitle:songTitle, waitForForeground: {
                        try await self.checkpoint(id: id, gate: gate)
                    }) { [weak self] done, total in
                    await self?.reportProgress(id: id, done: done, total: total)
                }
                if let digest = result.recordingDigest {
                    await MusicReplayFingerprint.shared.remember(digest, original: capture.original,
                                                               unchanged: capture.originalStamp)
                }
                if let path = result.relativePath, !result.rows.isEmpty || !result.originalFallback.isEmpty {
                    await MusicAlignmentBadgeHistory.shared.record(historyID, relativePath: path)
                }
                output = .success(result)
            } catch {
                output = .failure(error)
            }
            let cleaned = MusicAlignmentScratch.remove(id)
            await ModelAlignmentDiagnostics.shared.record(run: id, model: language.diagnostic,
                stage: .alignmentScratchCleanup, outcome: cleaned ? .completed : .failed,
                reason: cleaned ? nil : .runtime, outputCount: cleaned ? 1 : 0)
            await self?.finish(id, output: output)
        }
    }

    private func reportProgress(id: UUID, done: Int, total: Int) {
        guard let active, active.id == id, stoppingID != id else { return }
        if case .paused = display.state(for: active.key) { return }
        display.set(.running(done, total), for: active.key)
        continuedProgress?(done, total)
    }

    private func finish(_ id: UUID, output: Output) {
        guard let request = active, request.id == id else { return }
        worker = nil
        active = nil
        stoppingID = nil
        pauseRequested = nil
        display.setManuallyPaused(false, for: request.key)
        execution.release()
        if case .success = output { releaseBackground(success: true) }
        else { releaseBackground(success: false) }
        switch output {
        case .success(let result):
            let done = result.rows.count
            lastHistoryCheck[request.key]=nil
            display.set(.verified(done: done, total: result.totalLines, exact: result.isFullyCompleted,completed:result.completedLineCount), for: request.key)
            if UIApplication.shared.applicationState == .active {
                if done == 0 {
                    ToastCenter.shared.show("歌词对齐未通过，沿用原时间，可在设置导出日志")
                } else if let total=result.totalLines,result.completedLineCount<total {
                    ToastCenter.shared.show("已完成 \(result.completedLineCount)/\(total) 行，另有 \(total-result.completedLineCount) 行待补齐")
                } else {
                    ToastCenter.shared.show("已对齐 \(done) 行")
                }
            }
        case .failure(let error):
            display.set(request.before.hasVerifiedResult ? request.before :
                        (error is CancellationError ? .interrupted : .hidden), for: request.key)
        }
        display.setStemStage(nil, for: request.key)
        request.completion(output)
        startNext()
        publishPickerLock()
    }
}

@MainActor
public enum MusicAlignmentStartup {
    public static func prepare() { MusicAlignmentJobs.shared.prepareForLaunch() }
}
