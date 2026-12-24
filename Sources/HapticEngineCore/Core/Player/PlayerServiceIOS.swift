#if os(iOS)
import Combine
import AVFoundation
import Foundation
import UIKit

enum RepeatMode: String, CaseIterable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Where playback started from — listed under "Recently Played" in the Dock
/// menu, where picking one reloads it and starts playing again.
///
/// This is deliberately separate from `PlaySource`: heartbeat mode plays out
/// of the liked-songs playlist for scrobbling purposes, but as a *place* it is
/// its own thing, and the recents page has no source at all.
struct PlayContext: Codable, Hashable {
    enum Kind: String, Codable {
        /// Reloaded by id.
        case playlist, album, artist
        /// Fixed per-account entry points, each reloaded from its own API.
        case daily, cloud, recents, heartbeat, fm
    }

    let kind: Kind
    /// Zero for the fixed entry points, which have no id of their own.
    let id: Int
    let name: String

    static func playlist(id: Int, name: String) -> PlayContext {
        .init(kind: .playlist, id: id, name: name)
    }

    static func album(id: Int, name: String) -> PlayContext {
        .init(kind: .album, id: id, name: name)
    }

    static func artist(id: Int, name: String) -> PlayContext {
        .init(kind: .artist, id: id, name: name)
    }

    static var daily: PlayContext { .init(kind: .daily, id: 0, name: HapticL10n.string( "每日推荐")) }
    static var cloud: PlayContext { .init(kind: .cloud, id: 0, name: HapticL10n.string( "音乐云盘")) }
    static var recents: PlayContext { .init(kind: .recents, id: 0, name: HapticL10n.string( "最近播放")) }
    static var heartbeat: PlayContext { .init(kind: .heartbeat, id: 0, name: HapticL10n.string( "心动模式")) }
    static var fm: PlayContext { .init(kind: .fm, id: 0, name: HapticL10n.string( "私人漫游")) }

    /// Identity is the place, not its current title — a renamed playlist is
    /// still the same entry in the recents list.
    static func == (lhs: PlayContext, rhs: PlayContext) -> Bool {
        lhs.kind == rhs.kind && lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(id)
    }
}

enum RightPanel {
    case lyrics, queue
}

/// The playback engine: queue, shuffle/repeat, personal FM, URL resolution,
/// lyrics and playback history, backed by the iOS streaming deck.
/// High-frequency playback position, isolated so per-tick updates only
/// re-render the scrubbers/lyrics that observe it — not every view holding
/// the PlayerService.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var progress: TimeInterval = 0
}

@MainActor
final class PlayerService: ObservableObject {
    static let shared = PlayerService()

    // MARK: - Observable state

    @Published private(set) var queue: [Track] = []
    @Published private(set) var shuffledQueue: [Track] = []
    @Published private(set) var playNextList: [Track] = []
    @Published private(set) var currentIndex = -1
    @Published private(set) var currentTrack: Track? {
        didSet {
            if currentTrack?.id != oldValue?.id || currentTrack?.name != oldValue?.name {
                updateMusicHapticLyricInputs(ignorePriorLyrics: currentTrack?.id != oldValue?.id)
            }
            guard currentTrack?.id != oldValue?.id else { return }
            lyricHighlightRows = [:]
            lyricLineEvidence = [:]
            cancelLyricLineEvidence()
            lyricsTimingSteps = currentTrack.map {
                UserDefaults.standard.integer(forKey: "lyrics.timing.\($0.id)")
            } ?? 0
        }
    }
    /// Positive values display lyrics earlier; integer tenths avoid rounding drift.
    @Published private(set) var lyricsTimingSteps = 0 {
        didSet {
            updateLyricsCursor(at: livePlaybackTime)
            lyricsCursor.seekRevision &+= 1
            musicReactiveHaptics.setLyricMarks(applyingModelTimings(to: calibratedLyricMarks ?? musicHapticLyricMarks), offset: lyricsTimeOffset,
                                               instrumental: musicHapticsUsesInstrumentalAudio)
        }
    }
    var lyricsTimeOffset: TimeInterval { Double(lyricsTimingSteps) / 10 }

    func adjustLyricsTiming(by steps: Int) {
        setLyricsTiming(steps: lyricsTimingSteps + steps)
    }

    func setLyricsTiming(steps: Int) {
        guard let track = currentTrack else { return }
        lyricsTimingSteps = steps
        scheduleLyricsResync()
        let key = "lyrics.timing.\(track.id)"
        if steps == 0 { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(steps, forKey: key) }
    }
    private var playbackAccountID: Int?
    @Published private(set) var source: PlaySource = .none
    private let qishuiContinuation = QishuiQueueContinuation()
    private var qishuiFeedDrained = false
    @Published private var isLoadingQishuiFeed = false
    @Published private(set) var pendingQishuiScene: QishuiListeningScene?
    @Published private var fmLoadID: UUID?

    var showsPlaybackLoading: Bool {
        isLoadingQishuiFeed || fmLoadID != nil
            || (isPlaying && (trackResolution?.generation == resolveGeneration || isBuffering))
    }
    @Published private var trackResolution: (generation: Int, task: Task<Void, Never>)?
    private var qishuiPrefetch: (trackID: String, quality: AudioQuality, task: Task<Void, Never>)?
    @Published private(set) var isPlaying = false {
        didSet {
            updateLyricsCursor(at: livePlaybackTime)
            samplePlaybackReporting()
            if isPlaying != oldValue {
                refreshClockSampling()
                updateMusicReactiveHaptics()
            }
        }
    }
    @Published private(set) var isBuffering = false {
        didSet {
            updateLyricsCursor(at: livePlaybackTime)
            samplePlaybackReporting()
            if isBuffering != oldValue {
                refreshClockSampling()
                updateMusicReactiveHaptics()
            }
        }
    }
    @Published private(set) var duration: TimeInterval = 0
    typealias AudioQualityBadgeState = PlaybackState.AudioQualityBadge
    /// Keep the last resolved badge while the next stream is being resolved.
    @Published private(set) var audioQualityBadgeState: AudioQualityBadgeState?
    @Published private(set) var servedQishuiQualityOption: AudioQualityOption?
    @Published private(set) var servedQuality: String? {
        didSet {
            // A third-party stream keeps its "external source" badge; the
            // badge reads the served tier alongside it.
            if let servedQuality, !servedQuality.isEmpty, unblockSource == nil {
                audioQualityBadgeState = .quality(servedQuality)
            }
        }
    }
    @Published private(set) var isSwitchingAudioQuality = false
    private var isReplacingQualityStream = false
    /// The quality title of the third-party stream, with its bitrate.
    @Published private(set) var externalQualityTitle: String?
    /// Bits per second the third-party source reported, kept with its cached copy.
    private var externalBitrate: Int?
    @Published private(set) var unblockSource: String? {
        didSet {
            if unblockSource == nil { externalQualityTitle = nil; externalBitrate = nil }
            if unblockSource != nil {
                audioQualityBadgeState = .externalSource
            } else if oldValue != nil, let servedQuality, !servedQuality.isEmpty {
                audioQualityBadgeState = .quality(servedQuality)
            }
        }
    }
    @Published private(set) var isTrial = false
    let clock = PlaybackClock()
    let lyricsCursor = LyricsCursor()
    let sleepTimer = SleepTimer()
    /// Passthrough to the clock so existing `progress` reads/writes keep working.
    var progress: TimeInterval {
        get { clock.progress }
        set { clock.progress = newValue }
    }
    @Published var repeatMode: RepeatMode = .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat") }
    }

    @Published private(set) var shuffleEnabled = false
    @Published var volume: Float = 1 {
        didSet {
            engine.volume = volume
            UserDefaults.standard.set(volume, forKey: "player.volume")
        }
    }

    @Published private(set) var singAvailable = false
    // Only a verified, committed model result for the actual loaded recording
    // and current lyrics qualifies; a history badge or partial checkpoint doesn't.
    @Published private(set) var singingLyricAlignmentVerified = false
    var singingControlReady: Bool { singingLyricAlignmentVerified && singAvailable && currentTrack != nil }
    /// Presentation only: reserve the microphone slot while the newly opened
    /// recording's existing eligibility check has not returned.
    @Published private(set) var singingVerificationPending = true
    @Published private(set) var singVocalLevel: Double = 1
    private var singLookup: Task<Void, Never>?
    private var singLookupID = UUID()

    func setSingVocalLevel(_ level: Double) {
        guard singAvailable, level.isFinite else { return }
        let clamped = min(1, max(0, level))
        if abs(singVocalLevel - clamped) < 0.0001 { return }
        singVocalLevel = clamped
        engine.setSingingLevel(clamped)
    }

    func invalidateSingingCache(checkingNextRecording: Bool = false) {
        if singingVerificationPending != checkingNextRecording {
            singingVerificationPending = checkingNextRecording
        }
        singLookup?.cancel()
        singLookup = nil
        singLookupID = UUID()
        engine.setSingingPCM(nil)
        if singAvailable { singAvailable = false }
        if singVocalLevel != 1 { singVocalLevel = 1 }
    }

    func generateKimSingingStems(for track: Track) {
        let key = MusicAlignmentTrackKey(track)
        guard currentTrack.map(MusicAlignmentTrackKey.init) == key, !isTrial,
              let recording = lyricCalibrationRecording, lyricDisplayRecordingGeneration == resolveGeneration,
              let models = HapticEnginePaths.modelDirectory else {
            ToastCenter.shared.show("请先播放这首歌，并确认歌曲已完整缓存")
            return
        }
        // The worker first checks exact saved Kim vocals. They can produce
        // the accompaniment even if the separater model is not downloaded.
        do {
            let started = try modelAlignmentJobs.generateSingingStems(key: key, original: recording, models: models) { [weak self] result in
                switch result {
                case .success:
                    if self?.currentTrack.map(MusicAlignmentTrackKey.init) == key { self?.refreshSingingStems() }
                    ToastCenter.shared.show("Kim 人声与伴奏已就绪")
                case .failure(let error):
                    if error is CancellationError {
                        ToastCenter.shared.show("已暂停生成，进度已保留")
                    } else if let failure=error as? MusicAlignmentInference.Failure,case .missingAsset=failure {
                        ToastCenter.shared.show("缺少 Kim Vocal 2，请到「模型管理」检查")
                    } else if let failure=error as? MusicSingingStems.Failure,case .insufficientSpace=failure {
                        ToastCenter.shared.show("存储空间不足，无法保存双轨")
                    } else {ToastCenter.shared.show("未能生成双轨，请检查 Kim 模型或存储空间")}
                }
            }
            ToastCenter.shared.show(started ? "正在用 Kim 生成人声与伴奏" : "有模型任务在运行，请等它结束或先暂停对齐")
        } catch {
            ToastCenter.shared.show("无法读取完整录音，请确认歌曲已缓存")
        }
    }

    func cancelKimSingingStems(for track: Track) {
        modelAlignmentJobs.cancelSingingGeneration(for: MusicAlignmentTrackKey(track))
    }

    private func refreshSingingStems() {
        let lookupID = UUID()
        let fromDownload = offlinePlaybackLease != nil
        let diag = ModelAlignmentDiagnostics.shared
        @Sendable func report(_ reason: ModelAlignmentDiagnostics.Reason?, elapsed: Int? = nil) async {
            await diag.record(run: lookupID, model: .kimVocal2, stage: .singingPlaybackCheck,
                              outcome: reason == nil ? .completed : .skipped, reason: reason,
                              elapsedMs: elapsed, inputCount: fromDownload ? 1 : 0)
        }
        let block: ModelAlignmentDiagnostics.Reason? = if isTrial { .singingTrial }
            else if !engine.supportsSinging { .singingDeckUnavailable }
            else if lyricCalibrationRecording == nil || lyricDisplayRecordingGeneration != resolveGeneration {
                .singingRecordingUnavailable
            } else { nil }
        guard let recording = lyricCalibrationRecording, block == nil else {
            if singingVerificationPending { singingVerificationPending = false }
            if let block, fromDownload { Task { await report(block) } }
            return
        }
        singLookup?.cancel()
        singLookupID = lookupID
        let installation = engineInstallationID
        singLookup = Task { [weak self] in
            let started = Date()
            let job = Task.detached(priority: .utility) { () -> (MusicSingingPCM?, ModelAlignmentDiagnostics.Reason?) in
                guard MusicSingingStems.hasCandidates() else { return (nil, .singingCacheEmpty) }
                let fingerprint = try? await MusicReplayFingerprint.shared.resolve(recording) {
                    try MusicAlignmentAudioClip.fingerprint($0)
                }
                guard let fingerprint, !Task.isCancelled else { return (nil, .singingRecordingUnreadable) }
                guard let pair = MusicSingingStems.lookup(recordingSHA256: fingerprint.digest, modelSHA256: MusicVocalModel.kimVocal2.sha) else {
                    return (nil, .singingNoPairForRecording)
                }
                guard let pcm = MusicSingingPCM(vocal: pair.vocal, accompaniment: pair.accompaniment,
                                                frames: pair.frameCount) else { return (nil, .singingPairUnreadable) }
                return (pcm, nil)
            }
            let (loaded, reason) = await withTaskCancellationHandler {
                await job.value
            } onCancel: {
                job.cancel()
            }
            guard let self, !Task.isCancelled, self.singLookupID == lookupID,
                  self.engineInstallationID == installation,
                  self.lyricCalibrationRecording == recording else { return }
            self.singLookup = nil
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            guard let loaded else {
                self.invalidateSingingCache()
                if reason != .singingCacheEmpty || fromDownload { await report(reason, elapsed: elapsed) }
                return
            }
            if let duration = self.engine.playbackDuration(referenceDuration: self.duration),
               abs(loaded.duration - duration) > 0.75 {
                self.invalidateSingingCache()
                await report(.singingDurationMismatch, elapsed: elapsed)
                return
            }
            // A valid, already attached pair needn't disturb the sound or the slider.
            guard !self.singAvailable else {
                if self.singingVerificationPending { self.singingVerificationPending = false }
                return
            }
            self.engine.setSingingPCM(loaded, level: self.singVocalLevel)
            self.singAvailable = true
            if self.singingVerificationPending { self.singingVerificationPending = false }
            await report(nil, elapsed: elapsed)
        }
    }

    @Published private(set) var isFMMode = false
    /// The QQ listening mode FM is playing; nil is the regular FM feed.
    @Published private(set) var qqFMSceneID: String?
    @Published private(set) var fmUpcoming: [Track] = []
    /// Where playback was most recently started from, newest first —
    /// surfaced as "Recently Played" in the Dock menu.
    @Published private(set) var recentContexts: [PlayContext] = []
    @Published private(set) var lyrics: ParsedLyrics? {
        didSet {
            // Retained/online lyrics can resolve to the very same value.
            // Re-publishing it must not discard timing or restart the wipe.
            guard oldValue != lyrics else { return }
            resetModelAlignment()
            lyricsRevision &+= 1
            lyricHighlightRows = [:]
            lyricLineEvidence = [:]
            authoredLyricsHaveWordTiming = lyrics?.lines.contains(where: { $0.words?.isEmpty == false }) == true
            updateMusicHapticLyricInputs(deferAnalysisForModel: true)
            loadSavedModelAlignment()
            publishLyricHighlightRows()
            updateLyricsCursor(at: livePlaybackTime)
        }
    }
    @Published private(set) var lyricHighlightRows: [Int: LyricLine] = [:]
    private var lyricLineEvidence: [Int: [LyricWord]] = [:]
    private var lyricLineEvidenceJob: Task<[Int: [LyricWord]], Never>?
    private var lyricLineEvidenceID = UUID()
    private var lyricDisplayRecordingGeneration: Int?

    private func cancelLyricLineEvidence() {
        lyricLineEvidenceJob?.cancel()
        lyricLineEvidenceJob = nil
        lyricLineEvidenceID = UUID()
    }

    private func refreshLyricLineEvidence(enabled: Bool? = nil) {
        cancelLyricLineEvidence()
        guard !awaitingSavedModelAlignment, playbackTimingResult == nil,
              #available(iOS 26.0, *), enabled ?? SettingsManager.shared.verbatimLyrics,
              let url = lyricCalibrationRecording, lyricDisplayRecordingGeneration == resolveGeneration,
              let lyrics, !lyrics.isInstrumental,
              let track = currentTrack,
              !MusicInstrumentalHapticPolicy.isInstrumental(title: track.name, hasLyricsInstrumentalMarker: false),
              lyrics.lines.count >= 2 else { return }
        let source = lyrics.lines.map {
            (id: $0.id, start: $0.time, text: $0.text,
             hasWords: modelOriginalFallbackRows.contains($0.id) || modelTimingRows[$0.id] != nil || (!$0.wordsAreLineEstimate && $0.words?.isEmpty == false))
        }
        guard source.dropLast().contains(where: { !$0.hasWords }) else { return }
        let id = lyricLineEvidenceID
        // The asset is downloaded only on an unmetered path with ample room.
        // Never evict assets, and never upload audio or request microphone use.
        let hasUnmeteredPath = networkState.isKnown && networkState.connected
            && !networkState.expensive && !networkState.constrained
        let diskCapacity = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let freeBytes = diskCapacity?.volumeAvailableCapacityForImportantUsage ?? 0
        let allowAssetDownload = hasUnmeteredPath && freeBytes >= 3_000_000_000
        let worker = Task.detached(priority: .utility) {
            let spans = await LyricLocalSpeechEvidence.read(url, lyrics: source.map(\.text).joined(separator: "\n"),
                                                            allowAssetDownload: allowAssetDownload)
            guard !Task.isCancelled, !spans.isEmpty else { return [Int: [LyricWord]]() }
            var retimed: [Int: [LyricWord]] = [:]
            for (current, next) in zip(source, source.dropFirst()) where !current.hasWords {
                if Task.isCancelled { return [:] }
                if let words = LyricLineEvidenceAlignment.match(current.text, start: current.start,
                                                                nextLine: next.start, spans: spans) {
                    retimed[current.id] = words
                }
            }
            return retimed
        }
        lyricLineEvidenceJob = worker
        let oldTail = lyricCalibrationWorkerTail
        lyricCalibrationWorkerTail = Task {
            _ = await oldTail?.value
            _ = await worker.value
        }
        Task { @MainActor [weak self] in
            let result = await worker.value
            guard let self, self.lyricLineEvidenceID == id, !worker.isCancelled else { return }
            self.lyricLineEvidenceJob = nil
            self.lyricLineEvidence = result
            self.publishLyricHighlightRows()
        }
    }

    private func publishLyricHighlightRows(afterSeek: Bool = false) {
        guard let lyrics else { return }
        let freeze = afterSeek ? -Double.infinity : (isPlaying ? lyricsCursor.playbackTime + 0.35 : -Double.infinity)
        var anchors: [TimeInterval: TimeInterval] = [:]
        for mark in calibratedLyricMarks ?? [] { anchors[mark.authoredStart] = mark.start }
        var rows = lyricHighlightRows
        for (index, line) in lyrics.lines.enumerated() {
            // Verified timing and focus move together on a completed read.
            // Only heuristic updates keep the old protection for visible rows.
            if !afterSeek && modelTimingRows[line.id] == nil &&
                (line.time <= freeze || lyricsCursor.activeIndices.contains(index)) { continue }
            var display = line
            if let words = modelTimingRows[line.id] {
                display.words = MusicAlignmentSidecar.Word.displayWords(words).map { LyricWord(text: $0.text, start: Double($0.startMs)/1000,
                                                     duration: Double($0.endMs-$0.startMs)/1000, uniformLinear:$0.anchoredUniformStartMs != nil || $0.partialWordEstimate==true) }
                if let first = display.words?.first { display.time = first.start }
                display.wordsAreLineEstimate = false
            } else if modelOriginalFallbackRows.contains(line.id) {
                rows[line.id] = nil
                continue
            } else if (!line.wordsAreLineEstimate && line.words?.isEmpty == false), let words = line.words {
                display.words = LyricHighlightProjection.project(words, using: anchors, freezeUntil: freeze)
            } else if let words = lyricLineEvidence[line.id], (words.first?.start ?? 0) > freeze {
                display.words = words
                display.wordsAreLineEstimate = false
            }
            if display.words != line.words { display.updateSecondaryLyricPhrasing() }
            if let sourceRomanization = line.romanizationWords, !line.romanizationWordsAreEstimated {
                display.romanizationWords = LyricHighlightProjection.project(sourceRomanization,
                    using: anchors, freezeUntil: freeze)
            }
            rows[line.id] = modelTimingRows[line.id] == nil && display == line ? nil : display
        }
        if rows != lyricHighlightRows { lyricHighlightRows = rows }
    }

    private var playbackTimingResult: MusicSongModelAligner.Result?
    private var didLogChosenLyric = false
    private var didLogModelPoint = false

    private func clearTimingProof() {
        didLogChosenLyric = false
        didLogModelPoint = false
    }

    func noteModelLyricRendered(lineID: Int, displayed: [LyricWord]?) {
        guard !didLogChosenLyric, let timing = playbackTimingResult,
              let source = timing.rows[lineID], let displayed,
              SettingsManager.shared.verbatimLyrics else { return }
        let expected = MusicAlignmentSidecar.Word.displayWords(source).map {
            LyricWord(text: $0.text, start: Double($0.startMs)/1000, duration: Double($0.endMs-$0.startMs)/1000, uniformLinear:$0.anchoredUniformStartMs != nil || $0.partialWordEstimate==true)
        }
        guard !expected.isEmpty, displayed == expected else { return }
        didLogChosenLyric = true
        Task { await ModelAlignmentDiagnostics.shared.record(run: timing.run, model: timing.language.diagnostic,
            stage: .lyricTimingUsed, outcome: .completed, outputCount: expected.count,
            relativeTimingFile: timing.relativePath, timingSource: .modelPriority) }
    }

    private func noteModelPointStarted() {
        guard !didLogModelPoint, let timing = playbackTimingResult else { return }
        didLogModelPoint = true
        Task { await ModelAlignmentDiagnostics.shared.record(run: timing.run, model: timing.language.diagnostic,
            stage: .vocalPointStarted, outcome: .completed,
            relativeTimingFile: timing.relativePath, timingSource: .modelPriority) }
    }

    private let modelAlignmentJobs = MusicAlignmentJobs.shared
    var modelAlignmentDisplay: MusicModelAlignmentDisplay { modelAlignmentJobs.display }
    private var modelOriginalFallbackRows = Set<Int>()
    private var modelTimingRows: [Int: [MusicAlignmentSidecar.Word]] = [:]
    private var modelLyricFocusRevision: UInt = 0
    private var verifiedLyricFocus: [Int: [LyricSyllable]] = [:]

    private func updateVerifiedLyricFocus() {
        var next: [Int: [LyricSyllable]] = [:]
        if !modelTimingRows.isEmpty, let lyrics {
            for (index, original) in lyrics.lines.enumerated() where modelTimingRows[original.id] != nil {
                if let words = lyricHighlightRows[original.id]?.words, !words.isEmpty {
                    next[index] = words.map { .init(text: $0.text, startTime: $0.start, endTime: $0.end) }
                }
            }
        }
        if next != verifiedLyricFocus {
            verifiedLyricFocus = next
            modelLyricFocusRevision &+= 1
        }
    }
    private var modelAlignmentTask: Task<Void, Never>?
    private var modelAlignmentID = UUID()
    private struct ModelReplayKey: Equatable {
        let url: URL
        let generation: Int
        let lyricRevision: UInt
    }
    private var lastModelReplayKey: ModelReplayKey?
    private var awaitingSavedModelAlignment = false

    private func resetModelAlignment() {
        modelAlignmentTask?.cancel()
        modelAlignmentTask = nil
        modelAlignmentID = UUID()
        lastModelReplayKey = nil
        awaitingSavedModelAlignment = false
        modelTimingRows = [:]
        if singingLyricAlignmentVerified { singingLyricAlignmentVerified = false }
        updateVerifiedLyricFocus()
        modelOriginalFallbackRows = []
        playbackTimingResult = nil
        musicReactiveHaptics.onVerifiedModelPointScheduled = nil
        clearTimingProof()
    }

    private func modelAlignmentInput() -> (URL, [MusicSongModelAligner.Line], Int)? {
        guard let url = lyricCalibrationRecording, lyricDisplayRecordingGeneration == resolveGeneration,
              let lyrics, !lyrics.isInstrumental, let currentTrack,
              !MusicInstrumentalHapticPolicy.isInstrumental(title: currentTrack.name, hasLyricsInstrumentalMarker: false),
              duration.isFinite, duration > 0, duration <= 7200 else { return nil }
        let lines = lyrics.lines.compactMap { line -> MusicSongModelAligner.Line? in
            guard line.time.isFinite, (0...7200).contains(line.time) else { return nil }
            let endHint: Int?
            if !line.wordsAreLineEstimate, let words = line.words, let first = words.first, let last = words.last,
               first.start.isFinite, abs(first.start - line.time) <= 0.55,
               last.end.isFinite, (0...7200).contains(last.end), last.end > first.start {
                endHint = Int((last.end * 1000).rounded())
            } else { endHint = nil }
            return .init(id: line.id, startMs: Int((line.time * 1000).rounded()), text: line.text,
                         authoredEndMs: endHint)
        }
        return lines.isEmpty ? nil : (url, lines, Int((duration * 1000).rounded()))
    }

    func hasAlignmentJob(for track: Track) -> Bool {
        modelAlignmentJobs.hasJob(MusicAlignmentTrackKey(track))
    }

    func hasAlignmentJob(for row: ManualLocalCacheRow) -> Bool {
        modelAlignmentJobs.hasExactCacheJob(MusicAlignmentTrackKey(row.track), row: row)
    }

    func pauseAlignment(for track: Track) {
        modelAlignmentJobs.pauseAlignment(for: MusicAlignmentTrackKey(track))
    }

    func resumeAlignment(for track: Track) {
        modelAlignmentJobs.continueAlignment(for: MusicAlignmentTrackKey(track))
    }

    func stopAlignment(for track: Track) {
        modelAlignmentJobs.stopAlignment(for: MusicAlignmentTrackKey(track))
    }

    func continueLyricsAndHaptics(for track: Track) {
        let key = MusicAlignmentTrackKey(track)
        guard currentTrack.map(MusicAlignmentTrackKey.init) == key,
              let input = modelAlignmentInput() else {
            ToastCenter.shared.show("请先播放这首歌，并确认已完整缓存且有歌词")
            return
        }
        let generation = resolveGeneration
        let revision = lyricsRevision
        let chosenModel = MusicVocalModel.selected
        Task { @MainActor [weak self] in
            let result = try? await MusicSongModelAligner().cached(recording: input.0, lines: input.1, durationMs: input.2)
            guard let self, self.resolveGeneration == generation, self.lyricsRevision == revision,
                  self.currentTrack.map(MusicAlignmentTrackKey.init) == key, !self.hasAlignmentJob(for: track) else { return }
            let language: MusicSOFALanguage
            if let result, !result.rows.isEmpty || !result.originalFallback.isEmpty {
                language = result.language
            } else {
                language = result?.continuation.flatMap { MusicSOFALanguage(rawValue: $0.language) }
                    ?? MusicSongModelAligner.language(for: input.1)
            }
            self.alignLyricsAndHaptics(for: track, language: language, resumeModel: chosenModel, intent: .supplement)
        }
    }

    func alignLyricsAndHaptics(for track: Track, language: MusicSOFALanguage? = nil,
                                    resumeModel: MusicVocalModel? = nil,
                                    intent: MusicAlignmentSidecarStore.Intent = .resume) {
        let key = MusicAlignmentTrackKey(track)
        guard currentTrack.map(MusicAlignmentTrackKey.init) == key,
              let input = modelAlignmentInput(),
              let models = HapticEnginePaths.modelDirectory else {
            ToastCenter.shared.show("请先播放这首歌，并确认歌曲已完整缓存且有歌词")
            return
        }
        let selected = language ?? MusicSongModelAligner.language(for: input.1)
        let vocalModel = resumeModel ?? MusicVocalModel.selected
        do {
            let status = try modelAlignmentJobs.enqueue(key: key, original: input.0, lines: input.1,
                durationMs: input.2, language: selected, vocalModel: vocalModel, models: models, intent: intent,songTitle:track.name,
                exactCache: strictManualCacheRows?[track.id]) { [weak self] outcome in
                guard let self, self.currentTrack.map(MusicAlignmentTrackKey.init) == key else { return }
                switch outcome {
                case .success:
                    // Revalidate the current recording and lyric version.
                    self.lastModelReplayKey = nil
                    self.loadSavedModelAlignment()
                case .failure(let error):
                    self.lastModelReplayKey = nil
                    self.loadSavedModelAlignment()
                    let reason: String
                    switch error {
                    case is CancellationError:
                        reason = "已停止，同一语言可从断点继续"
                    case MusicAlignmentInference.Failure.missingAsset:
                        if !FileManager.default.fileExists(atPath: vocalModel.file(in: models).path) {
                            reason = "缺少\(vocalModel.label)，请到「模型管理」检查"
                        } else {
                            reason = "缺少\(selected.label) SOFA 模型或配套配置"
                        }
                    case MusicAlignmentInference.Failure.invalidAsset:
                        reason = "\(vocalModel.label) 或\(selected.label) SOFA 文件校验失败，请到设置 → 模型管理检查"
                    case MusicSongModelAligner.Failure.noEligibleLines:
                        reason = "所选语言没有可对齐的歌词行"
                    case MusicSingingStems.Failure.insufficientSpace:
                        reason = "存储空间不足，无法保存完整人声轨"
                    case MusicSongModelAligner.Failure.missingDictionary, MusicSongModelAligner.Failure.invalidDictionary:
                        reason = "缺少或无法读取英语词典"
                    default:
                        reason = "未能对齐，可在设置导出日志"
                    }
                    if #available(iOS 16.2, *),
                       MusicLiveStatus.shared.alignmentStopped(reason: reason, cancelled: error is CancellationError) { return }
                    ToastCenter.shared.show(reason)
                }
            }
            switch status {
            case .accepted:
                if #available(iOS 16.2, *), MusicLiveStatus.shared.queued(alignmentLanguage: selected.label) { break }
                ToastCenter.shared.show("已加入\(selected.label)对齐，切歌不会中断")
            case .duplicate: break
            case .busy: ToastCenter.shared.show("对齐队列已满，请稍后重试")
            }
        } catch {
            ToastCenter.shared.show("无法读取完整录音，请确认歌曲已缓存")
        }
    }

    /// Keep authored timing usable immediately, but settle the validated
    /// sidecar before spending work on any of its fallback analyzers.
    private func loadSavedModelAlignment(replayFromStart: Bool = false) {
        guard let input = modelAlignmentInput() else {
            refreshUncoveredLyricTimings()
            return
        }
        let key = ModelReplayKey(url: input.0, generation: resolveGeneration, lyricRevision: lyricsRevision)
        guard replayFromStart || lastModelReplayKey != key else { return }
        lastModelReplayKey = key
        guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                .appendingPathComponent("lyric/aligned", isDirectory: true),
              FileManager.default.fileExists(atPath: folder.path) else {
            refreshUncoveredLyricTimings()
            return
        }
        awaitingSavedModelAlignment = true
        startModelTimingReadback(input, replayFromStart: replayFromStart)
    }

    private func refreshUncoveredLyricTimings() {
        refreshLyricCalibration()
        refreshLyricLineEvidence()
    }

    /// Playback owns only matching reads; it never owns or cancels inference.
    private func startModelTimingReadback(_ input: (URL, [MusicSongModelAligner.Line], Int), replayFromStart: Bool) {
        modelAlignmentTask?.cancel()
        let id = UUID()
        modelAlignmentID = id
        let worker = MusicSongModelAligner()
        let generation = resolveGeneration
        let badgeKey=currentTrack.map(MusicAlignmentTrackKey.init)
        let badgeEpoch=badgeKey.map{modelAlignmentDisplay.readEpoch(for:$0)}
        let job = Task { @MainActor [weak self] in
            do {
                let result = try await worker.cached(recording: input.0, lines: input.1, durationMs: input.2)
                guard let self, !Task.isCancelled, self.modelAlignmentID == id,
                      self.resolveGeneration == generation else { return }
                let rows = result.rows
                self.awaitingSavedModelAlignment = false
                self.modelAlignmentTask = nil
                self.modelTimingRows = rows
                self.modelOriginalFallbackRows = result.originalFallback
                self.playbackTimingResult = result.relativePath == nil ? nil : result
                let verified = !result.isCheckpoint && result.relativePath != nil && result.completedLineCount > 0
                if self.singingLyricAlignmentVerified != verified { self.singingLyricAlignmentVerified = verified }
                if let track = self.currentTrack {
                    self.modelAlignmentDisplay.setContinuation(result.continuation != nil, for: MusicAlignmentTrackKey(track))
                }
                self.clearTimingProof()
                self.musicReactiveHaptics.onVerifiedModelPointScheduled = rows.isEmpty ? nil : { [weak self] in
                    self?.noteModelPointStarted()
                }
                if !result.isCheckpoint,let path=result.relativePath,
                   let badgeKey,let badgeEpoch,self.currentTrack.map(MusicAlignmentTrackKey.init)==badgeKey {
                    self.modelAlignmentJobs.showCachedResult(path,done:rows.count,total:result.totalLines,
                        exact:result.isFullyCompleted,completed:result.completedLineCount,for:badgeKey,epoch:badgeEpoch)
                }
                let fromIntro = replayFromStart && self.livePlaybackTime < 0.9
                self.publishLyricHighlightRows(afterSeek: fromIntro)
                self.updateVerifiedLyricFocus()
                self.updateLyricsCursor(at: self.livePlaybackTime)
                self.musicReactiveHaptics.setModelLyricMarks(
                    self.applyingModelTimings(to: self.playbackTimingResult == nil
                        ? self.calibratedLyricMarks ?? self.musicHapticLyricMarks : self.musicHapticLyricMarks),
                    offset: self.lyricsTimeOffset,
                    after: self.isPlaying && !fromIntro ? self.livePlaybackTime + self.lyricsTimeOffset + 0.35 : nil)
                self.refreshUncoveredLyricTimings()
            } catch {
                guard let self, !Task.isCancelled, self.modelAlignmentID == id else { return }
                self.modelAlignmentTask = nil
                self.awaitingSavedModelAlignment = false
                self.refreshUncoveredLyricTimings()
            }
        }
        modelAlignmentTask = job
        let prior = lyricCalibrationWorkerTail
        lyricCalibrationWorkerTail = Task {
            _ = await prior?.value
            _ = await job.value
        }
    }

    private func coveredModelHapticRanges() -> [Range<TimeInterval>] {
        guard !modelTimingRows.isEmpty, let lines = lyrics?.lines, !musicHapticsUsesInstrumentalAudio else { return [] }
        return lines.enumerated().compactMap { index, line in
            guard let words = modelTimingRows[line.id], let first = words.first, let last = words.last else { return nil }
            let start = min(line.time, Double(first.startMs)/1000)
            let next = index+1 < lines.count ? lines[index+1].time : duration
            let end = max(Double(last.endMs)/1000, next)
            return start.isFinite && end.isFinite && end > start ? start..<end : nil
        }
    }

    private func originalFallbackHapticRanges() -> [Range<TimeInterval>] {
        guard let lines = lyrics?.lines, !modelOriginalFallbackRows.isEmpty else { return [] }
        return lines.enumerated().compactMap { index, line in
            guard modelOriginalFallbackRows.contains(line.id) else { return nil }
            let end = index + 1 < lines.count ? lines[index + 1].time : duration
            return end > line.time ? line.time..<end : nil
        }
    }

    private func applyingModelTimings(to fallback: [MusicLyricHapticMark]) -> [MusicLyricHapticMark] {
        let ranges = coveredModelHapticRanges()
        let originalRanges = originalFallbackHapticRanges()
        guard (!ranges.isEmpty || !originalRanges.isEmpty), let lines = lyrics?.lines else { return fallback }
        var newMarks: [MusicLyricHapticMark] = []
        for line in lines {
            guard let words = modelTimingRows[line.id] else { continue }
            for word in words {
                if let vocalPoints = word.separatedVocalPointsMs {
                    // An estimated display start never schedules a tap.
                    for (point, next) in zip(vocalPoints, vocalPoints.dropFirst() + [word.endMs]) {
                        newMarks.append(.init(start: Double(point)/1000, end: Double(next)/1000, modelAligned: true))
                    }
                    continue
                }
                let edges = [word.startMs] + (word.interiorStartsMs ?? []) + [word.endMs]
                newMarks += zip(edges, edges.dropFirst()).map {
                    .init(start: Double($0.0)/1000, end: Double($0.1)/1000, modelAligned: true)
                }
            }
        }
        let retained = fallback.filter { mark in
            !ranges.contains(where: { $0.contains(mark.authoredStart) }) &&
            !originalRanges.contains(where: { $0.contains(mark.authoredStart) })
        }
        let original = musicHapticLyricMarks.filter { mark in originalRanges.contains { $0.contains(mark.authoredStart) } }
        return (retained + original + newMarks).sorted { $0.start < $1.start }
    }

    private var musicHapticLyricMarks: [MusicLyricHapticMark] = []
    private var musicHapticsUsesInstrumentalAudio = false

    private var lyricCalibrationEnabled = false
    private var analyzeHapticArticulations = false
    private var lyricCalibrationRecording: URL?
    private var lyricCalibrationCacheLease: UUID?
    private var lyricCalibrationJob: Task<[MusicLyricHapticMark], Never>?
    private var lyricCalibrationWorkerTail: Task<Void, Never>?
    private var lyricCalibrationJobID = UUID()
    private var lyricCalibrationObservation: AnyCancellable?
    private var calibratedLyricMarks: [MusicLyricHapticMark]?

    private func refreshLyricCalibration() {
        lyricCalibrationJob?.cancel()
        lyricCalibrationJob = nil
        lyricCalibrationJobID = UUID()
        let jobID = lyricCalibrationJobID
        calibratedLyricMarks = nil
        guard !awaitingSavedModelAlignment, playbackTimingResult == nil,
              lyricCalibrationEnabled || analyzeHapticArticulations,
              let url = lyricCalibrationRecording, !musicHapticLyricMarks.isEmpty,
              !musicHapticsUsesInstrumentalAudio else { return }
        let ranges = coveredModelHapticRanges() + originalFallbackHapticRanges()
        let authored = musicHapticLyricMarks.filter { mark in
            !ranges.contains(where: { $0.contains(mark.authoredStart) })
        }
        guard !authored.isEmpty else { return }
        let adjustExisting = lyricCalibrationEnabled
        let worker = Task.detached(priority: .utility) {
            let start = ContinuousClock.now
            await ModelAlignmentDiagnostics.shared.record(run: jobID, model: .existingOnsetCalibration,
                stage: .existingCalibration, outcome: .started, inputCount: authored.count)
            let result = await MusicLyricOnsetFileAnalysis.analyze(url, marks: authored, adjustExisting: adjustExisting)
            let parts = start.duration(to: .now).components
            let elapsedMs = Int(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
            let cancelled = Task.isCancelled
            let unchanged = result == authored
            await ModelAlignmentDiagnostics.shared.record(run: jobID, model: .existingOnsetCalibration,
                stage: unchanged && !cancelled ? .fallback : .existingCalibration,
                outcome: cancelled ? .cancelled : .completed,
                reason: unchanged && !cancelled ? .unchanged : nil, elapsedMs: elapsedMs,
                inputCount: authored.count, outputCount: result.count)
            return result
        }
        lyricCalibrationJob = worker
        let priorWorkerTail = lyricCalibrationWorkerTail
        lyricCalibrationWorkerTail = Task {
            _ = await priorWorkerTail?.value
            _ = await worker.value
        }
        Task { @MainActor [weak self] in
            let result = await worker.value
            guard let self, self.lyricCalibrationJobID == jobID else { return }
            self.lyricCalibrationJob = nil
            guard !worker.isCancelled, result != authored else { return }
            self.calibratedLyricMarks = result
            if adjustExisting { self.publishLyricHighlightRows() }
            self.musicReactiveHaptics.setCalibratedLyricMarks(self.applyingModelTimings(to: result),
                after: self.livePlaybackTime + self.lyricsTimeOffset + 0.35)
        }
    }

    private func setLyricCalibrationEnabled(_ enabled: Bool) {
        guard enabled != lyricCalibrationEnabled else { return }
        lyricCalibrationEnabled = enabled
        if !enabled, calibratedLyricMarks != nil {
            musicReactiveHaptics.setCalibratedLyricMarks(applyingModelTimings(to: musicHapticLyricMarks),
                after: livePlaybackTime + lyricsTimeOffset + 0.35)
        }
        refreshLyricCalibration()
    }


    private func updateMusicHapticLyricInputs(ignorePriorLyrics: Bool = false, deferAnalysisForModel: Bool = false) {
        let matchingLyrics = ignorePriorLyrics || currentTrack == nil ? nil : lyrics
        musicHapticsUsesInstrumentalAudio = MusicInstrumentalHapticPolicy.isInstrumental(title: currentTrack?.name ?? "",
            hasLyricsInstrumentalMarker: matchingLyrics?.isInstrumental == true)
        let marks = MusicInstrumentalHapticPolicy.lyricMarks(matchingLyrics?.timeline ?? [],
            instrumental: musicHapticsUsesInstrumentalAudio)
        if marks != musicHapticLyricMarks {
            musicHapticLyricMarks = marks
            if deferAnalysisForModel {
                lyricCalibrationJob?.cancel()
                lyricCalibrationJob = nil
                lyricCalibrationJobID = UUID()
                calibratedLyricMarks = nil
            } else {
                refreshLyricCalibration()
            }
        }
        musicReactiveHaptics.setLyricMarks(applyingModelTimings(to: calibratedLyricMarks ?? musicHapticLyricMarks), offset: lyricsTimeOffset,
            instrumental: musicHapticsUsesInstrumentalAudio)
    }
    /// Lets the lyric clock, sampled many times a second, skip comparing the whole lyrics.
    private var lyricsRevision: UInt = 0
    private var authoredLyricsHaveWordTiming = false
    private var lyricsSettingsObservation: AnyCancellable?
    @Published private(set) var lyricsLoadFailed = false
    @Published private(set) var lyricsSource: LyricsSource = .automatic
    @Published private(set) var resolvedLyricsSource: LyricsSource?
    @Published private(set) var lyricsSourceLoading = false
    private var lyricsRequestID = UUID()
    @Published var activePanel: RightPanel?
    @Published var showNowPlaying = false

    /// The list the player is walking through (shuffled or ordered).
    var activeQueue: [Track] { shuffleEnabled ? shuffledQueue : queue }

    var upcomingTracks: [Track] {
        guard !activeQueue.isEmpty, currentIndex >= 0 else { return playNextList }
        let rest = activeQueue.suffix(from: min(currentIndex + 1, activeQueue.count))
        return playNextList + Array(rest.prefix(200))
    }

    var hasCurrentTrack: Bool { currentTrack != nil }

    // MARK: - Engine

    private let engine = AudioPlaybackDeck()
    private let musicReactiveHaptics = MusicReactiveHaptics()
    private var musicHapticsSettingObservation: AnyCancellable?
    private var musicBedStrengthObservation: AnyCancellable?
    private var lastPlaybackCheckpoint = ContinuousClock.now

    /// Live playback position straight from the player, for smooth per-frame
    /// karaoke highlighting (the published `progress` is intentionally coarse).
    var livePlaybackTime: TimeInterval {
        if let pendingSeek, engine.itemID == pendingSeek.itemID { return pendingSeek.target }
        return engine.currentPlaybackTime ?? progress
    }
    private var pendingSeek: (target: TimeInterval, itemID: UUID)?
    private var seekCompletion: (@MainActor () -> Void)?
    private var clockSampling: Task<Void, Never>?
    private var lyricsResync: Task<Void, Never>?
    private var streamCache: StreamingAudioCacheWriter?
    private struct CachePlaybackLease {
        let id: UUID
        let library: AudioCache
    }
    private var audioCacheLease: CachePlaybackLease?
    private var engineInstallationID = UUID()
    private var resolveGeneration = 0
    private var lyricsLoad: (trackID: Int, generation: Int, requestID: UUID, task: Task<Void, Never>)?
    private var consecutiveFailures = 0
    private var attemptedUnblockSources: Set<AudioSourceID> = []
    /// Why the current track's sources failed so far, for the final message.
    private var playbackFailure: PlaybackFailure?
    /// The unblock loop owns failures of the stream it is opening.
    private var openingUnblockGeneration: Int?
    @Published private(set) var currentUnblockSourceID: AudioSourceID?
    /// The custom source the user picked for the current song, if any.
    @Published private(set) var pinnedSource: PinnedPlaybackSource?
    /// The resolve generation that already spent its one reload after a
    /// failed item, so a reload that fails too gives up instead of looping.
    private var itemRetryGeneration: Int?
    /// Set when a failure skips to the next song, so that skip keeps counting
    /// toward the stop after five in a row instead of resetting it.
    private var advancingAfterFailure = false
    private var scrobbled = false
    private var reportingBitrate: Int?
    private let historyReporter = PlaybackHistoryReporter()
    private let kugouReporter = KugouPlaybackReporter()
    private let cloudHistoryReporter = CloudHistoryReporter()
    private let localHistory = LocalHistoryRecorder()
    private var historySession: PlaybackHistoryReporter.Session?

    // MARK: - Offline playback (downloads)

    /// The song that could not play because it is not on this device.
    @Published var offlineIssue: OfflinePlaybackIssue?
    /// Held while the player item reads a downloaded file, so the download
    /// cannot be deleted from under it.
    private var offlinePlaybackLease: OfflinePlaybackLease?
    /// Whether the current song plays from its downloaded copy.
    var playsDownloadedCopy: Bool { offlinePlaybackLease != nil }
    private var offlineScan: Task<Void, Never>?
    private var offlineScanID = UUID()
    private var networkState = DownloadNetworkState.unknown
    private var networkObservation: AnyCancellable?
    /// Set by an automatic advance and consumed by `startPlaying`: a song that
    /// turns out to be missing offline is skipped rather than reported.
    private var pendingAutoAdvance = false
    private var currentWasAdvanced = false

    // MARK: - Queue prefetch (song cache)

    /// Fills the cache with the next few songs while the network is free.
    private let queuePrefetcher = QueuePrefetcher()
    private var prefetchObservations: Set<AnyCancellable> = []
    private var prefetchUpdateScheduled = false

    private enum ResolvedURLLoadResult {
        case loaded
        /// The stream was still wanted but could not be opened.
        case failed
        case superseded
    }

    private init() {
        sleepTimer.onDeadlineReached = { [weak self] in
            self?.pause()
        }
        // The iPad uses the system volume control; avoid a second persisted
        // gain underneath it. Other layouts retain their in-app volume control.
        volume = UIDevice.current.userInterfaceIdiom == .pad
            ? 1 : (UserDefaults.standard.object(forKey: "player.volume") as? Float ?? 0.8)
        engine.volume = volume
        repeatMode = UserDefaults.standard.string(forKey: "player.repeat")
            .flatMap(RepeatMode.init) ?? .off

        #if os(iOS)
        do {
            try setSessionCategory(mixing: sessionMixesWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Failed to activate audio session: \(error)")
        }
        // @Published delivers before the setting is stored; apply afterwards.
        mixSettingObservation = SettingsManager.shared.$mixWithOtherApps
            .removeDuplicates().dropFirst().sink { [weak self] _ in
                Task { @MainActor in self?.applyMixSetting() }
            }

        // Resume after interruptions (phone calls, WeChat voice messages, …).
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.handleAudioInterruption(note)
            }
        }
        // Pause when the output route disappears (headphones unplugged).
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.kugouReporter.finish(position: self.engine.currentPlaybackTime ?? self.progress, completed: false)
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
                guard reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
                self.musicReactiveHaptics.outputRouteDidChange(reason: reasonValue)
                if reason == .oldDeviceUnavailable {
                    if self.isPlaying || self.engine.hasPendingMiniTransport { self.pause() }
                    else { self.cancelMiniTransportIntent() }
                }
                self.updateMusicReactiveHaptics()
            }
        }
        #endif

        #if os(iOS)
        musicHapticsSettingObservation = SettingsManager.shared.$musicReactiveHaptics
            .combineLatest(SettingsManager.shared.$musicReactiveHapticsMode)
            .sink { [weak self] enabled, mode in
                self?.musicReactiveHaptics.setMode(mode)
                self?.musicReactiveHaptics.setIntensity(1)
                NowPlayingManager.shared.setCustomMusicHapticsEnabled(enabled)
                self?.musicReactiveHaptics.setEnabled(enabled)
                if let self, self.analyzeHapticArticulations != enabled {
                    self.analyzeHapticArticulations = enabled
                    if enabled || !self.lyricCalibrationEnabled { self.refreshLyricCalibration() }
                }
            }
        lyricCalibrationObservation = SettingsManager.shared.$lyricOnsetCalibration
            .removeDuplicates()
            .sink { [weak self] enabled in self?.setLyricCalibrationEnabled(enabled) }
        musicBedStrengthObservation = SettingsManager.shared.$musicBedStrength
            .combineLatest(SettingsManager.shared.$musicBedEnabled)
            .map { strength, enabled in MusicHapticBed.layerStrength(strength, enabled: enabled) }
            .removeDuplicates()
            .sink { [weak self] value in self?.musicReactiveHaptics.setMusicBedStrength(value) }
        playbackUIActive = UIApplication.shared.applicationState == .active
        for (name, active) in [(UIApplication.didBecomeActiveNotification, true),
                               (UIApplication.willResignActiveNotification, false),
                               (UIApplication.didEnterBackgroundNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if active {
                        if let self {
                            self.musicReactiveHaptics.foregroundDidResume(audioPlaying: self.hapticsPlaybackConfirmed)
                        }
                        self?.modelAlignmentJobs.didBecomeActive()
                        if #available(iOS 16.2, *) { MusicLiveStatus.shared.foreground() }
                    }
                    else {
                        self?.musicReactiveHaptics.cancelForegroundManualResume()
                        if name == UIApplication.didEnterBackgroundNotification {
                            // A temporary app-switcher transition is inactive,
                            // not a background stop while rendered PCM stays fresh.
                            self?.musicReactiveHaptics.suspendMusicBed()
                            self?.modelAlignmentJobs.didEnterBackground()
                        }
                    }
                    self?.setPlaybackUIActive(active)
                }
            }
        }
        #endif

        lyricsSettingsObservation = SettingsManager.shared.$verbatimLyrics
            .removeDuplicates().dropFirst().sink { [weak self] enabled in
                guard let self else { return }
                // This switch changes presentation and lead time, not
                // the authored source timeline. @Published delivers before
                // the setting is stored, so use its incoming value explicitly.
                self.updateLyricsCursor(at: self.livePlaybackTime, wordByWord: enabled)
                self.refreshLyricLineEvidence(enabled: enabled)
                self.lyricsCursor.seekRevision &+= 1
            }

        NowPlayingManager.shared.attach(to: self)
        restoreState()
        // Restoring a paused session does not call startPlaying. Its lyrics
        // still need to load before the player is opened for the first time.
        Task { await loadCurrentLyricsIfNeeded() }
    }

    /// Set while the user drags the seek bar so the time observer doesn't fight the thumb.
    var isScrubbing = false {
        didSet { if isScrubbing != oldValue { updateMusicReactiveHaptics() } }
    }
    var systemNowPlayingRate: Double { Double(engine.rate) }

    #if os(iOS)
    private var wasPlayingBeforeInterruption = false
    private var sessionMixesWithOthers = SettingsManager.shared.mixWithOtherApps
    private var mixSettingObservation: AnyCancellable?

    /// The long-form policy and `mixWithOthers` cannot be combined.
    private func setSessionCategory(mixing: Bool) throws {
        try AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .default,
            policy: mixing ? .default : .longFormAudio,
            options: mixing ? .mixWithOthers : [])
    }

    private func applyMixSetting() {
        let mixing = SettingsManager.shared.mixWithOtherApps
        guard mixing != sessionMixesWithOthers else { return }
        // Changing the policy can reroute the output: stop the hardware first
        // and let the resume reactivate the session and restart the engine.
        let resumes = engine.state == .playing
        if resumes { engine.pause() }
        do {
            try setSessionCategory(mixing: mixing)
            sessionMixesWithOthers = mixing
        } catch {
            // Keep the previous behavior, and the switch in step with it.
            SettingsManager.shared.mixWithOtherApps = sessionMixesWithOthers
            ToastCenter.shared.show("无法切换播放方式，请稍后重试")
        }
        guard resumes else { return }
        engine.play()
        isPlaying = engine.state == .playing || engine.state == .loading
        NowPlayingManager.shared.updateElapsed(progress, rate: systemNowPlayingRate)
    }

    private func handleAudioInterruption(_ note: Notification) {
        guard let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            musicReactiveHaptics.setInterrupted(true)
            wasPlayingBeforeInterruption = isPlaying && pendingMiniTransportPlayback != false
            let miniWasInFlight = engine.hasPendingMiniTransport
            cancelMiniTransportIntent()
            if isPlaying || miniWasInFlight {
                // Freeze decoding too, so resume can restart the hardware after
                // the system releases our audio session.
                engine.pause()
                isPlaying = false
                NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                persistState()
            }
        case .ended:
            musicReactiveHaptics.setInterrupted(false)
            let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            guard shouldResume else { return }
            if strictManualCacheRows != nil, let track = currentTrack {
                startPlaying(track, resumeAt: livePlaybackTime, followsPlatformOrder: false)
                return
            }
            engine.play()
            isPlaying = engine.state == .playing || engine.state == .loading
            NowPlayingManager.shared.updateElapsed(progress, rate: systemNowPlayingRate)
        @unknown default:
            break
        }
    }
    #endif

    private var recommendationRequest: (id: UUID, task: Task<Void, Never>)?

    // MARK: - Entry points

    /// A whole-queue policy: while non-nil, no queue entry may open an online
    /// source (even an entry no longer in the snapshot). Do not serialize this
    /// as a normal restorable/syncable queue, which would lose the policy.
    private var strictManualCacheRows: [Int: ManualLocalCacheRow]?

    /// Read-only identity check for the local alignment menu. A provider ID
    /// alone cannot distinguish a saved file from a different cached copy.
    func isCurrentExplicitLocalCache(_ row: ManualLocalCacheRow) -> Bool {
        guard currentTrack.map(MusicAlignmentTrackKey.init) == MusicAlignmentTrackKey(row.track),
              let active = strictManualCacheRows?[row.track.id] else { return false }
        return active.matchesAlignmentRecording(row)
    }

    func playExplicitLocalCaches(_ entries: [ManualLocalCacheRow], startAt row: ManualLocalCacheRow) {
        guard entries.contains(row) else { return }
        var rows = Dictionary(entries.map { ($0.track.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows[row.track.id] = row
        var seen: Set<Int> = []
        let tracks = entries.filter { seen.insert($0.track.id).inserted }.compactMap { rows[$0.track.id]?.track }
        replaceQueue(tracks: tracks, source: .none, startAt: row.track, context: nil, strictCacheRows: rows)
    }

    /// - Parameter context: the place these tracks came from. Supplying it
    ///   lists that place in the Dock menu's recently played section; callers
    ///   playing an ad-hoc selection (search results, a single track) omit it.
    func play(tracks: [Track], source: PlaySource, startAt track: Track? = nil,
              context: PlayContext? = nil) {
        replaceQueue(tracks: tracks, source: source, startAt: track, context: context, strictCacheRows: nil)
    }

    private func replaceQueue(tracks: [Track], source: PlaySource, startAt track: Track?,
                              context: PlayContext?, strictCacheRows: [Int: ManualLocalCacheRow]?) {
        guard !tracks.isEmpty, tracks.allSatisfy(LocalMusicLibrary.isLocal), strictCacheRows == nil else { return }
        strictManualCacheRows = strictCacheRows
        if strictCacheRows == nil {
            tracks.filter { !LocalMusicLibrary.isLocal($0) }.forEach { PlatformMusicAPI.shared.restore($0) }
        }
        if let context { recordRecent(context) }
        isFMMode = false
        queue = tracks
        if source == .daily {
            let provider = track?.provider ?? tracks[0].provider
            self.source = .recommendationSource(.daily, provider: provider, fallback: source)
        } else {
            self.source = source
        }
        playNextList.removeAll()
        let startTrack = track ?? tracks[0]
        if shuffleEnabled {
            reshuffle(keeping: startTrack)
            currentIndex = 0
        } else {
            currentIndex = tracks.firstIndex(where: { $0.id == startTrack.id }) ?? 0
        }
        startPlaying(activeQueue[currentIndex])
        qishuiContinuation.reset()
    }

    func playQishuiScene(_ scene: QishuiListeningScene) {
        guard pendingQishuiScene != scene else { return }
        pause()
        let outgoing = currentTrack
        let played = QishuiPlayedMedia(track: outgoing, position: progress)
        let state = QishuiMusicAPI.shared.feedState(.scene(scene))
        pendingQishuiScene = scene
        isLoadingQishuiFeed = true
        qishuiContinuation.load(state, excluding: [outgoing].compactMap { $0 },
                                played: [played].compactMap { $0 }) { [weak self] result in
            guard let self else { return }
            self.pendingQishuiScene = nil
            self.isLoadingQishuiFeed = false
            switch result {
            case .success(let batch):
                guard !batch.tracks.isEmpty else {
                    ToastCenter.shared.show(HapticL10n.string( "此场景暂无推荐歌曲"))
                    return
                }
                self.play(tracks: batch.tracks, source: .qishuiFeed(batch.state, playlistID: nil))
            case .failure(let error):
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func cancelQishuiFeedLoad() {
        qishuiContinuation.cancel()
        pendingQishuiScene = nil
        isLoadingQishuiFeed = false
    }

    /// Songs play from the highest-ranked platform in account management that
    /// has them. Continuous recommendations, offline playback and downloaded
    /// songs keep their own platform.
    private func prefersRankedPlatform(for track: Track) -> Bool {
        !isFMMode && source.qishuiFeed == nil && networkState.connected
            && !DownloadManager.shared.isDownloaded(trackID: track.id)
    }

    /// Plays the ranked platform's version in place of the song, before any of it was heard.
    private func adoptRankedVersion(_ version: Track, replacing track: Track) {
        func replace(_ queued: Track) -> Track { queued.id == track.id ? version : queued }
        queue = queue.map(replace)
        shuffledQueue = shuffledQueue.map(replace)
        // Still the same step through the queue: keep how it was reached.
        let failures = consecutiveFailures
        pendingAutoAdvance = currentWasAdvanced
        startPlaying(version, followsPlatformOrder: false)
        consecutiveFailures = failures
    }

    /// Swaps the current song for its version on another platform: same place in
    /// the queue, same position in the song.
    func continueCurrent(as track: Track) {
        guard strictManualCacheRows == nil else {
            ToastCenter.shared.show(HapticL10n.string( "缓存播放不会切换到在线音源"))
            return
        }
        guard let current = currentTrack, current.id != track.id else { return }
        // Every order of the queue must keep listing the same songs.
        func replace(_ queued: Track) -> Track { queued.id == current.id ? track : queued }
        let position = track.duration > 0 ? min(progress, max(0, track.duration - 1)) : progress
        queue = queue.map(replace)
        shuffledQueue = shuffledQueue.map(replace)
        startPlaying(track, resumeAt: position, followsPlatformOrder: false)
    }

    func playTrack(_ track: Track) {
        if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
            startPlaying(track)
        } else {
            play(tracks: [track], source: .none)
        }
    }

    /// Insert a track right after the current one.
    func addToPlayNext(_ track: Track, playNow: Bool = false) {
        if let strictManualCacheRows, strictManualCacheRows[track.id] == nil {
            if playNow { play(tracks: [track], source: .none) }
            else { ToastCenter.shared.show(HapticL10n.string( "当前缓存队列只播放已验证的本地缓存")) }
            return
        }
        playNextList.append(track)
        if playNow || currentTrack == nil {
            advanceToNext(userInitiated: true)
        } else {
            if #available(iOS 16.2, *), MusicLiveStatus.shared.queued() {
                // The system card replaces the in-app toast.
            } else {
                ToastCenter.shared.show(HapticL10n.string( "已添加到下一首播放"))
            }
        }
    }

    let miniTransportIntentChanged = PassthroughSubject<Void, Never>()
    private(set) var pendingMiniTransportPlayback: Bool? {
        didSet {
            if pendingMiniTransportPlayback != oldValue { miniTransportIntentChanged.send(()) }
        }
    }
    private var miniTransportTask: Task<Void, Never>?

    /// Only the mini-player glyph follows this intent immediately. Media
    /// controls, lyrics and reporting keep the real playback state.
    var miniTransportIsPlaying: Bool { pendingMiniTransportPlayback ?? isPlaying }

    func requestMiniTransportToggle() {
        guard let trackID = currentTrack?.id else { return }
        let currentIntent = isPlaying || isLoadingQishuiFeed || fmLoadID != nil
        let wanted = !(pendingMiniTransportPlayback ?? currentIntent)
        let wasInFlight = engine.hasPendingMiniTransport
        cancelMiniTransportIntent()
        // A hardware command already in flight may still settle. Send its
        // opposite even when the last confirmed playback state matches it.
        guard wanted != currentIntent || wasInFlight else { return }
        pendingMiniTransportPlayback = wanted
        if strictManualCacheRows == nil, !isLoadingQishuiFeed, fmLoadID == nil,
           recommendationRequest == nil, trackResolution == nil,
           pendingSeek == nil, !isScrubbing, (engine.isReady || wasInFlight) {
            let itemID = engine.itemID
            if wanted { musicReactiveHaptics.prepareForegroundManualResume() }
            else { musicReactiveHaptics.cancelForegroundManualResume() }
            if engine.requestMiniTransport(wanted, retargeting: wasInFlight, completion: { [weak self] playing in
                guard let self, self.currentTrack?.id == trackID, self.engine.itemID == itemID,
                      self.pendingMiniTransportPlayback == wanted else { return }
                self.pendingMiniTransportPlayback = nil
                if self.isPlaying != playing { self.isPlaying = playing }
                else { self.updateLyricsCursor(at: self.livePlaybackTime); self.updateMusicReactiveHaptics() }
                if wanted {
                    if playing { self.scrobbleStartIfNeeded() }
                    else { self.musicReactiveHaptics.cancelForegroundManualResume() }
                } else {
                    AudioSpectrum.shared.reset()
                    self.persistState()
                }
                NowPlayingManager.shared.updateElapsed(self.progress, rate: self.systemNowPlayingRate)
            }) { return }
        }
        miniTransportTask = Task { @MainActor [weak self] in
            // Give SwiftUI time to present the press/release and symbol state
            // before setActive / AVAudioEngine.start can block the main actor.
            do { try await Task.sleep(for: .milliseconds(34)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            guard self.currentTrack?.id == trackID else {
                self.cancelMiniTransportIntent()
                return
            }
            self.setTransportPlayback(wanted, reconcileInFlight: wasInFlight)
        }
    }

    private func cancelMiniTransportIntent() {
        miniTransportTask?.cancel()
        miniTransportTask = nil
        engine.cancelMiniTransport()
        pendingMiniTransportPlayback = nil
    }

    /// Explicit play/pause commands take priority over unpublished mini-player
    /// taps. Do not implement them as toggles against an optimistic UI flag.
    func setTransportPlayback(_ wanted: Bool, reconcileInFlight: Bool = false) {
        let wasInFlight = engine.hasPendingMiniTransport || reconcileInFlight
        cancelMiniTransportIntent()
        if wanted {
            if !isPlaying { togglePlayPause() }
            else if wasInFlight { engine.play(); updateMusicReactiveHaptics() }
        } else if isPlaying || wasInFlight || isLoadingQishuiFeed || fmLoadID != nil || recommendationRequest != nil {
            pause()
        }
    }

    func togglePlayPause() {
        cancelMiniTransportIntent()
        if isLoadingQishuiFeed || fmLoadID != nil || recommendationRequest != nil {
            pause()
            return
        }
        guard let track = currentTrack else { return }
        if !isPlaying, qishuiFeedDrained, source.qishuiFeed?.hasMore == true {
            advanceToNext(userInitiated: true)
            return
        }
        if isPlaying {
            pause()
            return
        } else if strictManualCacheRows != nil {
            // Renew the exact lease on resume; a cache clear/account switch
            // while paused must not replay an invalidated rendition.
            startPlaying(track, resumeAt: livePlaybackTime, followsPlatformOrder: false, isManualHapticResume: true)
            return
        } else if !engine.hasCurrentItem {
            zzTrace("toggle restart resumeAt=\(progress)")
            // Restored session: re-resolve the source.
            startPlaying(track, resumeAt: progress, followsPlatformOrder: false, isManualHapticResume: true)
            return
        } else {
            musicReactiveHaptics.prepareForegroundManualResume()
            engine.play()
            zzTrace("toggle engine.play state=\(engine.state) t=\(String(describing: engine.currentPlaybackTime)) progress=\(progress)")
            isPlaying = engine.state == .playing || engine.state == .loading
            if isPlaying { scrobbleStartIfNeeded() }
            else { musicReactiveHaptics.cancelForegroundManualResume() }
        }
        NowPlayingManager.shared.updateElapsed(progress, rate: systemNowPlayingRate)
    }

    func pause() {
        musicReactiveHaptics.cancelForegroundManualResume()
        cancelRecommendationRequest()
        cancelMiniTransportIntent()
        fmLoadID = nil
        cancelQishuiFeedLoad()
        if let resolution = trackResolution, resolution.generation == resolveGeneration {
            resolveGeneration += 1
            resolution.task.cancel()
            trackResolution = nil
            clearEngine()
            releaseCurrentPlaybackResources()
        }
        engine.pause()
        isPlaying = false
        AudioSpectrum.shared.reset()
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        persistState()
    }

    func next() {
        advanceToNext(userInitiated: true, explicitNext: true)
    }

    func previous() {
        guard let idx = PlaybackAdvancePlan.previousIndex(
            queueCount: activeQueue.count, currentIndex: currentIndex,
            isFM: isFMMode, repeatMode: repeatMode) else { return }
        currentIndex = idx
        startPlaying(activeQueue[idx])
    }

    /// Recomputes the current lyric line, publishing only on a change.
    /// Uses the same media-time basis as karaoke word highlighting.
    private func updateLyricsCursor(at seconds: TimeInterval, wordByWord: Bool? = nil) {
        let wordTimed = (wordByWord ?? SettingsManager.shared.verbatimLyrics) && authoredLyricsHaveWordTiming
        // Model rows use the same onset as the glyph overlay. Applying new
        // lyric timing should not register a seek or move the audio clock.
        lyricsCursor.synchronize(lyrics: lyrics, revision: lyricsRevision, at: seconds, playing: isPlaying && !isBuffering && pendingSeek == nil,
            rate: Double(engine.rate), duration: duration, advanceTime: wordTimed ? 0 : 0.2, timeOffset: lyricsTimeOffset,
            focusRevision: modelLyricFocusRevision, verifiedFocus: verifiedLyricFocus,
            preserveFocusDuringVerifiedReadback: true)
    }

    /// After a user adjustment (progress, lyrics timing/source, audio quality),
    /// wait until the engine is actually rendering again, then re-anchor the
    /// lyrics to its media time. A few follow-up checks catch a stream that
    /// settles late; they only redraw when the lyric clock has drifted.
    private func scheduleLyricsResync() {
        lyricsResync?.cancel()
        lyricsResync = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < deadline {
                guard !Task.isCancelled, let self else { return }
                if self.pendingSeek == nil, !self.isBuffering, !self.isScrubbing,
                   self.engine.currentPlaybackTime != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            for (index, delay) in [0, 400, 1200, 3000].enumerated() {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard !Task.isCancelled, let self else { return }
                self.resyncLyricsToPlayback(force: index == 0)
            }
        }
    }

    private func resyncLyricsToPlayback(force: Bool) {
        guard !isScrubbing, pendingSeek == nil, !isBuffering,
              let seconds = engine.currentPlaybackTime, seconds.isFinite else { return }
        let drift = abs(lyricsCursor.playbackTime - lyricsTimeOffset - seconds)
        progress = seconds
        updateLyricsCursor(at: seconds)
        if force || drift > 0.12 {
            zzTrace("lyricsResync t=\(seconds) drift=\(drift) force=\(force)")
            lyricsCursor.seekRevision &+= 1
            NowPlayingManager.shared.updateElapsed(seconds, rate: Double(engine.rate))
        }
    }

    func seek(to seconds: TimeInterval, completion: (@MainActor () -> Void)? = nil) {
        guard seconds.isFinite else { return }
        if engine.hasPendingMiniTransport, let wanted = pendingMiniTransportPlayback {
            setTransportPlayback(wanted)
        }
        scheduleLyricsResync()
        cancelQishuiFeedLoad()
        qishuiFeedDrained = false
        cloudHistoryReporter.discontinuity()
        localHistory.discontinuity()
        kugouReporter.willSeek(position: engine.currentPlaybackTime ?? progress)
        let target = min(max(0, seconds), duration > 0 ? duration : max(0, seconds))
        if target <= 0.05 { loadSavedModelAlignment(replayFromStart: true) }
        zzTrace("seek target=\(target) item=\(engine.itemID != nil) state=\(engine.state) progress=\(progress)")
        lyricsCursor.markUpcomingExplicitSeek()
        progress = target
        guard let itemID = engine.itemID else {
            updateLyricsCursor(at: target)
            lyricsCursor.seekRevision &+= 1
            persistState()
            completion?()
            return
        }
        seekCompletion?()
        pendingSeek = (target, itemID)
        updateMusicReactiveHaptics()
        seekCompletion = completion
        engine.seek(to: target)
        updateLyricsCursor(at: target)
        lyricsCursor.seekRevision &+= 1
        NowPlayingManager.shared.updateElapsed(target, rate: 0)
        persistState()
    }

    /// Resolve first while the old stream keeps playing. Only swap after a
    /// usable URL arrives; the queue, lyrics and current play/pause state stay put.
    func switchAudioQuality(to quality: AudioQuality?, alwaysHighest: Bool) async {
        await switchStream(to: quality, alwaysHighest: alwaysHighest, choice: nil)
    }

    /// Plays the current song from one source the user picked, without
    /// touching the quality preference.
    func switchSource(to choice: PlaybackSourceChoice) async {
        await switchStream(to: nil, alwaysHighest: true, choice: choice)
    }

    private func switchStream(to quality: AudioQuality?, alwaysHighest: Bool, choice: PlaybackSourceChoice?) async {
        guard !isSwitchingAudioQuality else { return }
        guard strictManualCacheRows == nil else {
            ToastCenter.shared.show(HapticL10n.string( "缓存播放保留文件原音质，不切换音源"))
            return
        }
        let settings = SettingsManager.shared
        if choice == nil {
            settings.alwaysHighestAudioQuality = alwaysHighest
            if let quality { settings.audioQuality = quality }
        }
        guard let track = currentTrack else { return }
        if LocalMusicLibrary.isLocal(track) {
            if choice != nil { ToastCenter.shared.show(HapticL10n.string( "本地歌曲不能切换音源")) }
            return
        }
        guard networkState.connected else {
            ToastCenter.shared.show(choice == nil ? HapticL10n.string( "音质偏好已保存，联网播放时生效") : HapticL10n.string( "联网后才能切换音源"))
            return
        }
        guard engine.hasCurrentItem, !isBuffering else {
            ToastCenter.shared.show(choice == nil ? HapticL10n.string( "音质偏好已保存，下次载入时生效") : HapticL10n.string( "请先播放这首歌，再切换音源"))
            return
        }
        let generation = resolveGeneration
        let scope = offlineAccountScope
        isSwitchingAudioQuality = true
        defer { isSwitchingAudioQuality = false }
        do {
            let url: URL
            let served: String?
            var qishuiOption: AudioQualityOption?
            var bitrate: Int?
            var durationMS: Int?
            var trial = false
            var external: ResolvedAudioSource?
            if case .custom(let pin)? = choice {
                let resolved: ResolvedAudioSource
                do {
                    resolved = try await CustomUnblockSource.resolve(track: track, pin: pin)
                } catch is CancellationError {
                    return
                } catch {
                    guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
                    ToastCenter.shared.show(HapticL10n.string( "该音源暂时无法播放：\(PlaybackFailure.describe(error))"))
                    return
                }
                guard !Task.isCancelled, generation == resolveGeneration,
                      currentTrack?.id == track.id, scope == offlineAccountScope else { return }
                url = resolved.url
                served = resolved.quality?.rawValue
                external = resolved
            } else if choice == nil, let sourceID = currentUnblockSourceID {
                // A gray track switches tiers on the source that is serving it.
                let resolution = await UnblockResolver.resolve(
                    track, quality: settings.preferredPlaybackQuality,
                    excluding: Set(AudioSourceID.allCases).subtracting([sourceID]))
                guard !Task.isCancelled, generation == resolveGeneration,
                      currentTrack?.id == track.id, scope == offlineAccountScope else { return }
                guard let resolved = resolution.source else {
                    ToastCenter.shared.show("当前音源暂不支持此音质，继续原音质播放")
                    return
                }
                url = resolved.url
                served = resolved.quality?.rawValue
                external = resolved
            } else {
                let result: SongURLData?
                if case .official(let level)? = choice {
                    result = try await NeteaseAPI.songURL(ids: [track.id], level: level.rawValue).first
                } else if alwaysHighest {
                    result = try await NeteaseAPI.preferredSongURL(id: track.id,
                        quality: settings.preferredPlaybackQuality, alwaysHighest: true)
                } else {
                    result = try await NeteaseAPI.songURL(ids: [track.id], level: settings.audioQuality.rawValue).first
                }
                guard !Task.isCancelled, generation == resolveGeneration,
                      currentTrack?.id == track.id, scope == offlineAccountScope else { return }
                guard let data = result, let address = data.url,
                      let platformURL = track.playbackURL(address) else {
                    ToastCenter.shared.show("当前歌曲或账号暂不支持此音质，继续原音质播放")
                    return
                }
                guard data.freeTrialInfo == nil || isTrial else {
                    ToastCenter.shared.show("此音质仅可试听，继续原音质完整播放")
                    return
                }
                url = platformURL
                served = data.resolvedAudioQuality?.rawValue ?? data.level
                qishuiOption = track.platformSong?.source == .qishui ? data.qishuiQualityOption : nil
                bitrate = data.br > 0 ? data.br / 1000 : nil
                durationMS = data.time
                trial = data.freeTrialInfo != nil
            }
            let actual = served.flatMap(AudioQuality.init(rawValue:))
            if choice == nil || external == nil, let served, served == servedQuality,
               external?.id == currentUnblockSourceID, trial == isTrial {
                if choice != nil { pinnedSource = nil; return }
                if let actual, !alwaysHighest, actual != quality {
                    ToastCenter.shared.show("当前可播放音质为\(actual.displayName)")
                }
                return
            }
            let position = livePlaybackTime
            let previousURL = engine.sourceURL
            let previousQuality = servedQuality
            let previousQishuiQualityOption = servedQishuiQualityOption
            let previousBitrate = reportingBitrate
            let previousDuration = duration
            let previousTrial = isTrial
            let previousUnblock = unblockSource
            let previousExternalTitle = externalQualityTitle
            let previousExternalBitrate = externalBitrate
            let previousSourceID = currentUnblockSourceID
            // Hold a file lease until the replacement succeeds, so a cache trim
            // cannot remove the rollback file while the new stream is buffering.
            let previousCacheLease = audioCacheLease
            let previousOfflineLease = offlinePlaybackLease
            audioCacheLease = nil
            offlinePlaybackLease = nil
            var transferredPreviousLeases = false
            defer {
                isReplacingQualityStream = false
                if !transferredPreviousLeases {
                    if let previousCacheLease {
                        releaseAudioCacheLease(previousCacheLease.id, library: previousCacheLease.library)
                    }
                    if let previousOfflineLease {
                        Task { try? await OfflineStore.shared.release(previousOfflineLease) }
                    }
                }
            }
            isReplacingQualityStream = true
            progress = position
            servedQuality = served
            servedQishuiQualityOption = qishuiOption
            reportingBitrate = bitrate
            isTrial = trial
            unblockSource = external?.displayName
            externalQualityTitle = external?.title
            externalBitrate = external?.bitrate
            if let external { reportingBitrate = external.bitrate.map { $0 / 1000 } }
            currentUnblockSourceID = external?.id
            AudioSpectrum.shared.beginPreparing()
            let loaded = await loadResolvedURL(track, url: url, durationMS: durationMS,
                generation: generation, resumeAt: position)
            guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
            if case .loaded = loaded {
                scheduleLyricsResync()
                persistState()
                if case .custom(let pin)? = choice {
                    pinnedSource = PinnedPlaybackSource(trackID: track.id, pin: pin)
                } else {
                    pinnedSource = nil
                }
                if choice != nil { ToastCenter.shared.show(PlaybackSourceChoice.switchedMessage(external: external, served: actual)) }
                if let actual, !alwaysHighest, actual != quality {
                    ToastCenter.shared.show("当前可播放音质为\(actual.displayName)")
                }
            } else if let previousURL {
                servedQuality = previousQuality
                servedQishuiQualityOption = previousQishuiQualityOption
                reportingBitrate = previousBitrate
                duration = previousDuration
                NowPlayingManager.shared.updateMetadata(for: track, duration: duration)
                isTrial = previousTrial
                unblockSource = previousUnblock
                externalQualityTitle = previousExternalTitle
                externalBitrate = previousExternalBitrate
                currentUnblockSourceID = previousSourceID
                transferredPreviousLeases = true
                let restored = await installResolvedAsset(AVURLAsset(url: previousURL), for: track,
                    generation: generation, durationMS: nil,
                    remoteURL: previousURL.isFileURL ? nil : previousURL,
                    cacheLease: previousCacheLease?.id, cacheLibrary: previousCacheLease?.library ?? .shared,
                    offlineLease: previousOfflineLease,
                    resumeAt: position)
                guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
                if case .loaded = restored {
                    scheduleLyricsResync()
                    ToastCenter.shared.show("音质切换失败，已恢复原音源")
                } else {
                    ToastCenter.shared.show("音质切换失败，请重试播放")
                }
            }
        } catch is CancellationError { return }
        catch {
            guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
            ToastCenter.shared.show("音质切换失败，继续原音质播放")
        }
    }

    private func finishSeek() {
        guard let pendingSeek, engine.itemID == pendingSeek.itemID else { return }
        self.pendingSeek = nil
        clearTimingProof()
        publishLyricHighlightRows(afterSeek: true)
        musicReactiveHaptics.setLyricMarks(applyingModelTimings(to: calibratedLyricMarks ?? musicHapticLyricMarks), offset: lyricsTimeOffset,
            instrumental: musicHapticsUsesInstrumentalAudio)
        updateMusicReactiveHaptics()
        progress = livePlaybackTime
        zzTrace("finishSeek progress=\(progress)")
        updateLyricsCursor(at: progress)
        lyricsCursor.seekRevision &+= 1
        NowPlayingManager.shared.updateElapsed(progress, rate: Double(engine.rate))
        let completion = seekCompletion
        seekCompletion = nil
        completion?()
        persistState()
    }

    private var hapticsPlaybackConfirmed: Bool {
        isPlaying && engine.state == .playing && !isBuffering && pendingSeek == nil && !isScrubbing
    }

    private func updateMusicReactiveHaptics() {
        let audioPlaying = hapticsPlaybackConfirmed
        musicReactiveHaptics.setPlaying(audioPlaying)
        #if os(iOS)
        musicReactiveHaptics.recoverAfterOutputRouteIfPlaying(audioPlaying)
        #endif
    }

    private func clearEngine() {
        invalidateSingingCache(checkingNextRecording: true)
        NowPlayingManager.shared.updateNativeRecordingISRC(nil)
        resetModelAlignment()
        lyricCalibrationRecording = nil
        lyricDisplayRecordingGeneration = nil
        cancelLyricLineEvidence()
        lyricLineEvidence = [:]
        let calibrationLease = lyricCalibrationCacheLease
        let calibrationWorkerTail = lyricCalibrationWorkerTail
        lyricCalibrationCacheLease = nil
        lyricCalibrationWorkerTail = nil
        if lyricCalibrationJob != nil || calibratedLyricMarks != nil {
            refreshLyricCalibration()
            musicReactiveHaptics.setLyricMarks(musicHapticLyricMarks, offset: lyricsTimeOffset,
                instrumental: musicHapticsUsesInstrumentalAudio)
        }
        if let calibrationLease {
            Task {
                // An analyzer cancelled when switching songs can still be
                // unwinding its reads. Do not evict its leased cache file early.
                _ = await calibrationWorkerTail?.value
                try? await AudioCache.shared.release(calibrationLease)
            }
        }
        musicReactiveHaptics.detach()
        engineInstallationID = UUID()
        engine.onStateChanged = nil
        engine.onSeekCompleted = nil
        engine.onEnded = nil
        engine.onFailure = nil
        pendingSeek = nil
        let completion = seekCompletion
        seekCompletion = nil
        engine.clear()
        engine.httpDataSink = nil
        isBuffering = false
        completion?()
    }

    /// Reanchor from the engine before showing lyrics after system overlays or
    /// background suspension; a projected clock may span missed engine events.
    func refreshPlaybackPresentation() {
        samplePlaybackClock()
        updateLyricsCursor(at: livePlaybackTime)
        NowPlayingManager.shared.updateElapsed(livePlaybackTime, rate: systemNowPlayingRate)
    }

    private var playbackUIActive = false
    private var foregroundGlyphRelease: Task<Void, Never>?
    private var visibleLyricsOwners: Set<UUID> = []
    private var shouldSampleLyrics: Bool { playbackUIActive && !visibleLyricsOwners.isEmpty }

    private func setPlaybackUIActive(_ active: Bool) {
        guard playbackUIActive != active else { return }
        playbackUIActive = active
        foregroundGlyphRelease?.cancel()
        foregroundGlyphRelease = nil
        if active {
            if shouldSampleLyrics { updateLyricsCursor(at: livePlaybackTime) }
            // Let the retained background frame appear first. The lyric
            // column releases its scroll after the old row has redrawn.
            foregroundGlyphRelease = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(34)) } catch { return }
                guard let self, self.playbackUIActive, !Task.isCancelled else { return }
                self.lyricsCursor.releaseVisualTime()
            }
        } else {
            lyricsCursor.holdVisualTime()
        }
        refreshClockSampling()
    }

    func setNowPlayingLyricsVisible(_ visible: Bool, owner: UUID) {
        let previous = shouldSampleLyrics
        if visible { visibleLyricsOwners.insert(owner) }
        else { visibleLyricsOwners.remove(owner) }
        guard shouldSampleLyrics != previous else { return }
        if shouldSampleLyrics { updateLyricsCursor(at: livePlaybackTime) }
        refreshClockSampling()
    }

    private func refreshClockSampling() {
        clockSampling?.cancel()
        clockSampling = nil
        guard isPlaying || isBuffering else { return }
        let interval: Duration = isBuffering ? .milliseconds(225)
            : shouldSampleLyrics ? .milliseconds(33)
            : playbackUIActive ? .milliseconds(150) : .milliseconds(350)
        clockSampling = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.samplePlaybackClock()
            }
        }
    }

    private func samplePlaybackClock() {
        guard !isScrubbing, pendingSeek == nil,
              let seconds = engine.currentPlaybackTime, seconds.isFinite else { return }
        samplePlaybackReporting(position: seconds, advancing: isPlaying && engine.state == .playing && !isBuffering)
        if shouldSampleLyrics { updateLyricsCursor(at: seconds) }
        if let actualDuration = engine.playbackDuration(referenceDuration: currentTrack?.duration ?? duration), abs(actualDuration - duration) > 0.1 {
            duration = actualDuration
            if let track = currentTrack { NowPlayingManager.shared.updateMetadata(for: track, duration: duration) }
        }
        if abs(seconds - progress) > 0.45 {
            progress = seconds
            NowPlayingManager.shared.updateElapsed(seconds, rate: Double(engine.rate))
        }
        if isPlaying, lastPlaybackCheckpoint.duration(to: .now) >= .seconds(20) { persistState() }
    }

    func toggleShuffle() {
        guard !isFMMode else { return }
        shuffleEnabled.toggle()
        guard let current = currentTrack else { return }
        if shuffleEnabled {
            reshuffle(keeping: current)
            currentIndex = 0
        } else {
            currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? 0
        }
    }

    func cycleRepeatMode() {
        guard !isFMMode else { return }
        repeatMode = repeatMode.next
    }

    /// Jump to a track in the upcoming list (queue panel click).
    func jumpTo(_ track: Track) {
        if let nextIdx = playNextList.firstIndex(where: { $0.id == track.id }) {
            playNextList.removeSubrange(0...nextIdx)
            startPlaying(track)
            return
        }
        if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
            startPlaying(track)
        }
    }

    func removeFromUpcoming(_ track: Track) {
        if let idx = playNextList.firstIndex(where: { $0.id == track.id }) {
            playNextList.remove(at: idx)
            return
        }
        if let idx = queue.firstIndex(where: { $0.id == track.id }), idx != currentIndex || shuffleEnabled {
            queue.remove(at: idx)
        }
        if let idx = shuffledQueue.firstIndex(where: { $0.id == track.id }) {
            shuffledQueue.remove(at: idx)
        }
    }

    /// Queue rows carry their occurrence, so a repeated song selects the row
    /// the listener clicked rather than its first occurrence.
    func jumpToUpcoming(at index: Int, matching trackID: Int) {
        guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
        switch selected.origin {
        case .inserted(let offset):
            playNextList.removeSubrange(0...offset)
        case .queue(let offset):
            if !playNextList.isEmpty { playNextList.removeAll() }
            currentIndex = offset
        case .fm: return
        }
        startPlaying(selected.track)
    }

    /// Removes the row itself: a repeated song leaves the occurrence the
    /// listener chose, not its first one, so the current index stays put.
    func removeUpcoming(at index: Int, matching trackID: Int) {
        guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
        switch selected.origin {
        case .inserted(let offset): playNextList.remove(at: offset)
        case .queue(let offset): removeQueueRow(at: offset, trackID: selected.track.id)
        case .fm: return
        }
    }

    /// Match the displayed snapshot so a drag cannot edit a different row if
    /// playback advances before it is dropped. Index-based movement preserves
    /// separate occurrences of the same song.
    @discardableResult
    func moveUpcoming(from offsets: IndexSet, to destination: Int, matching trackIDs: [Int]) -> Bool {
        guard !isFMMode, upcomingTracks.map(\.id) == trackIDs,
              offsets.allSatisfy({ trackIDs.indices.contains($0) }),
              (0...trackIDs.count).contains(destination),
              let reordered = PlaybackQueuePlan.reorderingUpcoming(
                queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                from: offsets, to: destination
              ) else { return false }
        if shuffleEnabled {
            // Keep the canonical order's membership in sync when priority
            // entries are promoted; only the active shuffled order is edited.
            queue.append(contentsOf: playNextList)
            shuffledQueue = reordered
        } else {
            queue = reordered
        }
        playNextList.removeAll()
        persistState()
        return true
    }

    /// The row sits after the current index in the active order; the other
    /// order drops one copy of the same song so both stay the same length.
    private func removeQueueRow(at offset: Int, trackID: Int) {
        if shuffleEnabled {
            shuffledQueue.remove(at: offset)
            if let idx = queue.firstIndex(where: { $0.id == trackID }) { queue.remove(at: idx) }
        } else {
            queue.remove(at: offset)
            if let idx = shuffledQueue.firstIndex(where: { $0.id == trackID }) { shuffledQueue.remove(at: idx) }
        }
    }

    /// The row at `index` of `upcomingTracks`, if it still shows `trackID`.
    private func upcomingCandidate(at index: Int, matching trackID: Int) -> PlaybackQueueCandidate? {
        let candidates = PlaybackQueuePlan.next(queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                                                fm: [], isFM: false, repeatAll: false, limit: max(0, index + 1))
        guard candidates.indices.contains(index), candidates[index].track.id == trackID else { return nil }
        return candidates[index]
    }

    // MARK: - Personal FM

    /// - Parameter provider: the platform to roam; defaults to the active one.
    func startFM(provider: MusicProvider? = nil, qqScene: QQMusicRecommendationMode? = nil) {
        let context = MusicProviderContext.shared
        let provider = provider ?? context.current
        let switchesProvider = context.fmProvider != provider
        let switchesScene = qqScene?.id != qqFMSceneID || switchesProvider
        guard fmLoadID == nil, !isFMMode || !isPlaying || switchesScene else { return }
        if strictManualCacheRows != nil {
            pause()
            clearEngine()
            releaseCurrentPlaybackResources()
            currentTrack = nil
            strictManualCacheRows = nil
        }
        cancelRecommendationRequest()
        context.fmProvider = provider
        if switchesProvider { fmUpcoming = [] }
        if provider == .qq {
            PlatformMusicAPI.shared.resetQQFM(scene: qqScene)
            // Songs prefetched for another mode must not play in this one.
            if switchesScene { fmUpcoming = [] }
            qqFMSceneID = qqScene?.id
        }
        qishuiContinuation.reset()
        qishuiFeedDrained = false
        recordRecent(.fm)
        isFMMode = true
        shuffleEnabled = false
        repeatMode = .off
        queue = []
        shuffledQueue = []
        playNextList = []
        currentIndex = -1
        source = .none
        Task { await fmAdvance() }
    }

    func fmNext() {
        guard isFMMode else { return }
        Task { await fmAdvance() }
    }

    func fmTrash() {
        guard isFMMode, let track = currentTrack else { return }
        Task {
            await fmAdvance()
            try? await NeteaseAPI.fmTrash(id: track.id)
        }
    }

    private func fmAdvance() async {
        guard isFMMode, fmLoadID == nil else { return }
        if usesOfflineQueue {
            advanceOffline()
            return
        }
        if fmUpcoming.isEmpty {
            pause()
            let requestID = UUID()
            fmLoadID = requestID
            let refill = await PersonalFMRefill.load { self.fmLoadID == requestID }
            if refill == .superseded { return }
            if case .loaded(let tracks) = refill { fmUpcoming = tracks }
            fmLoadID = nil
        }
        guard !fmUpcoming.isEmpty else { return }
        let track = fmUpcoming.removeFirst()
        pendingAutoAdvance = true
        startPlaying(track)
        if fmUpcoming.isEmpty {
            let generation = resolveGeneration
            if let more = try? await NeteaseAPI.personalFM(),
               isFMMode, fmLoadID == nil, generation == resolveGeneration {
                fmUpcoming.append(contentsOf: more)
            }
        }
    }

    // MARK: - Advancing

    private func advanceToNext(userInitiated: Bool, explicitNext: Bool = false) {
        if recommendationRequest != nil { return }
        if case .recommendation(let kind, let provider) = source,
           !isFMMode, !usesOfflineQueue, networkState.connected, !advancingAfterFailure,
           playNextList.isEmpty, !activeQueue.isEmpty, currentIndex == activeQueue.count - 1 {
            loadMoreRecommendations(kind, provider: provider, userInitiated: userInitiated)
            return
        }
        if pendingQishuiScene != nil { cancelQishuiFeedLoad() }
        let step = PlaybackAdvancePlan.next(
            queueCount: activeQueue.count, currentIndex: currentIndex,
            hasPlayNext: !playNextList.isEmpty, isFM: isFMMode,
            offlineHasCandidates: strictManualCacheRows == nil && usesOfflineQueue && !nextCandidates().isEmpty,
            repeatMode: repeatMode, qishuiFeed: source.qishuiFeed,
            isLoadingQishuiFeed: isLoadingQishuiFeed,
            manualSource: explicitNext ? source : nil)
        switch step {
        case .offline:
            pendingAutoAdvance = !userInitiated
            advanceOffline()
        case .personalFM:
            Task { await fmAdvance() }
        case .playNext:
            let track = playNextList.removeFirst()
            pendingAutoAdvance = !userInitiated
            startPlaying(track)
        case .queue(let idx):
            currentIndex = idx
            pendingAutoAdvance = !userInitiated
            startPlaying(activeQueue[idx])
        case .loadMoreQishui(let feed):
            loadMoreQishui(feed, userInitiated: userInitiated)
        case .endOfQueue:
            if userInitiated {
                ToastCenter.shared.show(HapticL10n.string( "已经是最后一首了"))
            } else {
                isPlaying = false
                NowPlayingManager.shared.updateElapsed(progress, rate: 0)
            }
        case .waitForQishui, .idle:
            break
        }
    }

    private func cancelRecommendationRequest() {
        recommendationRequest?.task.cancel()
        recommendationRequest = nil
    }

    private func loadMoreRecommendations(_ kind: PlaySource.RecommendationKind,
                                         provider: MusicProvider, userInitiated: Bool) {
        let current = currentTrack?.id
        let request = UUID()
        let ticket = MusicProviderContext.shared.ticket
        let excluded = Set(queue.map(\.id) + activeQueue.map(\.id) + [current].compactMap { $0 })
        let likedIDs = AggregateMode.shared.likedIDs(of: provider)
        pause()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.recommendationRequest?.id == request { self.recommendationRequest = nil }
            }
            let batch: [Track] = await MusicProviderContext.scope(provider) {
                if kind == .daily {
                    if let daily = try? await NeteaseAPI.dailyRecommendSongs(afresh: true) {
                        let fresh = HomeSongSuggestionSelection.select([daily], excluding: excluded)
                        if !fresh.isEmpty { return fresh }
                    }
                    if provider == .qq, !Task.isCancelled,
                       let suggestions = try? await PlatformMusicAPI.shared.recommendations() {
                        let fresh = HomeSongSuggestionSelection.select([suggestions], excluding: excluded)
                        if !fresh.isEmpty { return fresh }
                    }
                }
                guard !Task.isCancelled, ticket == MusicProviderContext.shared.ticket else { return [] }
                return await HomeSongSuggestionsModel.continuation(likedIDs: likedIDs, excluding: excluded)
            }
            guard !Task.isCancelled, self.recommendationRequest?.id == request,
                  ticket == MusicProviderContext.shared.ticket, self.currentTrack?.id == current,
                  self.source == .recommendation(kind, provider), !self.usesOfflineQueue else { return }
            self.recommendationRequest = nil
            guard !batch.isEmpty else {
                ToastCenter.shared.show(HapticL10n.string( "暂时没有新的推荐歌曲"))
                return
            }
            self.queue.append(contentsOf: batch)
            if self.shuffleEnabled { self.shuffledQueue.append(contentsOf: batch.shuffled()) }
            self.advanceToNext(userInitiated: userInitiated)
        }
        recommendationRequest = (request, task)
    }

    private func loadMoreQishui(_ state: QishuiFeedState, userInitiated: Bool) {
        pause()
        qishuiFeedDrained = true
        isLoadingQishuiFeed = true
        qishuiContinuation.record(currentTrack, position: progress)
        let excluded = PlaybackAdvancePlan.qishuiExclusions(
            queue: queue, playNext: playNextList, current: currentTrack)
        qishuiContinuation.load(state, excluding: excluded) { [weak self] result in
            guard let self else { return }
            self.isLoadingQishuiFeed = false
            let message: String
            switch result {
            case .success(let batch):
                self.source = self.source.withQishuiFeed(batch.state)
                let tracks = batch.tracks
                if !tracks.isEmpty {
                    self.queue.append(contentsOf: tracks)
                    if self.shuffleEnabled { self.shuffledQueue.append(contentsOf: tracks) }
                    self.advanceToNext(userInitiated: userInitiated)
                    return
                }
                message = HapticL10n.string( "汽水暂时没有新的推荐歌曲")
            case .failure(let error):
                message = error.localizedDescription
            }
            self.persistState()
            ToastCenter.shared.show(message)
        }
    }

    private func handleItemEnded() {
        scrobbleIfNeeded(completed: true)

        if sleepTimer.consumeEndOfCurrentTrack() {
            progress = duration
            updateLyricsCursor(at: duration)
            pause()
            clearEngine()
            releaseCurrentPlaybackResources()
            return
        }

        if pendingMiniTransportPlayback == false {
            pause()
            return
        }
        guard isPlaying else { return }

        if repeatMode == .one, !isFMMode {
            if strictManualCacheRows != nil, let track = currentTrack {
                startPlaying(track, followsPlatformOrder: false, isNaturalRepeat: true)
                return
            }
            scrobbled = false
            historySession = nil
            lyricsCursor.markUpcomingNaturalRepeat()
            seek(to: 0)
            engine.play()
            isPlaying = true
            scrobbleStartIfNeeded()
            return
        }
        advanceToNext(userInitiated: false)
    }

    // MARK: - Source resolution

    /// - Parameter followsPlatformOrder: false once the platform is chosen, by
    ///   the user or by the account order, so the song plays as given.
    private func startPlaying(_ track: Track,
                              localLease: OfflinePlaybackLease? = nil, resumeAt: TimeInterval = 0,
                              followsPlatformOrder: Bool = true, isManualHapticResume: Bool = false,
                              isNaturalRepeat: Bool = false) {
        guard LocalMusicLibrary.isLocal(track) else { return }
        let keepRepeatLyrics = isNaturalRepeat && currentTrack?.id == track.id && lyrics != nil
        if isManualHapticResume { musicReactiveHaptics.prepareForegroundManualResume() }
        else { musicReactiveHaptics.cancelForegroundManualResume() }
        cancelRecommendationRequest()
        cancelMiniTransportIntent()
        fmLoadID = nil
        cancelQishuiFeedLoad()
        qishuiFeedDrained = false
        if strictManualCacheRows == nil, !LocalMusicLibrary.isLocal(track) { PlatformMusicAPI.shared.restore(track) }
        offlineScan?.cancel()
        offlineScan = nil
        offlineScanID = UUID()
        offlineIssue = nil
        currentWasAdvanced = pendingAutoAdvance
        pendingAutoAdvance = false
        scrobbleIfNeeded(completed: false)
        clearEngine()
        releaseCurrentPlaybackResources()
        currentTrack = track
        playbackAccountID = AccountStore.shared.profile?.userId
        progress = resumeAt
        duration = track.duration
        reportingBitrate = nil
        servedQishuiQualityOption = nil
        servedQuality = nil
        unblockSource = nil
        currentUnblockSourceID = nil
        attemptedUnblockSources.removeAll()
        playbackFailure = nil
        isTrial = false
        if !keepRepeatLyrics {
            lyrics = nil
            resolvedLyricsSource = nil
            lyricsLoadFailed = false
        }
        scrobbled = false
        historySession = nil
        isPlaying = true
        if keepRepeatLyrics {
            lyricsCursor.markUpcomingNaturalRepeat()
            updateLyricsCursor(at: resumeAt)
            lyricsCursor.seekRevision &+= 1
        } else {
            lyricsCursor.activeIndex = nil
        }
        // Before the URL is even resolved: holds the bars still rather than
        // letting them fall back to the decorative animation for the moment it
        // takes to find out whether this source can be tapped.
        AudioSpectrum.shared.beginPreparing()
        resolveGeneration += 1
        let generation = resolveGeneration
        if advancingAfterFailure {
            advancingAfterFailure = false
        } else {
            consecutiveFailures = 0
        }

        NowPlayingManager.shared.updateMetadata(for: track, duration: track.duration)
        persistState()

        trackResolution?.task.cancel()
        let resolution = Task {
            defer {
                if trackResolution?.generation == generation { trackResolution = nil }
            }
            if strictManualCacheRows != nil {
                await resolveAndLoad(track, generation: generation, localLease: localLease, resumeAt: resumeAt)
                return
            }
            var hasManualCloudMatch = false
            if self.source == .cloud || track.isCloud, !LocalMusicLibrary.isLocal(track),
               let owner = AggregateMode.shared.userID(of: track.provider),
               await ManualLyricsStore.shared.hasSavedMatches() {
                let request = ManualLyricsRequest(track: track, account: owner)
                if let key = await request.storageKey() {
                    hasManualCloudMatch = await ManualLyricsStore.shared.read(key) != nil
                }
                guard !Task.isCancelled, generation == resolveGeneration, currentTrack?.id == track.id else { return }
            }
            if !hasManualCloudMatch, followsPlatformOrder, !LocalMusicLibrary.isLocal(track),
               localLease == nil, resumeAt == 0, prefersRankedPlatform(for: track),
               let preferred = await PlaybackPlatforms.shared.preferredVersion(of: track) {
                guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
                adoptRankedVersion(preferred, replacing: track)
                return
            }
            guard generation == resolveGeneration else { return }
            await resolveAndLoad(track, generation: generation, localLease: localLease, resumeAt: resumeAt)
        }
        trackResolution = (generation, resolution)
        if !keepRepeatLyrics {
            Task { await loadLyrics(for: track, generation: generation) }
        }
        if LocalMusicLibrary.isLocal(track) {
            LocalMusicLibrary.shared.prioritizeAutomaticPairing(for:track)
        }
        if LocalMusicLibrary.isLocal(track), track.album.picUrl == nil {
            Task {
                guard let address = await LocalMusicLibrary.shared.artwork(for: track),
                      generation == resolveGeneration, currentTrack?.id == track.id,
                      currentTrack?.album.picUrl == nil else { return }
                let enriched = track.withArtwork(address)
                currentTrack = enriched
                NowPlayingManager.shared.updateMetadata(for: enriched, duration: duration)
            }
        }
    }

    /// - Parameter skipsLocalCopies: set when the downloaded or cached copy
    ///   just failed to play, so the reload fetches the song again instead
    ///   of the same file.
    private func resolveAndLoad(_ track: Track, generation: Int,
                                localLease: OfflinePlaybackLease? = nil,
                                skipsLocalCopies: Bool = false,
                                resumeAt: TimeInterval = 0) async {
        guard generation == resolveGeneration else { return }
        if let rows = strictManualCacheRows {
            if let localLease { try? await OfflineStore.shared.release(localLease) }
            guard !Task.isCancelled, generation == resolveGeneration else { return }
            guard let row = rows[track.id],
                  let asset = await DownloadManager.shared.acquireExplicitLocalCache(row) else {
                stopUnavailableExplicitCache(track, generation: generation)
                return
            }
            guard !Task.isCancelled, generation == resolveGeneration, strictManualCacheRows?[track.id] == row else {
                await DownloadManager.shared.releaseExplicitLocalCache(asset)
                return
            }
            let result: ResolvedURLLoadResult
            switch asset {
            case .privateCache(let entry, let leaseID):
                guard entry.fileURL.isFileURL else {
                    await DownloadManager.shared.releaseExplicitLocalCache(asset)
                    stopUnavailableExplicitCache(track, generation: generation)
                    return
                }
                servedQuality = row.quality
                result = await installResolvedAsset(AVURLAsset(url: entry.fileURL), for: track,
                    generation: generation, durationMS: nil, cacheLease: leaseID,
                    cacheLibrary: ManualPlaybackCache.library(for: row.scope), resumeAt: resumeAt)
            case .savedFile(let lease):
                guard lease.url.isFileURL else {
                    await DownloadManager.shared.releaseExplicitLocalCache(asset)
                    stopUnavailableExplicitCache(track, generation: generation)
                    return
                }
                result = await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
            }
            if case .failed = result { stopUnavailableExplicitCache(track, generation: generation) }
            return
        }
        if LocalMusicLibrary.isLocal(track) {
            if let localLease { try? await OfflineStore.shared.release(localLease) }
            guard generation == resolveGeneration, !Task.isCancelled else { return }
            guard let url = LocalMusicLibrary.shared.fileURL(for: track), url.isFileURL else {
                stopUnavailableLocalTrack(track, generation: generation, missing: true)
                return
            }
            servedQuality = AudioQualityCheck.localTier(url: url, bitrate: nil, fallback: .standard)?.rawValue
            let result = await loadResolvedURL(track, url: url, durationMS: nil, generation: generation, resumeAt: resumeAt)
            if case .failed = result, isPlaying {
                stopUnavailableLocalTrack(track, generation: generation, missing: false)
            }
            return
        }
        let settings = SettingsManager.shared
        let requestedQuality = settings.preferredPlaybackQuality.rawValue
        let wantsHighest = settings.alwaysHighestAudioQuality
        let cacheEnabled = settings.enableAudioCache && !skipsLocalCopies

        // A valid offline file is the first choice, even for “always highest”.
        // The quality badge still describes the file we actually play.
        if !skipsLocalCopies, let lease = await acquireOfflineLease(for: track, generation: generation,
                                                                    reusing: localLease, anyQuality: true,
                                                                    preferredQuality: requestedQuality) {
            await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
            return
        }
        guard generation == resolveGeneration else { return }

        if cacheEnabled, await loadMatchingPlaybackCache(for: track, quality: requestedQuality, exact: wantsHighest,
                                                           generation: generation, resumeAt: resumeAt) { return }
        guard generation == resolveGeneration else { return }

        // Without a network, the cache is the last place to look.
        if usesOfflineQueue {
            if cacheEnabled, await loadFallbackCache(for: track, generation: generation, resumeAt: resumeAt) { return }
            guard generation == resolveGeneration else { return }
            unavailableOffline(track, generation: generation)
            return
        }

        let account = AccountStore.shared
        let promotionScope = account.provider == track.provider && account.isLoggedIn && !track.isCloud && source != .cloud
            ? account.offlineScope : nil
        let accountRevision = account.sessionRevision
        let answer = await PlaybackSourceResolver.official(track)
        guard generation == resolveGeneration else { return }
        if wantsHighest, cacheEnabled, track.platformSong?.source != .qishui,
           let actualQuality = answer.data?.resolvedAudioQuality?.rawValue ?? answer.data?.level,
           actualQuality != requestedQuality,
           await loadMatchingPlaybackCache(for: track, quality: actualQuality, exact: true, generation: generation, resumeAt: resumeAt) {
            return
        }
        guard generation == resolveGeneration else { return }
        if answer.isConnectivityFailure {
            // A download covers a request that died on the network. Anything
            // else goes on to the other sources, then the cache.
            if let lease = await acquireOfflineLease(for: track, generation: generation, anyQuality: true) {
                await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
                return
            }
            guard generation == resolveGeneration else { return }
            if usesOfflineQueue {
                if cacheEnabled, await loadFallbackCache(for: track, generation: generation, resumeAt: resumeAt) { return }
                guard generation == resolveGeneration else { return }
                unavailableOffline(track, generation: generation)
                return
            }
        }

        // The same chain for every platform: its own stream, then imported
        // sources and the other platforms, then the cache or a preview.
        guard let resolution = await openResolvedSource(track, official: answer, generation: generation, resumeAt: resumeAt) else { return }
        guard let url = resolution.url else {
            if cacheEnabled, await loadFallbackCache(
                for: track,
                generation: generation,
                resumeAt: resumeAt
            ) {
                return
            }
            guard generation == resolveGeneration else { return }
            handleUnplayable(track)
            return
        }
        let data = resolution.data
        PlaybackDiagnosticLog.shared.add(.receivedAddress, data == nil ? 0 : 1)

        servedQuality = data?.resolvedAudioQuality?.rawValue ?? data?.level
        servedQishuiQualityOption = track.platformSong?.source == .qishui ? data?.qishuiQualityOption : nil
        reportingBitrate = data.flatMap { $0.br > 0 ? $0.br / 1000 : nil }
        if data?.freeTrialInfo != nil {
            isTrial = true
            ToastCenter.shared.show(HapticL10n.string( "VIP 歌曲，当前为试听片段"))
        }
        let authorizedScope = data != nil && !isTrial && account.sessionRevision == accountRevision
            && account.provider == track.provider && account.isLoggedIn && account.offlineScope == promotionScope
            ? promotionScope : nil
        _ = await loadResolvedURL(track, url: url, durationMS: data?.time, generation: generation,
                                  resumeAt: resumeAt, promotionAccountScope: authorizedScope)
    }

    private func loadMatchingPlaybackCache(for track: Track, quality: String, exact: Bool, generation: Int,
                                            resumeAt: TimeInterval) async -> Bool {
        do {
            guard let cached = try await AudioCache.shared.entry(for: track.id, requestedQuality: quality,
                requiresServedQuality: exact || (track.provider == .netease && !usesOfflineQueue)) else { return false }
            guard generation == resolveGeneration else { return true }
            let lease = await AudioCache.shared.retain(cached)
            guard generation == resolveGeneration else {
                releaseAudioCacheLease(lease)
                return true
            }
            servedQuality = AudioQualityCheck.localLevel(url: cached.fileURL, reported: cached.metadata.servedQuality)
            if case .unblock(let source) = cached.metadata.source {
                unblockSource = source
                externalQualityTitle = cachedQualityTitle(cached, track: track)
            }
            _ = await installResolvedAsset(AVURLAsset(url: cached.fileURL), for: track, generation: generation,
                                           durationMS: nil, cacheLease: lease, resumeAt: resumeAt)
            return true
        } catch {
            print("Audio cache lookup failed: \(error)")
            return false
        }
    }

    /// Resolves the track and opens replacement streams one after another until
    /// one plays. Returns nil when that happened (or the track was replaced),
    /// otherwise what is left: the platform's own stream, or nothing.
    private func openResolvedSource(
        _ track: Track,
        official: PlaybackSourceResolver.Official,
        generation: Int,
        requiresActivePlayback: Bool = false,
        resumeAt: TimeInterval = 0
    ) async -> PlaybackSourceResolver.Resolution? {
        while true {
            guard generation == resolveGeneration, !requiresActivePlayback || isPlaying else { return nil }
            let resolution = await PlaybackSourceResolver.resolve(track, official: official, excluding: attemptedUnblockSources)
            guard generation == resolveGeneration, !requiresActivePlayback || isPlaying else { return nil }
            attemptedUnblockSources.formUnion(resolution.attemptedSources)
            noteFailure(resolution.failure)
            guard let unblocked = resolution.unblock else { return resolution }

            currentUnblockSourceID = unblocked.id
            unblockSource = unblocked.displayName
            externalQualityTitle = unblocked.title
            externalBitrate = unblocked.bitrate
            reportingBitrate = unblocked.bitrate.map { $0 / 1000 }
            servedQishuiQualityOption = nil
            servedQuality = unblocked.quality?.rawValue
            isTrial = false
            openingUnblockGeneration = generation
            let result = await loadResolvedURL(track, url: unblocked.url, durationMS: nil,
                                               generation: generation, resumeAt: resumeAt)
            if openingUnblockGeneration == generation { openingUnblockGeneration = nil }
            guard case .failed = result else { return nil }
            noteFailure(source: unblocked.id, reason: engine.error.map(PlaybackFailure.describe)
                        ?? HapticL10n.string( "音频无法播放"))
            currentUnblockSourceID = nil
            unblockSource = nil
            externalQualityTitle = nil
            externalBitrate = nil
            reportingBitrate = nil
            servedQuality = nil
            clearEngine()
            releaseCurrentPlaybackResources()
            AudioSpectrum.shared.beginPreparing()
        }
    }

    /// Keeps the first answer of each source: a later pass excludes the ones already tried.
    private func noteFailure(_ failure: PlaybackFailure) {
        guard let previous = playbackFailure else { playbackFailure = failure; return }
        var merged = PlaybackFailure(platform: previous.platform, official: failure.official ?? previous.official,
                                     sources: previous.sources)
        for item in failure.sources where !merged.sources.contains(where: { $0.source == item.source }) {
            merged.sources.append(item)
        }
        playbackFailure = merged
    }

    private func noteFailure(source: AudioSourceID, reason: String) {
        guard var failure = playbackFailure else { return }
        failure.sources.removeAll { $0.source == source }
        failure.sources.append(.init(source: source, reason: reason))
        playbackFailure = failure
    }

    private func handleUnplayable(_ track: Track) {
        consecutiveFailures += 1
        let failure = playbackFailure ?? PlaybackFailure(
            platform: PlaybackSourceResolver.platformName(track), official: HapticL10n.string( "没有返回播放地址"))
        ToastCenter.shared.show(failure.message(for: track))
        guard isPlaying else {
            clearEngine()
            releaseCurrentPlaybackResources()
            return
        }
        if consecutiveFailures < 5 {
            advancingAfterFailure = true
            advanceToNext(userInitiated: false)
        } else {
            isPlaying = false
        }
    }

    private func loadResolvedURL(
        _ track: Track,
        url: URL,
        durationMS: Int?,
        generation: Int,
        resumeAt: TimeInterval = 0,
        promotionAccountScope: String? = nil
    ) async -> ResolvedURLLoadResult {
        // Skip a CDN host that just failed to connect (see NeteaseCDNHost).
        let remote = url.isFileURL ? url : NeteaseCDNHost.preferred(for: url)

        return await installResolvedAsset(
            AVURLAsset(url: remote), for: track, generation: generation,
            durationMS: durationMS, remoteURL: remote.isFileURL ? nil : remote, resumeAt: resumeAt,
            promotionAccountScope: promotionAccountScope
        )
    }

    private func loadFallbackCache(
        for track: Track,
        generation: Int,
        resumeAt: TimeInterval = 0
    ) async -> Bool {
        do {
            guard let cached = try await AudioCache.shared.fallbackEntry(for: track.id) else { return false }
            guard generation == resolveGeneration else { return true }
            let lease = await AudioCache.shared.retain(cached)
            guard generation == resolveGeneration else {
                releaseAudioCacheLease(lease)
                return true
            }
            servedQuality = AudioQualityCheck.localLevel(url: cached.fileURL, reported: cached.metadata.servedQuality)
            servedQishuiQualityOption = nil
            if case .unblock(let source) = cached.metadata.source {
                unblockSource = source
                externalQualityTitle = cachedQualityTitle(cached, track: track)
            }
            _ = await installResolvedAsset(
                AVURLAsset(url: cached.fileURL),
                for: track,
                generation: generation,
                durationMS: nil,
                cacheLease: lease,
                resumeAt: resumeAt
            )
            return true
        } catch {
            print("Audio cache fallback lookup failed: \(error)")
            return false
        }
    }

    /// The bitrate the source reported when the file was cached; only older
    /// entries without one fall back to measuring the file.
    private func cachedQualityTitle(_ cached: AudioCacheEntry, track: Track) -> String? {
        servedQuality.flatMap(AudioQuality.init(rawValue:)).map { quality in
            if let bitrate = cached.metadata.servedBitrate {
                return AudioQualityOption.unifiedTitle(quality: quality, bitrate: Double(bitrate))
            }
            return AudioQualityOption.unifiedLocal(url: cached.fileURL, quality: quality, duration: track.duration).title
        }
    }

    private func installResolvedAsset(
        _ asset: AVURLAsset,
        for track: Track,
        generation: Int,
        durationMS: Int?,
        remoteURL: URL? = nil,
        cacheLease: UUID? = nil,
        cacheLibrary: AudioCache = .shared,
        offlineLease: OfflinePlaybackLease? = nil,
        resumeAt: TimeInterval = 0,
        promotionAccountScope: String? = nil
    ) async -> ResolvedURLLoadResult {
        guard generation == resolveGeneration else {
            if let cacheLease { releaseAudioCacheLease(cacheLease, library: cacheLibrary) }
            if let offlineLease { Task { try? await OfflineStore.shared.release(offlineLease) } }
            return .superseded
        }
        clearEngine()
        releaseCurrentPlaybackResources()
        audioCacheLease = cacheLease.map { CachePlaybackLease(id: $0, library: cacheLibrary) }
        offlinePlaybackLease = offlineLease
        let installationID = engineInstallationID
        let sourceID = currentUnblockSourceID
        if let remoteURL, SettingsManager.shared.enableAudioCache, !isTrial {
            let writer = await StreamingAudioCacheWriter.make(
                url: remoteURL, track: track,
                requestedQuality: SettingsManager.shared.alwaysHighestAudioQuality
                    ? (servedQuality ?? SettingsManager.shared.preferredPlaybackQuality.rawValue)
                    : SettingsManager.shared.preferredPlaybackQuality.rawValue,
                servedQuality: servedQuality,
                source: unblockSource.map(AudioCacheSource.unblock) ?? .netease,
                servedBitrate: unblockSource == nil ? nil : externalBitrate,
                promotionAccountScope: promotionAccountScope,
                acceptCompleted: { [weak self] entry, lease in
                    // The callback owns bytes from this exact stream/session,
                    // never a cache lookup by song ID that could return another rendition.
                    guard let self, self.resolveGeneration == generation,
                          self.engineInstallationID == installationID,
                          !self.isTrial, entry.fileURL.isFileURL,
                          self.lyricCalibrationCacheLease == nil else { return false }
                    self.lyricCalibrationCacheLease = lease
                    self.lyricCalibrationRecording = entry.fileURL
                    self.lyricDisplayRecordingGeneration = generation
                    self.loadSavedModelAlignment()
                    self.refreshSingingStems()
                    return true
                })
            guard generation == resolveGeneration, installationID == engineInstallationID else {
                writer?.cancel()
                return .superseded
            }
            streamCache = writer
            engine.httpDataSink = writer.map { writer in { chunk in writer.receive(chunk) } }
        }
        let spectrumSink = AudioSpectrum.shared.makeStreamingSink()
        let musicHapticsSink = musicReactiveHaptics.makeSampleSink { [weak self] in
            guard let self, self.engineInstallationID == installationID,
                  self.engine.state == .playing, self.pendingSeek == nil,
                  let media = self.engine.currentPlaybackTime else { return nil }
            return .init(time: media, rate: Double(self.engine.rate))
        }
        engine.sampleSink = { buffer, when in
            spectrumSink(buffer)
            musicHapticsSink(buffer, when)
        }
        engine.onStateChanged = { [weak self] in
            guard let self, generation == self.resolveGeneration, installationID == self.engineInstallationID else { return }
            let buffering = self.engine.state == .loading
            if self.isBuffering != buffering {
                // didSet already sends the real lyric/haptic/playback update.
                self.isBuffering = buffering
            } else {
                // A ready->paused transition still changes the engine gate,
                // but must not publish an unchanged buffering value.
                self.updateLyricsCursor(at: self.livePlaybackTime)
                self.samplePlaybackReporting()
                self.updateMusicReactiveHaptics()
            }
            NowPlayingManager.shared.updateElapsed(self.livePlaybackTime, rate: Double(self.engine.rate))
        }
        engine.onSeekCompleted = { [weak self] in
            guard let self, installationID == self.engineInstallationID else { return }
            self.finishSeek()
        }
        engine.onEnded = { [weak self] in
            guard let self, generation == self.resolveGeneration, installationID == self.engineInstallationID else { return }
            self.musicReactiveHaptics.setPlaying(false)
            self.progress = self.engine.currentPlaybackTime ?? self.duration
            self.handleItemEnded()
        }
        engine.onFailure = { [weak self] error in
            PlaybackDiagnosticLog.shared.add(.engineError, (error as NSError).code)
            // Leave the delegate stack before replacing/discarding its player.
            Task { @MainActor in
                guard let self, generation == self.resolveGeneration, installationID == self.engineInstallationID else { return }
                // A quality replacement owns its rollback. It must not trigger
                // the ordinary failure path that may advance to another song.
                guard !self.isReplacingQualityStream, self.openingUnblockGeneration != generation else { return }
                if let sourceID {
                    self.handleUnblockItemFailure(track: track, generation: generation, sourceID: sourceID, error: error)
                } else {
                    self.handleItemFailure(track: track, generation: generation, remoteURL: remoteURL,
                                           durationMS: durationMS, error: error)
                }
            }
        }
        if let durationMS, durationMS > 0 {
            duration = TimeInterval(durationMS) / 1000
            let displayTrack = currentTrack.flatMap { $0.id == track.id && $0.provider == track.provider ? $0 : nil } ?? track
            NowPlayingManager.shared.updateMetadata(for: displayTrack, duration: duration)
        }
        let length = durationMS.map { TimeInterval($0) / 1000 } ?? duration
        let initialPosition = max(0, length > 0.1 ? min(resumeAt, length - 0.1) : resumeAt)
        zzTrace("install start=\(initialPosition) resumeAt=\(resumeAt) file=\(asset.url.isFileURL) ext=\(asset.url.pathExtension)")
        let extendedBuffer = !asset.url.isFileURL
            && ["lossless", "hires", "jyeffect", "sky", "jymaster"].contains(servedQuality ?? "")
        PlaybackDiagnosticLog.shared.add(.openingDeck, asset.url.isFileURL ? 1 : 0)
        let loaded = await engine.load(asset.url, identifier: track.id, startAt: initialPosition,
                                       autoplay: isPlaying, bufferDuration: extendedBuffer ? 16 : 8)
        guard generation == resolveGeneration, installationID == engineInstallationID else { return .superseded }
        if loaded {
            PlaybackDiagnosticLog.shared.add(.playbackReady)
            itemBecameReady(generation: generation)
            if #available(iOS 18, *), !isTrial, sourceID == nil, unblockSource == nil {
                if let code = track.recordingISRC {
                    NowPlayingManager.shared.updateNativeRecordingISRC(code)
                } else if asset.url.isFileURL {
                    Task { @MainActor [weak self] in
                        let items = (try? await asset.loadMetadata(for: .id3Metadata)) ?? []
                        for item in items where item.identifier == .id3MetadataInternationalStandardRecordingCode {
                            let raw = try? await item.load(.stringValue)
                            guard let self, generation == self.resolveGeneration,
                                  installationID == self.engineInstallationID,
                                  !self.isTrial, self.unblockSource == nil else { return }
                            if let code = RecordingISRC.validated(raw) {
                                NowPlayingManager.shared.updateNativeRecordingISRC(code)
                                return
                            }
                        }
                    }
                }
            }
            if asset.url.isFileURL && !isTrial {
                lyricCalibrationRecording = asset.url
                lyricDisplayRecordingGeneration = generation
                loadSavedModelAlignment()
                refreshSingingStems()
            }
            if !asset.url.isFileURL { refreshSingingStems() }
            if track.platformSong?.source == .qishui, asset.url.isFileURL,
               let option = AudioQualityOption.qishuiLocal(url: asset.url, level: servedQuality, duration: duration) {
                servedQishuiQualityOption = option
            }
            progress = livePlaybackTime
            updateLyricsCursor(at: progress)
            lyricsCursor.seekRevision &+= 1
            if isPlaying { scrobbleStartIfNeeded() }
            zzTrace("install loaded t=\(String(describing: engine.currentPlaybackTime)) progress=\(progress)")
        }
        return loaded ? .loaded : .failed
    }

    private func handleUnblockItemFailure(
        track: Track,
        generation: Int,
        sourceID: AudioSourceID,
        error: Error
    ) {
        guard generation == resolveGeneration,
              currentTrack?.id == track.id,
              currentUnblockSourceID == sourceID
        else { return }

        noteFailure(source: sourceID, reason: PlaybackFailure.describe(error))
        let resumeAt = progress > 1 ? progress : 0
        currentUnblockSourceID = nil
        unblockSource = nil
        clearEngine()
        releaseCurrentPlaybackResources()
        AudioSpectrum.shared.beginPreparing()

        guard isPlaying else {
            return
        }
        openAnotherSource(track, generation: generation, reason: nil, requiresActivePlayback: true, resumeAt: resumeAt)
    }

    /// The stream that was playing is beyond saving: try every source not yet
    /// tried, or say why nothing plays.
    private func openAnotherSource(_ track: Track, generation: Int, reason: Error?,
                                   requiresActivePlayback: Bool, resumeAt: TimeInterval) {
        Task {
            if let reason, ConnectivityFailure.matches(reason),
               let lease = await acquireOfflineLease(for: track, generation: generation, anyQuality: true) {
                await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
                return
            }
            guard generation == resolveGeneration else { return }
            let official = PlaybackSourceResolver.Official(error: reason)
            guard let rest = await openResolvedSource(track, official: official, generation: generation,
                                                      requiresActivePlayback: requiresActivePlayback,
                                                      resumeAt: resumeAt) else { return }
            guard generation == resolveGeneration, rest.url == nil else { return }
            handleUnplayable(track)
        }
    }

    /// The song is playing for real: the failure streak is over.
    private func itemBecameReady(generation: Int) {
        guard generation == resolveGeneration else { return }
        consecutiveFailures = 0
    }

    /// A NetEase stream or a cached file failed. The song gets one reload,
    /// resuming where it stopped: on the CDN twin when the host could not be
    /// reached (the caching loader already swaps hosts itself, so this covers
    /// streams that bypass it), otherwise from a freshly resolved URL, since a
    /// signature may have expired, the network changed, or the local file
    /// was bad. With no network at all, or when the reload fails for lack of
    /// one, a downloaded copy takes over; any other second failure goes to the
    /// third-party sources, then skips.
    private func stopUnavailableLocalTrack(_ track: Track, generation: Int, missing: Bool) {
        guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
        clearEngine()
        releaseCurrentPlaybackResources()
        isPlaying = false
        isBuffering = false
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        persistState()
        ToastCenter.shared.show(missing
            ? HapticL10n.string( "本地歌曲已移动或删除，请重新扫描音乐文件夹")
            : HapticL10n.string( "无法播放此本地文件，请检查文件格式或文件是否完整"))
    }

    private func stopUnavailableExplicitCache(_ track: Track, generation: Int) {
        guard !Task.isCancelled, generation == resolveGeneration,
              strictManualCacheRows != nil, currentTrack?.id == track.id,
              isPlaying || isBuffering || engine.hasCurrentItem else { return }
        clearEngine()
        releaseCurrentPlaybackResources()
        isPlaying = false
        isBuffering = false
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        persistState()
        ToastCenter.shared.show(HapticL10n.string( "此歌曲的本地文件已失效或当前账号不可用，未切换到在线播放"))
    }

    private func handleItemFailure(
        track: Track,
        generation: Int,
        remoteURL: URL?,
        durationMS: Int?,
        error: Error?
    ) {
        guard generation == resolveGeneration,
              currentTrack?.id == track.id,
              currentUnblockSourceID == nil
        else { return }

        if strictManualCacheRows != nil {
            stopUnavailableExplicitCache(track, generation: generation)
            return
        }
        if LocalMusicLibrary.isLocal(track) {
            stopUnavailableLocalTrack(track, generation: generation, missing: false)
            return
        }
        clearEngine()
        releaseCurrentPlaybackResources()
        let connectivity = error.map(ConnectivityFailure.matches) ?? false

        guard itemRetryGeneration != generation else {
            if connectivity, usesOfflineQueue {
                handleConnectivityItemFailure(track: track, generation: generation)
                return
            }
            openAnotherSource(track, generation: generation, reason: error, requiresActivePlayback: false,
                              resumeAt: progress > 1 ? progress : 0)
            return
        }
        itemRetryGeneration = generation
        // The reload must not be handed the address that just failed.
        if track.platformSong?.source == .qq { QQMusicAPI.shared.discardPlaybackAddresses() }
        let twin = remoteURL.flatMap { url in
            error.flatMap { NeteaseCDNHost.failover(from: url, after: $0) }
        }
        // No network at all: the downloaded copy is the only way on.
        if twin == nil, connectivity, usesOfflineQueue {
            handleConnectivityItemFailure(track: track, generation: generation)
            return
        }
        AudioSpectrum.shared.beginPreparing()
        let resumeAt = progress > 1 ? progress : 0
        zzTrace("itemFailure resumeAt=\(resumeAt) error=\(String(describing: error))")
        Task {
            if let twin {
                _ = await loadResolvedURL(track, url: twin, durationMS: durationMS, generation: generation, resumeAt: resumeAt)
            } else {
                await resolveAndLoad(track, generation: generation, skipsLocalCopies: remoteURL == nil, resumeAt: resumeAt)
            }
        }
    }

    private func releaseAudioCacheLease(_ leaseID: UUID, library: AudioCache = .shared) {
        Task {
            do {
                try await library.release(leaseID)
            } catch {
                print("Audio cache could not release its playback lease: \(error)")
            }
        }
    }

    private func releaseCurrentPlaybackResources() {
        let cacheLease = audioCacheLease
        audioCacheLease = nil
        streamCache?.cancel()
        streamCache = nil
        if let cacheLease {
            releaseAudioCacheLease(cacheLease.id, library: cacheLease.library)
        }
        releaseOfflineLease()
    }

    private func displayLyrics(_ response: LyricResponse) {
        lyrics = LyricsParser.parse(response, track: currentTrack)
    }

    func selectLyricsSource(_ source: LyricsSource) async {
        guard let track = currentTrack else { return }
        lyricsLoad?.task.cancel()
        lyricsLoad = nil
        source.save(for: track.id)
        await loadLyrics(for: track, generation: resolveGeneration, userInitiated: true, ignoreManualMatch: true)
        scheduleLyricsResync()
    }

    func reloadManualLyrics(for request: ManualLyricsRequest) async {
        guard currentTrack?.id == request.track.id, request.stillBelongsToAccount,
              request.track.localRelativePath != nil || source == .cloud || request.track.isCloud else { return }
        lyricsLoad?.task.cancel()
        lyricsLoad = nil
        await loadLyrics(for: request.track, generation: resolveGeneration, userInitiated: true)
        scheduleLyricsResync()
    }

    /// A late automatic result is only a fallback for the currently
    /// playing recording. It never replaces existing/manual lyrics or artwork.
    func reloadAutomaticLocalMetadata(for track:Track,lyricsReady:Bool,artworkReady:Bool) async {
        let generation=resolveGeneration
        guard LocalMusicLibrary.isLocal(track),currentTrack?.id == track.id else {return}
        if artworkReady, currentTrack?.album.picUrl == nil,
           let address=await LocalMusicLibrary.shared.artwork(for:track),
           generation==resolveGeneration,currentTrack?.id==track.id,currentTrack?.album.picUrl==nil,
           let playing=currentTrack {
            let enriched=playing.withArtwork(address)
            currentTrack=enriched
            NowPlayingManager.shared.updateMetadata(for:enriched,duration:duration)
        }
        if lyricsReady,lyrics==nil,generation==resolveGeneration,currentTrack?.id==track.id {
            if let pending=lyricsLoad {await pending.task.value}
            guard lyrics==nil,generation==resolveGeneration,currentTrack?.id==track.id else{return}
            await loadLyrics(for:track,generation:generation)
            if generation==resolveGeneration,currentTrack?.id==track.id {scheduleLyricsResync()}
        }
    }

    func loadCurrentLyricsIfNeeded() async {
        guard lyrics == nil, let track = currentTrack else { return }
        await loadLyrics(for: track, generation: resolveGeneration)
    }

    private func loadLyrics(for track: Track, generation: Int, userInitiated: Bool = false, ignoreManualMatch: Bool = false) async {
        guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
        if let pending = lyricsLoad, pending.trackID == track.id, pending.generation == generation {
            await pending.task.value
            return
        }
        lyricsLoad?.task.cancel()
        lyricsLoadFailed = false
        // Owned by the player, so closing the lyric view does not cancel a
        // useful request. Startup and presentation share this same task.
        let requestID = UUID()
        lyricsRequestID = requestID
        let source = LyricsSource.saved(for: track.id)
        if lyrics == nil { lyricsSource = source }
        lyricsSourceLoading = true
        let task = Task { await fetchLyrics(for: track, generation: generation, source: source, requestID: requestID, userInitiated: userInitiated, ignoreManualMatch: ignoreManualMatch) }
        lyricsLoad = (track.id, generation, requestID, task)
        await task.value
        if lyricsLoad?.requestID == requestID {
            lyricsLoad = nil
        }
    }

    private func fetchLyrics(for track: Track, generation: Int, source: LyricsSource, requestID: UUID, userInitiated: Bool, ignoreManualMatch: Bool) async {
        defer { if lyricsRequestID == requestID { lyricsSourceLoading = false } }
        do {
            if let cacheRows = strictManualCacheRows {
                // Read the scoped, original response, not the portable LRC
                // projection: the latter cannot retain YRC word timestamps.
                let row = cacheRows[track.id]
                let selection: LyricsSelection?
                if let row { selection = await DownloadManager.shared.localLyrics(for: row) }
                else { selection = nil }
                guard !Task.isCancelled, lyricsRequestID == requestID, generation == resolveGeneration,
                      currentTrack?.id == track.id, strictManualCacheRows != nil,
                      strictManualCacheRows?[track.id] == row else { return }
                if let selection, source == .automatic || selection.source == source {
                    let parsed = LyricsParser.parse(selection.response, track: track)
                    if !parsed.isEmpty || parsed.isInstrumental {
                        lyrics = parsed
                        lyricsSource = source
                        resolvedLyricsSource = selection.source == .automatic ? nil : selection.source
                        updateLyricsCursor(at: livePlaybackTime)
                        return
                    }
                }
                lyricsLoadFailed = lyrics == nil
                if userInitiated {
                    let keepPrevious = !(lyrics?.isEmpty ?? true)
                    if keepPrevious { lyricsSource.save(for: track.id) }
                    ToastCenter.shared.show(keepPrevious
                        ? HapticL10n.string( "本地没有此来源的歌词，已保留当前歌词")
                        : HapticL10n.string( "此来源没有已保存的本地歌词"))
                }
                return // A strict local queue never fetches lyrics online.
            }
            let isLocalTrack = LocalMusicLibrary.isLocal(track)
            let cloudAccount = !isLocalTrack && (self.source == .cloud || track.isCloud)
                ? AggregateMode.shared.userID(of: track.provider) : nil
            let isDownloadedTrack = !isLocalTrack && cloudAccount == nil && !track.isCloud
                && DownloadManager.shared.isDownloaded(trackID: track.id)
            let localKey = isLocalTrack ? await ManualLyricsRequest(track: track, account: nil).storageKey() : nil
            let deviceKey = localKey ?? (isDownloadedTrack ? DeviceLyricsFolder.downloadKey(for: track) : nil)
            func stillCurrent() -> Bool {
                !Task.isCancelled && lyricsRequestID == requestID && generation == resolveGeneration && currentTrack?.id == track.id
            }
            func showDeviceLyrics(_ selection: LyricsSelection) -> Bool {
                guard stillCurrent() else { return false }
                let parsed = LyricsParser.parse(selection.response, track: track)
                guard !parsed.isEmpty || parsed.isInstrumental else { return false }
                lyrics = parsed
                lyricsSource = source
                resolvedLyricsSource = selection.source == .automatic ? nil : selection.source
                updateLyricsCursor(at: livePlaybackTime)
                return true
            }
            if !ignoreManualMatch && (isLocalTrack || cloudAccount != nil) {
                let request = ManualLyricsRequest(track: track, account: cloudAccount)
                let key = isLocalTrack ? localKey : await request.storageKey()
                let saved: LyricsSelection?
                let cover: URL?
                if let key {
                    if isLocalTrack, let existing = await DeviceLyricsFolder.shared.read(key, manual: true) {
                        saved = existing
                    } else {
                        saved = await ManualLyricsStore.shared.read(key)
                        if isLocalTrack, let saved, stillCurrent() {
                            try? await DeviceLyricsFolder.shared.save(saved, key: key, manual: true)
                        }
                    }
                    cover = await ManualLyricsStore.shared.artwork(key)
                } else {
                    saved = nil
                    cover = nil
                }
                guard !Task.isCancelled, lyricsRequestID == requestID, generation == resolveGeneration,
                      currentTrack?.id == track.id else { return }
                if request.stillBelongsToAccount, let cover, let playing = currentTrack,
                   playing.album.picUrl != cover.absoluteString {
                    let enriched = playing.withArtwork(cover.absoluteString)
                    currentTrack = enriched
                    NowPlayingManager.shared.updateMetadata(for: enriched, duration: duration)
                }
                if let saved, request.stillBelongsToAccount {
                    displayLyrics(saved.response)
                    lyricsSource = source
                    resolvedLyricsSource = saved.source
                    updateLyricsCursor(at: livePlaybackTime)
                    return
                }
            }
            if !isLocalTrack, !ignoreManualMatch, (source == .automatic || usesOfflineQueue), let deviceKey,
               let cached = await DeviceLyricsFolder.shared.read(deviceKey),
               showDeviceLyrics(cached) { return }
            guard stillCurrent() else { return }
            // Explicit user-selected source may replace a manual/local lyric
            // only after a strict match succeeds. Ordinary playback and
            // background scanning keep the existing manual/embedded priority.
            if isLocalTrack, userInitiated, ignoreManualMatch, source != .automatic {
                guard !usesOfflineQueue, LyricsSource.localChoices.contains(source) else { throw AlternativeLyricsAPI.Failure.noMatch }
                let selection = try await AlternativeLyricsAPI.resolve(track:track,source:source)
                guard stillCurrent() else { return }
                guard showDeviceLyrics(selection) else { throw AlternativeLyricsAPI.Failure.noMatch }
                if let deviceKey {
                    // Save the explicit lyric selection without replacing artwork
                    // or changing source audio/model results.
                    try await ManualLyricsStore.shared.save(selection,key:deviceKey)
                    try await DeviceLyricsFolder.shared.save(selection,key:deviceKey,manual:true)
                }
                return
            }
            if isLocalTrack {
                let response = await LocalMusicLibrary.shared.lyricsResponse(for: track)
                guard !Task.isCancelled, lyricsRequestID == requestID,
                      generation == resolveGeneration, currentTrack?.id == track.id else { return }
                if let response {
                    let local = LyricsParser.parse(response, track: track)
                    if !local.isEmpty || local.isInstrumental {
                        lyrics = local
                        lyricsSource = source
                        resolvedLyricsSource = nil
                        updateLyricsCursor(at: livePlaybackTime)
                        if !ignoreManualMatch, let deviceKey {
                            try? await DeviceLyricsFolder.shared.save(LyricsSelection(source: .automatic, response: response), key: deviceKey)
                        }
                        return
                    }
                }
            }
            // Local sidecars/embedded tags outrank any automatic metadata
            // cache. The serial library matcher can fill the latter later.
            if isLocalTrack, !ignoreManualMatch, let deviceKey,
               (source == .automatic || usesOfflineQueue),
               let cached = await DeviceLyricsFolder.shared.read(deviceKey),
               showDeviceLyrics(cached) {return}
            guard stillCurrent() else { return }
            lyricsLoadFailed = lyrics == nil
            if userInitiated && lyricsLoadFailed {
                ToastCenter.shared.show("请将同名 LRC 歌词放在音频文件旁")
            }
        } catch {
            guard !Task.isCancelled, lyricsRequestID == requestID,
                  generation == resolveGeneration, currentTrack?.id == track.id else { return }
            lyricsLoadFailed = lyrics == nil
            // Keep the displayed lyrics and their selection if a replacement fails.
            if lyrics != nil { lyricsSource.save(for: track.id) }
            if let message = source.failureToast(for: error, userInitiated: userInitiated, keptLyrics: !(lyrics?.isEmpty ?? true)) {
                ToastCenter.shared.show(message)
            }
        }
    }

    // MARK: - Offline playback

    /// The signed-in account a quality switch started under.
    private var offlineAccountScope: String? { AccountStore.shared.offlineScope }
    private var usesOfflineQueue: Bool { networkState.isKnown && !networkState.connected }

    private func nextCandidates() -> [PlaybackQueueCandidate] {
        PlaybackQueuePlan.next(queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                               fm: fmUpcoming, isFM: isFMMode, repeatAll: repeatMode == .all && source.qishuiFeed == nil)
    }

    /// Everything the prefetch window depends on. `@Published` fires before
    /// the value lands, so the update itself waits for the next turn.
    private func observePrefetchInputs() {
        let player: [AnyPublisher<Void, Never>] = [
            $queue.map { _ in }.eraseToAnyPublisher(), $shuffledQueue.map { _ in }.eraseToAnyPublisher(),
            $shuffleEnabled.map { _ in }.eraseToAnyPublisher(), $playNextList.map { _ in }.eraseToAnyPublisher(),
            $currentIndex.map { _ in }.eraseToAnyPublisher(), $currentTrack.map { _ in }.eraseToAnyPublisher(),
            $fmUpcoming.map { _ in }.eraseToAnyPublisher(), $isFMMode.map { _ in }.eraseToAnyPublisher(),
            $repeatMode.map { _ in }.eraseToAnyPublisher(), $isPlaying.map { _ in }.eraseToAnyPublisher(),
            $isBuffering.map { _ in }.eraseToAnyPublisher(),
        ]
        let environment: [AnyPublisher<Void, Never>] = [
            DownloadManager.shared.$network.map { _ in }.eraseToAnyPublisher(),
            DownloadManager.shared.$jobs.map { _ in }.eraseToAnyPublisher(),
            SettingsManager.shared.$enableAudioCache.map { _ in }.eraseToAnyPublisher(),
            SettingsManager.shared.$audioQuality.map { _ in }.eraseToAnyPublisher(),
            SettingsManager.shared.$alwaysHighestAudioQuality.map { _ in }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(player + environment)
            .sink { [weak self] _ in self?.scheduleUpdatePrefetch() }
            .store(in: &prefetchObservations)
    }

    private func scheduleUpdatePrefetch() {
        guard !prefetchUpdateScheduled else { return }
        prefetchUpdateScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.prefetchUpdateScheduled = false
            self.updatePrefetch()
        }
    }

    private func updatePrefetch() {
        guard strictManualCacheRows == nil, isPlaying, !isBuffering, SettingsManager.shared.enableAudioCache,
              let current = currentTrack, !LocalMusicLibrary.isLocal(current),
              QueuePrefetcher.permits(network: networkState, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        else { cancelQishuiPrefetch(); queuePrefetcher.update(nil); return }
        if current.platformSong?.source == .qishui {
            queuePrefetcher.update(nil)
            guard let next = nextCandidates().first?.track.platformSong?.qishui?.trackID else {
                cancelQishuiPrefetch()
                return
            }
            let quality = SettingsManager.shared.preferredPlaybackQuality
            guard qishuiPrefetch?.trackID != next || qishuiPrefetch?.quality != quality else { return }
            cancelQishuiPrefetch()
            qishuiPrefetch = (next, quality, Task {
                _ = try? await QishuiMusicAPI.shared.playback(trackID: next, quality: quality)
            })
            return
        }
        cancelQishuiPrefetch()
        guard !SettingsManager.shared.alwaysHighestAudioQuality else { queuePrefetcher.update(nil); return }
        let upcoming = PrefetchLimits().window(nextCandidates().map(\.track).filter { !LocalMusicLibrary.isLocal($0) })
        guard !upcoming.isEmpty else { queuePrefetcher.update(nil); return }
        let pending = Set(DownloadManager.shared.pendingJobs.map(\.track.id))
        queuePrefetcher.update(.init(currentTrackID: current.id, tracks: upcoming,
                                     quality: SettingsManager.shared.preferredPlaybackQuality.rawValue,
                                     pendingDownloadTrackIDs: pending))
    }

    private func cancelQishuiPrefetch() {
        qishuiPrefetch?.task.cancel()
        qishuiPrefetch = nil
    }

    /// A downloaded copy of the track. Online it must match the chosen quality
    /// or better; offline, any quality will do.
    private func acquireOfflineLease(for track: Track, generation: Int, reusing lease: OfflinePlaybackLease? = nil,
                                     anyQuality: Bool = false,
                                     preferredQuality: String? = nil) async -> OfflinePlaybackLease? {
        var lease = lease
        if lease == nil {
            lease = try? await OfflineStore.shared.acquire(accountScope: DownloadManager.scope, trackID: track.id,
                preferredQuality: preferredQuality ?? SettingsManager.shared.preferredPlaybackQuality.rawValue,
                allowLowerQuality: anyQuality || !networkState.connected)
        }
        guard let lease else { return nil }
        guard generation == resolveGeneration else {
            try? await OfflineStore.shared.release(lease)
            return nil
        }
        return lease
    }

    @discardableResult
    private func playOfflineFile(_ lease: OfflinePlaybackLease, for track: Track, generation: Int,
                                 resumeAt: TimeInterval = 0) async -> ResolvedURLLoadResult {
        servedQishuiQualityOption = nil
        servedQuality = AudioQualityCheck.localLevel(url: lease.url, reported: lease.descriptor.identity.quality)
        let result = await installResolvedAsset(AVURLAsset(url: lease.url), for: track, generation: generation,
                                                durationMS: Int(lease.descriptor.duration * 1000),
                                                offlineLease: lease, resumeAt: resumeAt)
        // Use the artwork captured with this valid downloaded rendition.
        // Keep a manual/cloud artwork replacement that arrived while it opened.
        guard case .loaded = result,
              !track.isCloud, source != .cloud,
              let saved = await OfflineMetadataStore.shared.track(id: track.id, scope: lease.descriptor.identity.accountScope),
              let address = saved.album.picUrl, let url = URL(string: address),
              await OfflineMetadataStore.shared.artwork(url: url, scope: lease.descriptor.identity.accountScope) != nil,
              generation == resolveGeneration, offlinePlaybackLease?.token == lease.token,
              let playing = currentTrack, playing.id == track.id,
              playing.album.picUrl == track.album.picUrl, playing.album.picUrl != address else { return result }
        let enriched = playing.withArtwork(address)
        currentTrack = enriched
        NowPlayingManager.shared.updateMetadata(for: enriched, duration: duration)
        return result
    }

    /// The stream died for lack of network. A download of the same song picks
    /// up where it stopped; otherwise the song is reported or skipped.
    private func handleConnectivityItemFailure(track: Track, generation: Int) {
        guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
        let position = max(progress, livePlaybackTime)
        resolveGeneration += 1
        let recovery = resolveGeneration
        clearEngine()
        releaseCurrentPlaybackResources()
        Task {
            if let lease = await acquireOfflineLease(for: track, generation: recovery, anyQuality: true) {
                await playOfflineFile(lease, for: track, generation: recovery, resumeAt: position)
                return
            }
            guard recovery == resolveGeneration else { return }
            unavailableOffline(track, generation: recovery, autoAdvance: currentWasAdvanced && position < 0.5)
        }
    }

    private func releaseOfflineLease() {
        guard let lease = offlinePlaybackLease else { return }
        offlinePlaybackLease = nil
        Task { try? await OfflineStore.shared.release(lease) }
    }

    private func unavailableOffline(_ track: Track, generation: Int, autoAdvance: Bool? = nil) {
        guard generation == resolveGeneration else { return }
        if autoAdvance ?? currentWasAdvanced {
            advanceOffline(initialSkipped: 1, excludingFailedCurrent: true)
            return
        }
        clearEngine()
        releaseCurrentPlaybackResources()
        isPlaying = false
        isBuffering = false
        offlineIssue = .init(kind: .missingTrack, trackName: track.name)
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
    }

    func playNextAvailableOffline() {
        offlineIssue = nil
        if strictManualCacheRows != nil { advanceToNext(userInitiated: true); return }
        advanceOffline()
    }

    /// Walks the upcoming list for the first song that is on this device.
    private func advanceOffline(initialSkipped: Int = 0, excludingFailedCurrent: Bool = false) {
        offlineScan?.cancel()
        let requestID = UUID()
        offlineScanID = requestID
        resolveGeneration += 1
        let generation = resolveGeneration
        var candidates = nextCandidates()
        if excludingFailedCurrent { candidates.removeAll { $0.origin == .queue(currentIndex) } }
        clearEngine()
        releaseCurrentPlaybackResources()
        isPlaying = false
        offlineScan = Task { [weak self] in
            guard let self, !Task.isCancelled, self.offlineScanID == requestID else { return }
            // Public local files are not downloads and must not depend on
            // the account store or a functioning download database. Preserve
            // queue order by checking downloaded candidates that precede them.
            let firstLocal = candidates.firstIndex {
                LocalMusicLibrary.isLocal($0.track) && LocalMusicLibrary.shared.fileURL(for: $0.track) != nil
            }
            let downloadedCandidates = candidates.prefix(firstLocal ?? candidates.count).filter {
                !LocalMusicLibrary.isLocal($0.track)
            }
            let downloaded = try? await OfflineQueueSelector.firstAvailable(downloadedCandidates,
                quality: SettingsManager.shared.preferredPlaybackQuality.rawValue, store: .shared,
                isCached: { await self.isCachedForOffline($0) })
            let selected: OfflineQueueSelection?
            if let downloaded {
                selected = .init(candidate: downloaded.candidate, lease: downloaded.lease,
                    skipped: candidates.firstIndex { $0.origin == downloaded.candidate.origin } ?? downloaded.skipped)
            } else if let firstLocal {
                selected = .init(candidate: candidates[firstLocal], lease: nil, skipped: firstLocal)
            } else {
                selected = nil
            }
            guard !Task.isCancelled, self.offlineScanID == requestID, self.resolveGeneration == generation else {
                if let lease = selected?.lease { try? await OfflineStore.shared.release(lease) }
                return
            }
            self.offlineScan = nil
            guard let selected else {
                self.pendingAutoAdvance = false
                self.offlineIssue = .init(kind: .emptyQueue, trackName: nil)
                self.isBuffering = false
                NowPlayingManager.shared.updateElapsed(self.progress, rate: 0)
                return
            }
            // The queue may have been edited while the scan ran.
            guard self.stillHolds(selected.candidate) else {
                if let lease = selected.lease { try? await OfflineStore.shared.release(lease) }
                self.advanceOffline(initialSkipped: initialSkipped, excludingFailedCurrent: excludingFailedCurrent)
                return
            }
            switch selected.candidate.origin {
            case .inserted(let index): self.playNextList.removeSubrange(0...index)
            case .queue(let index):
                if !self.playNextList.isEmpty { self.playNextList.removeAll() }
                self.currentIndex = index
            case .fm(let index): self.fmUpcoming.removeSubrange(0...index)
            }
            let skipped = initialSkipped + selected.skipped
            self.pendingAutoAdvance = true
            self.startPlaying(selected.candidate.track, localLease: selected.lease)
            if skipped > 0 { ToastCenter.shared.show(HapticL10n.string( "已跳过 \(skipped) 首未下载歌曲")) }
        }
    }

    /// Whether the song cache can play the track without the network.
    private func isCachedForOffline(_ trackID: Int) async -> Bool {
        guard SettingsManager.shared.enableAudioCache else { return false }
        return (try? await AudioCache.shared.fallbackEntry(for: trackID)) != nil
    }

    private func stillHolds(_ candidate: PlaybackQueueCandidate) -> Bool {
        switch candidate.origin {
        case .inserted(let index): return playNextList.indices.contains(index) && playNextList[index].id == candidate.track.id
        case .queue(let index): return activeQueue.indices.contains(index) && activeQueue[index].id == candidate.track.id
        case .fm(let index): return fmUpcoming.indices.contains(index) && fmUpcoming[index].id == candidate.track.id
        }
    }

    // MARK: - Scrobble

    private func samplePlaybackReporting() {
        guard !isScrubbing, pendingSeek == nil else { return }
        samplePlaybackReporting(position: engine.currentPlaybackTime ?? progress,
            advancing: isPlaying && !isBuffering && engine.state == .playing)
    }


    private func samplePlaybackReporting(position: TimeInterval, advancing: Bool) {
        kugouReporter.sample(position: position, advancing: advancing)
        cloudHistoryReporter.sample(position: position, advancing: advancing)
        localHistory.sample(position: position, advancing: advancing)
    }

    private func scrobbleStartIfNeeded() {
        guard let track = currentTrack else { return }
        localHistory.begin(track)
        guard strictManualCacheRows == nil, !LocalMusicLibrary.isLocal(track) else { return }
        if !isTrial { cloudHistoryReporter.begin(track) }
        kugouReporter.begin(track: track, position: engine.currentPlaybackTime ?? progress)
        guard historySession == nil else { return }
        let sourceID = source.sourceID > 0 ? source.sourceID : track.album.id
        historySession = historyReporter.start(trackID: track.id, sourceID: sourceID,
            duration: track.duration, quality: servedQuality, fee: track.fee, bitrate: reportingBitrate)
    }

    private func scrobbleIfNeeded(completed: Bool) {
        cloudHistoryReporter.finish()
        localHistory.finish()
        if source.qishuiFeed != nil { qishuiContinuation.record(currentTrack, position: progress) }
        kugouReporter.finish(position: engine.currentPlaybackTime ?? progress, completed: completed)
        guard let session = historySession, !scrobbled else { return }
        scrobbled = true
        historyReporter.finish(session, playbackTime: progress, duration: duration, completed: completed)
    }

    // MARK: - Shuffle helpers

    private func reshuffle(keeping first: Track) {
        var rest = queue
        if let index = rest.firstIndex(where: { $0.id == first.id }) { rest.remove(at: index) }
        rest.shuffle()
        shuffledQueue = [first] + rest
    }

    // MARK: - Persistence

    private static let recentContextsLimit = 6

    private func recordRecent(_ context: PlayContext) {
        recentContexts.removeAll { $0 == context }
        recentContexts.insert(context, at: 0)
        if recentContexts.count > Self.recentContextsLimit {
            recentContexts.removeLast(recentContexts.count - Self.recentContextsLimit)
        }
    }

    /// Reloads a place from the recents list and starts playing it again.
    func play(context: PlayContext) {
        // Personal FM is a stream, not a fixed list — restart it in place.
        guard context.kind != .fm else { return startFM() }
        Task {
            do {
                guard let resolved = try await resolve(context) else { return }
                play(tracks: resolved.tracks, source: resolved.source, context: context)
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    func resolve(_ context: PlayContext) async throws -> (tracks: [Track], source: PlaySource)? {
        try await OfflineContextResolver.resolve(context, offline: usesOfflineQueue) { try await resolveOnline(context) }
    }

    private func resolveOnline(_ context: PlayContext) async throws -> (tracks: [Track], source: PlaySource)? {
        switch context.kind {
        case .fm:
            return nil
        case .album:
            return (try await NeteaseAPI.album(id: context.id).songs, .album(context.id))
        case .artist:
            return (try await NeteaseAPI.artist(id: context.id).hotSongs, .artist(context.id))
        case .daily:
            return (try await NeteaseAPI.dailyRecommendSongs(), .daily)
        case .cloud:
            let songs = try await NeteaseAPI.cloudSongs().data?.compactMap(\.simpleSong) ?? []
            return (songs, .cloud)
        case .recents:
            await LocalPlaybackHistory.shared.load()
            let local = LocalPlaybackHistory.shared.tracks
            if !local.isEmpty { return (local, .none) }
            if MusicProviderContext.shared.current == .qishui {
                return (try await NeteaseAPI.recentSongs().map(\.song), .none)
            }
            guard let uid = AccountStore.shared.profile?.userId else { return nil }
            return (try await NeteaseAPI.playRecords(uid: uid, week: false).map(\.song), .none)
        case .heartbeat:
            // Regenerated from a fresh seed, the same way the Home card does it.
            guard let liked = AccountStore.shared.likedSongsPlaylist,
                  let seed = AccountStore.shared.likedTrackIDs.randomElement() else { return nil }
            let tracks = try await NeteaseAPI.intelligenceList(songID: seed, playlistID: liked.id)
            return (tracks, .playlist(liked.id))
        case .playlist:
            let response = try await NeteaseAPI.playlistDetail(id: context.id)
            if response.playlist.qishuiFeed != nil {
                return (response.playlist.tracks, response.playlist.playSource)
            }
            var tracks = response.playlist.tracks
            // /v6/playlist/detail only carries the first page of tracks.
            let remaining = response.playlist.trackIds.map(\.id).dropFirst(tracks.count)
            for chunk in stride(from: 0, to: remaining.count, by: 500)
                .map({ Array(remaining.dropFirst($0).prefix(500)) }) {
                guard let more = try? await NeteaseAPI.songDetails(ids: chunk) else { break }
                tracks += more.songs
            }
            return (tracks, .playlist(context.id))
        }
    }

    var playbackSession: PlaybackSession? {
        guard strictManualCacheRows == nil, let currentTrack else { return nil }
        return PlaybackSession(accountID: playbackAccountID, queue: queue, orderedQueue: activeQueue,
                               currentIndex: currentIndex, currentTrack: currentTrack, playNext: playNextList,
                               source: source, repeatMode: repeatMode.rawValue, shuffled: shuffleEnabled,
                               automaticOrder: false, isFM: isFMMode, progress: progress)
    }

    func resume(_ session: PlaybackSession) throws {
        let accountID = AccountStore.shared.authenticatedAccountID
        try session.validateAccess(accountID: accountID)
        scrobbleIfNeeded(completed: false)
        pause()
        applyPlaybackSession(session)
        startPlaying(session.currentTrack, resumeAt: session.progress)
    }

    private func applyPlaybackSession(_ session: PlaybackSession) {
        strictManualCacheRows = nil
        // Materialize a Mac AutoMix order on iOS, which has no AutoMix engine.
        queue = session.automaticOrder ? session.orderedQueue : session.queue
        shuffledQueue = session.shuffled ? session.orderedQueue : []
        shuffleEnabled = session.shuffled
        currentIndex = session.currentIndex
        currentTrack = session.currentTrack
        playbackAccountID = session.accountID
        playNextList = session.playNext
        qishuiContinuation.reset()
        qishuiFeedDrained = false
        source = PlatformMusicAPI.shared.restoredPlaySource(session.source)
        if let mode = RepeatMode(rawValue: session.repeatMode) { repeatMode = mode }
        isFMMode = session.isFM
        fmUpcoming = []
        progress = session.progress
        duration = session.currentTrack.duration
        scrobbled = true
    }

    func checkpointPlayback() { samplePlaybackReporting(); persistState() }

    func finishPlaybackReporting() async {
        pause()
        kugouReporter.finish(position: engine.currentPlaybackTime ?? progress, completed: false)
        await kugouReporter.waitForPendingSubmissions(timeout: 3)
    }

    func suspendForAccountChange() {
        cloudHistoryReporter.finish()
        localHistory.finish()
        resolveGeneration += 1
        trackResolution?.task.cancel()
        trackResolution = nil
        cancelQishuiPrefetch()
        scrobbled = true
        pause()
        clearEngine()
        releaseCurrentPlaybackResources()
    }

    func resetForMusicAccountChange() {
        suspendForAccountChange()
        strictManualCacheRows = nil
        qishuiContinuation.reset()
        qishuiFeedDrained = false
        queue = []; shuffledQueue = []; playNextList = []
        currentTrack = nil; currentIndex = -1
        recentContexts = []; source = .none; fmUpcoming = []
        progress = 0; duration = 0
        isPlaying = false; isBuffering = false; isFMMode = false
        showNowPlaying = false
        audioQualityBadgeState = nil
        lyricsLoad?.task.cancel(); lyricsLoad = nil
        lyricsRequestID = UUID(); lyrics = nil
        lyricsSourceLoading = false
        persistState()
        NowPlayingManager.shared.clear()
    }

    private func persistState() {
        lastPlaybackCheckpoint = .now
        let state = PlaybackState(session: playbackSession, recentContexts: recentContexts, audioQualityBadge: audioQualityBadgeState)
        PlaybackStateStorage.save(state, to: Self.stateFileURL)
    }

    private func restoreState() {
        guard let data = try? Data(contentsOf: Self.stateFileURL),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: data)
        else { return }
        // Recents outlive the queue: restore them before bailing out on an
        // empty queue, or the next played track persists an empty list over
        // them and the Dock menu loses its history for good.
        recentContexts = Array((state.recentContexts ?? []).prefix(Self.recentContextsLimit))
        if let session = state.session {
            do {
                try session.validate()
                guard LocalMusicLibrary.isLocal(session.currentTrack), session.queue.allSatisfy(LocalMusicLibrary.isLocal), session.orderedQueue.allSatisfy(LocalMusicLibrary.isLocal), session.playNext.allSatisfy(LocalMusicLibrary.isLocal) else { return }
                applyPlaybackSession(session)
                audioQualityBadgeState = state.audioQualityBadge
                NowPlayingManager.shared.updateMetadata(for: session.currentTrack, duration: duration)
            } catch { ToastCenter.shared.show(error.localizedDescription) }
            return
        }
        guard let legacy = state.legacy, !legacy.queue.isEmpty, legacy.queue.allSatisfy(LocalMusicLibrary.isLocal) else { return }
        queue = legacy.queue
        shuffleEnabled = legacy.shuffle
        if shuffleEnabled {
            shuffledQueue = queue.shuffled()
        }
        if let id = legacy.currentID,
           let idx = activeQueue.firstIndex(where: { $0.id == id }) {
            currentIndex = idx
            currentTrack = activeQueue[idx]
            duration = activeQueue[idx].duration
            NowPlayingManager.shared.updateMetadata(for: activeQueue[idx], duration: duration)
        }
    }

    private static var stateFileURL: URL {
        HapticEngineDirectories.applicationSupport().appendingPathComponent("player-state.json")
    }
}
#endif

#if os(iOS)
import os
private let zzLog = Logger(subsystem: "com.lubao.musichapticspreview.zz", category: "seek")
func zzTrace(_ m: String) { zzLog.notice("ZZ \(m, privacy: .public)") }
#endif
