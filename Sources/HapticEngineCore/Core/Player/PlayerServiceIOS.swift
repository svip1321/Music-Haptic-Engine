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
enum RightPanel {
    case lyrics, queue
}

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
    @Published private(set) var source: PlaySource = .none

    var showsPlaybackLoading: Bool {
        isPlaying && (trackResolution?.generation == resolveGeneration || isBuffering)
    }
    @Published private var trackResolution: (generation: Int, task: Task<Void, Never>)?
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
            // Physical iOS devices use MPVolumeView/system volume only.
            // A legacy persisted gain must not silently mute that output.
            #if targetEnvironment(simulator)
            engine.volume = PlaybackOutputPolicy.gain(systemControlled:false,stored:volume)
            UserDefaults.standard.set(volume, forKey: "player.volume")
            #else
            engine.volume = PlaybackOutputPolicy.gain(systemControlled:true,stored:volume)
            #endif
        }
    }

    @Published private(set) var singAvailable = false
    // Singing is independent of lyric alignment; singAvailable is set only
    // after validating and attaching both stems for the actual loaded recording.
    var singingControlReady: Bool {
        MusicSingingReadinessPolicy.controlReady(hasTrack:currentTrack != nil,pairAttached:singAvailable)
    }
    /// Presentation only: reserve the microphone slot while the newly opened
    /// recording's existing eligibility check has not returned.
    @Published private(set) var singingVerificationPending = true
    @Published private(set) var singVocalLevel: Double = 1
    private var singLookup: Task<Void, Never>?
    private var singLookupID = UUID()
    private var singingRefreshWhenReady = false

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
        singingRefreshWhenReady = false
        singLookup?.cancel()
        singLookup = nil
        singLookupID = UUID()
        engine.setSingingPCM(nil)
        musicReactiveHaptics.setIsolatedVocalPCM(nil)
        if singAvailable { singAvailable = false }
        if singVocalLevel != 1 { singVocalLevel = 1 }
    }

    func generateKimSingingStems(for track: Track) {
        let key = MusicAlignmentTrackKey(track)
        // A running job belongs to the recording, not to the playing deck.
        // Repeated/stale Generate actions must never enqueue another inference.
        let menuAction = modelAlignmentJobs.display.stemMenuAction(for:key,canGenerate:true)
        guard menuAction != .pause, menuAction != .pausing else { return }
        let recording: URL?
        if currentTrack.map(MusicAlignmentTrackKey.init) == key, !isTrial,
           lyricDisplayRecordingGeneration == resolveGeneration {
            recording = lyricCalibrationRecording
        } else if menuAction == .resume, LocalMusicLibrary.isLocal(track) {
            // Resolve the same locally imported file directly; never switch the
            // currently playing song. Capture/fingerprint verify actual bytes.
            recording = LocalMusicLibrary.shared.fileURL(for:track)
        } else {
            recording = nil
        }
        guard let recording, let models = HapticEnginePaths.modelDirectory else {
            ToastCenter.shared.show("请先播放这首歌，并确认歌曲已完整缓存")
            return
        }
        // The worker first checks exact saved Kim vocals. They can produce
        // the accompaniment even if the separater model is not downloaded.
        do {
            let started = try modelAlignmentJobs.generateSingingStems(key: key, original: recording, models: models, songTitle: track.name) { [weak self] result in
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
                    } else {ToastCenter.shared.show("未能生成双轨，请查看歌词对齐日志")}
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
        let fromDownload = false
        let diag = ModelAlignmentDiagnostics.shared
        let detail = currentTrack.map { track in
            ModelAlignmentDiagnostics.StemDetail(phase:"playbackReadiness",songTitle:String(track.name.prefix(160)),
                recordingKey:MusicAlignmentTrackKey(track).historyID,
                attributes:["deckReady":engine.isReady ? "true":"false",
                            "deckSupports":engine.supportsSinging ? "true":"false"],
                metrics:["deckChannels":Int64(engine.channelCount)])
        }
        @Sendable func report(_ reason: ModelAlignmentDiagnostics.Reason?, elapsed: Int? = nil) async {
            await diag.record(run: lookupID, model: .kimVocal2, stage: .singingPlaybackCheck,
                              outcome: reason == nil ? .completed : .skipped, reason: reason,
                              elapsedMs: elapsed, inputCount: fromDownload ? 1 : 0,
                              stemDetail:detail)
        }
        let gate = MusicSingingReadinessPolicy.lookupGate(isTrial:isTrial,
            recordingReady:lyricCalibrationRecording != nil && lyricDisplayRecordingGeneration == resolveGeneration,
            deckReady:engine.isReady,deckSupports:engine.supportsSinging)
        if gate == .waitingForDeck {
            // Completion can arrive during a seek/buffer transition. Defer
            // exactly one lookup until the same installed deck is ready.
            singingRefreshWhenReady = true
            if !singingVerificationPending { singingVerificationPending = true }
            return
        }
        singingRefreshWhenReady = false
        let block: ModelAlignmentDiagnostics.Reason? = switch gate {
        case .trial: .singingTrial
        case .recordingUnavailable: .singingRecordingUnavailable
        case .waitingForDeck, .unsupportedDeck: .singingDeckUnavailable
        case .eligible: nil
        }
        guard let recording = lyricCalibrationRecording, block == nil else {
            if singingVerificationPending { singingVerificationPending = false }
            if let block, detail != nil { Task { await report(block) } }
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
                await report(reason, elapsed: elapsed)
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
            // The independent haptic analyzer consumes the same verified
            // Kim vocal mapping, regardless of the singing slider gain.
            self.musicReactiveHaptics.setIsolatedVocalPCM(loaded)
            self.singAvailable = true
            if self.singingVerificationPending { self.singingVerificationPending = false }
            await report(nil, elapsed: elapsed)
        }
    }

    /// The QQ listening mode FM is playing; nil is the regular FM feed.

    /// Where playback was most recently started from, newest first —
    /// surfaced as "Recently Played" in the Dock menu.
    /// Prepare the language layout when the lyrics arrive, not while a newly
    /// presented full-screen player is running its system zoom transition.
    private(set) var lyricsLanguagePlan=LyricsLanguageDisplayPlan(lines:[])
    @Published private(set) var lyrics: ParsedLyrics? {
        didSet {
            // Retained/online lyrics can resolve to the very same value.
            // Re-publishing it must not discard timing or restart the wipe.
            guard oldValue != lyrics else { return }
            lyricsLanguagePlan=LyricsLanguageDisplayPlan(lines:lyrics?.lines ?? [])
            if let lyrics, let track = currentTrack {
                modelAlignmentJobs.publishAuthoredTiming(for: track, complete: lyrics.hasCompleteAuthoredWordTiming)
            }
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
        guard modelAlignmentJobs.display.authoredStatus(for: key) != .complete else {
            ToastCenter.shared.show("歌词已完整对齐"); return
        }
        guard !lyricsSourceLoading, modelAlignmentJobs.display.authoredStatus(for: key) != .checking else {
            ToastCenter.shared.show("正在检查歌词"); return
        }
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
        if modelAlignmentJobs.display.authoredStatus(for: key) == .complete ||
            (currentTrack.map(MusicAlignmentTrackKey.init) == key && lyrics?.hasCompleteAuthoredWordTiming == true) {
            ToastCenter.shared.show("歌词已完整对齐"); return
        }
        guard !lyricsSourceLoading, modelAlignmentJobs.display.authoredStatus(for: key) != .checking else {
            ToastCenter.shared.show("正在检查歌词"); return
        }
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
                ) { [weak self] outcome in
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
            case .authoredComplete: ToastCenter.shared.show("歌词已完整对齐")
            case .authoredChecking: ToastCenter.shared.show("正在检查歌词")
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
                    for (index, pair) in zip(vocalPoints, vocalPoints.dropFirst() + [word.endMs]).enumerated() {
                        newMarks.append(.init(start: Double(pair.0)/1000, end: Double(pair.1)/1000,
                                              modelAligned: true, primaryAnchor: index == 0))
                    }
                    continue
                }
                let edges = [word.startMs] + (word.interiorStartsMs ?? []) + [word.endMs]
                for (index, pair) in zip(edges, edges.dropFirst()).enumerated() {
                    newMarks.append(.init(start: Double(pair.0)/1000, end: Double(pair.1)/1000,
                                          modelAligned: true, primaryAnchor: index == 0))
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
        let sourceLines = musicHapticsUsesInstrumentalAudio ? [] : (matchingLyrics?.vocalTimingTimeline ?? matchingLyrics?.timeline ?? [])
        musicReactiveHaptics.setVocalLyricLines(sourceLines,
            duration: currentTrack?.duration ?? duration,
            dictionaryURL: HapticEnginePaths.modelDirectory?.appendingPathComponent(MusicEnglishPronunciation.filename))
        let marks = MusicInstrumentalHapticPolicy.lyricMarks(sourceLines,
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
        let selectedMarks = ignorePriorLyrics ? [] : applyingModelTimings(to: calibratedLyricMarks ?? musicHapticLyricMarks)
        musicReactiveHaptics.setLyricMarks(selectedMarks, offset: lyricsTimeOffset,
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
    private var engineInstallationID = UUID()
    private var resolveGeneration = 0
    private var lyricsLoad: (trackID: Int, generation: Int, requestID: UUID, task: Task<Void, Never>)?
    private var consecutiveFailures = 0
    /// Why the current track's sources failed so far, for the final message.
    /// The unblock loop owns failures of the stream it is opening.
    /// The custom source the user picked for the current song, if any.
    /// The resolve generation that already spent its one reload after a
    /// failed item, so a reload that fails too gives up instead of looping.
    /// Set when a failure skips to the next song, so that skip keeps counting
    /// toward the stop after five in a row instead of resetting it.
    private var advancingAfterFailure = false
    private let localHistory = LocalHistoryRecorder()

    // MARK: - Offline playback (downloads)

    /// The song that could not play because it is not on this device.
    /// Held while the player item reads a downloaded file, so the download
    /// cannot be deleted from under it.
    /// Whether the current song plays from its downloaded copy.
    private var networkState = LocalNetworkState.unknown
    /// Set by an automatic advance and consumed by `startPlaying`: a song that
    /// turns out to be missing offline is skipped rather than reported.
    private var pendingAutoAdvance = false
    private var currentWasAdvanced = false

    // MARK: - Queue prefetch (song cache)

    /// Fills the cache with the next few songs while the network is free.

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
        #if targetEnvironment(simulator)
        volume = PlaybackOutputPolicy.gain(systemControlled:false,
                    stored:UserDefaults.standard.object(forKey:"player.volume") as? Float ?? 0.8)
        #else
        volume = 1
        #endif
        engine.volume = volume
        repeatMode = UserDefaults.standard.string(forKey: "player.repeat")
            .flatMap(RepeatMode.init) ?? .off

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
        playbackUIActive = UIApplication.shared.applicationState != .background
        // Re-anchor the visible lyric clock before the first live foreground
        // frame. Actual audio/model foreground recovery remains on activation.
        NotificationCenter.default.addObserver(forName:UIApplication.willEnterForegroundNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,!self.visibleLyricsOwners.isEmpty else{return}
                self.updateLyricsCursor(at:self.livePlaybackTime)
            }
        }
        for (name, active) in [(UIApplication.didBecomeActiveNotification, true),
                               (UIApplication.willResignActiveNotification, false),
                               (UIApplication.didEnterBackgroundNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if active {
                        if let self {
                            self.musicReactiveHaptics.foregroundDidResume(audioPlaying:self.hapticsPlaybackConfirmed,
                                returnedFromBackground:!self.playbackUIActive)
                        }
                        self?.reconcileAudioOutput()
                        if let self,!self.modelForegroundReady {
                            self.modelForegroundReady=true
                            self.modelAlignmentJobs.didBecomeActive()
                            if #available(iOS 16.2, *) { MusicLiveStatus.shared.foreground() }
                        }
                    }
                    else {
                        self?.musicReactiveHaptics.cancelForegroundManualResume()
                        if name == UIApplication.didEnterBackgroundNotification {
                            // A temporary app-switcher transition is inactive,
                            // not a background stop while rendered PCM stays fresh.
                            self?.musicReactiveHaptics.suspendMusicBed()
                            self?.modelForegroundReady=false
                            self?.modelAlignmentJobs.didEnterBackground()
                            self?.checkpointPlaybackForBackground()
                        }
                    }
                    // Inactive system overlays keep the same on-screen
                    // lyric clock. Only a true background holds the frame.
                    if active || name == UIApplication.didEnterBackgroundNotification {
                        self?.setPlaybackUIActive(active)
                    }
                }
            }
        }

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
        if UIApplication.shared.applicationState == .active && !modelForegroundReady {
            modelForegroundReady=true
            modelAlignmentJobs.didBecomeActive()
        }
        NotificationCenter.default.addObserver(forName:.manualTrackArtworkChanged,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in await self?.refreshCurrentArtwork() }
        }
        NotificationCenter.default.addObserver(forName:AVAudioSession.mediaServicesWereResetNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recoverAudioServiceReset() }
        }
        // Restoring a paused session does not call startPlaying. Its lyrics
        // still need to load before the player is opened for the first time.
        Task { await refreshCurrentArtwork(); await loadCurrentLyricsIfNeeded() }
    }

    /// Set while the user drags the seek bar so the time observer doesn't fight the thumb.
    var isScrubbing = false {
        didSet { if isScrubbing != oldValue { updateMusicReactiveHaptics() } }
    }
    var systemNowPlayingRate: Double { Double(engine.rate) }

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
            let resumeWanted=isPlaying && pendingMiniTransportPlayback != false
            let miniWasInFlight=engine.hasPendingMiniTransport
            if isPlaying || miniWasInFlight {pause()}
            else {cancelMiniTransportIntent()}
            wasPlayingBeforeInterruption=resumeWanted
        case .ended:
            musicReactiveHaptics.setInterrupted(false)
            let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            guard shouldResume else { return }

            // A loading item may have been cancelled during the interruption.
            // Use the regular resume path so a missing deck is reloaded.
            setTransportPlayback(true)
        @unknown default:
            break
        }
    }


    // MARK: - Entry points

    /// - Parameter context: the place these tracks came from. Supplying it
    ///   lists that place in the Dock menu's recently played section; callers
    ///   playing an ad-hoc selection (search results, a single track) omit it.
    func play(tracks: [Track], source: PlaySource, startAt track: Track? = nil) {
        replaceQueue(tracks: tracks, source: source, startAt: track)
    }

    private func replaceQueue(tracks: [Track], source: PlaySource, startAt track: Track?) {
        guard LocalPlaybackAdmission.acceptsQueue(tracks) else { return }

        queue = tracks
        self.source = .none
        playNextList.removeAll()
        let startTrack = track ?? tracks[0]
        if shuffleEnabled {
            reshuffle(keeping: startTrack)
            currentIndex = 0
        } else {
            currentIndex = tracks.firstIndex(where: { $0.id == startTrack.id }) ?? 0
        }
        startPlaying(activeQueue[currentIndex])

    }

    /// Swaps the current song for its version on another platform: same place in
    /// the queue, same position in the song.
    func continueCurrent(as track: Track) {
        guard LocalMusicLibrary.isLocal(track) else { return }
        guard let current = currentTrack, current.id != track.id else { return }
        // Every order of the queue must keep listing the same songs.
        func replace(_ queued: Track) -> Track { queued.id == current.id ? track : queued }
        let position = track.duration > 0 ? min(progress, max(0, track.duration - 1)) : progress
        queue = queue.map(replace)
        shuffledQueue = shuffledQueue.map(replace)
        startPlaying(track, resumeAt: position, followsPlatformOrder: false)
    }

    func playTrack(_ track: Track) {
        guard LocalMusicLibrary.isLocal(track) else { return }
        if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
            startPlaying(track)
        } else {
            play(tracks: [track], source: .none)
        }
    }

    /// Insert a track right after the current one.
    func addToPlayNext(_ track: Track, playNow: Bool = false) {
        guard LocalMusicLibrary.isLocal(track) else { return }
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
        let currentIntent = isPlaying
        let wanted = !(pendingMiniTransportPlayback ?? currentIntent)
        let wasInFlight = engine.hasPendingMiniTransport
        cancelMiniTransportIntent()
        // A hardware command already in flight may still settle. Send its
        // opposite even when the last confirmed playback state matches it.
        guard wanted != currentIntent || wasInFlight else { return }
        pendingMiniTransportPlayback = wanted
        if trackResolution == nil,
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
                    self.persistState(durable:true)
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
        } else if isPlaying || wasInFlight {
            pause()
        }
    }

    func togglePlayPause() {
        cancelMiniTransportIntent()
        guard let track = currentTrack else { return }
        if isPlaying {
            pause()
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
        wasPlayingBeforeInterruption=false
        if let position=engine.currentPlaybackTime,position.isFinite,pendingSeek == nil {progress=position}
        musicReactiveHaptics.cancelForegroundManualResume()

        cancelMiniTransportIntent()


        if let resolution = trackResolution, resolution.generation == resolveGeneration {
            resolveGeneration += 1
            resolution.task.cancel()
            trackResolution = nil
            clearEngine()

        }
        engine.pause()
        isPlaying = false
        AudioSpectrum.shared.reset()
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        persistState(durable:true)
    }

    func next() {
        advanceToNext(userInitiated: true, explicitNext: true)
    }

    func previous() {
        guard let idx = PlaybackAdvancePlan.previousIndex(
            queueCount: activeQueue.count, currentIndex: currentIndex,
            repeatMode: repeatMode) else { return }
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



        localHistory.discontinuity()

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
        isPlaying && engine.state == .playing && engine.outputActive && !isBuffering && pendingSeek == nil && !isScrubbing
    }

    // For a failed hardware route, retry once per recording and leave a real
    // paused state if recovery fails. Do not infer failure from silent PCM or
    // system volume (both may be intentional).
    private var outputFaultSince: ContinuousClock.Instant?
    private var outputRecoveryTrack: Int?
    private func reconcileAudioOutput() {
        #if !targetEnvironment(simulator)
        guard isPlaying,engine.state == .playing,!isBuffering,pendingSeek == nil,
              !isScrubbing,trackResolution == nil,let track=currentTrack else { outputFaultSince=nil; return }
        if engine.outputActive { outputFaultSince=nil; return }
        if outputFaultSince == nil { outputFaultSince = .now; return }
        guard let since=outputFaultSince,since.duration(to:.now) >= .seconds(1) else {return}
        outputFaultSince=nil
        if outputRecoveryTrack == track.id {
            pause()
            ToastCenter.shared.show(HapticL10n.string("音频输出已中断，请重新播放"))
        } else {
            outputRecoveryTrack=track.id
            let position=engine.currentPlaybackTime ?? progress
            startPlaying(track,resumeAt:position,followsPlatformOrder:false)
        }
        #endif
    }
    private func recoverAudioServiceReset() {
        let wanted=isPlaying
        let position=engine.currentPlaybackTime ?? progress
        let track=currentTrack
        cancelMiniTransportIntent()
        clearEngine()
        isPlaying=false
        progress=position
        do {try setSessionCategory(mixing:sessionMixesWithOthers);try AVAudioSession.sharedInstance().setActive(true)}
        catch {checkpointPlayback(flush:true);return}
        if wanted,let track {startPlaying(track,resumeAt:position,followsPlatformOrder:false)}
        else {checkpointPlayback(flush:true)}
    }

    private func updateMusicReactiveHaptics() {
        let audioPlaying = hapticsPlaybackConfirmed
        musicReactiveHaptics.setPlaying(audioPlaying)
        musicReactiveHaptics.recoverAfterOutputRouteIfPlaying(audioPlaying)
    }

    private func clearEngine(retireForReplacement:Bool = false) {
        invalidateSingingCache(checkingNextRecording: true)
        NowPlayingManager.shared.updateNativeRecordingISRC(nil)
        resetModelAlignment()
        lyricCalibrationRecording = nil
        lyricDisplayRecordingGeneration = nil
        cancelLyricLineEvidence()
        lyricLineEvidence = [:]

        lyricCalibrationWorkerTail = nil
        if lyricCalibrationJob != nil || calibratedLyricMarks != nil {
            refreshLyricCalibration()
            musicReactiveHaptics.setLyricMarks(musicHapticLyricMarks, offset: lyricsTimeOffset,
                instrumental: musicHapticsUsesInstrumentalAudio)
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
        engine.clear(retireForReplacement:retireForReplacement)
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
    private var modelForegroundReady = false
    private var visibleLyricsOwners: Set<UUID> = []
    private var shouldSampleLyrics: Bool { playbackUIActive && !visibleLyricsOwners.isEmpty }

    private func setPlaybackUIActive(_ active: Bool) {
        guard playbackUIActive != active else { return }
        playbackUIActive = active
        if active,!visibleLyricsOwners.isEmpty {
            updateLyricsCursor(at:livePlaybackTime)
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
        engine.reconcileReadyOutput()
        reconcileAudioOutput()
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
                }
    }

    /// Match the displayed snapshot so a drag cannot edit a different row if
    /// playback advances before it is dropped. Index-based movement preserves
    /// separate occurrences of the same song.
    @discardableResult
    func moveUpcoming(from offsets: IndexSet, to destination: Int, matching trackIDs: [Int]) -> Bool {
        guard upcomingTracks.map(\.id) == trackIDs,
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
                                                repeatAll: false, limit: max(0, index + 1))
        guard candidates.indices.contains(index), candidates[index].track.id == trackID else { return nil }
        return candidates[index]
    }

    // MARK: - Advancing

    private func advanceToNext(userInitiated: Bool, explicitNext: Bool = false) {
        let step = PlaybackAdvancePlan.next(
            queueCount: activeQueue.count, currentIndex: currentIndex,
            hasPlayNext: !playNextList.isEmpty, repeatMode: repeatMode)
        switch step {
        case .playNext:
            let track = playNextList.removeFirst()
            pendingAutoAdvance = !userInitiated
            startPlaying(track)
        case .queue(let idx):
            currentIndex = idx
            pendingAutoAdvance = !userInitiated
            startPlaying(activeQueue[idx])
        case .endOfQueue:
            if userInitiated {
                ToastCenter.shared.show(HapticL10n.string( "已经是最后一首了"))
            } else {
                isPlaying = false
                NowPlayingManager.shared.updateElapsed(progress, rate: 0)
            }
        case .idle:
            break
        }
    }

    private func handleItemEnded() {
        scrobbleIfNeeded(completed: true)

        if sleepTimer.consumeEndOfCurrentTrack() {
            progress = duration
            updateLyricsCursor(at: duration)
            pause()
            clearEngine()

            return
        }

        if pendingMiniTransportPlayback == false {
            pause()
            return
        }
        guard isPlaying else { return }

        if repeatMode == .one {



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
                              resumeAt: TimeInterval = 0,
                              followsPlatformOrder: Bool = true, isManualHapticResume: Bool = false,
                              isNaturalRepeat: Bool = false) {
        guard LocalMusicLibrary.isLocal(track) else { return }
        let keepRepeatLyrics = isNaturalRepeat && currentTrack?.id == track.id && lyrics != nil
        if isManualHapticResume { musicReactiveHaptics.prepareForegroundManualResume() }
        else { musicReactiveHaptics.cancelForegroundManualResume() }

        cancelMiniTransportIntent()







        currentWasAdvanced = pendingAutoAdvance
        pendingAutoAdvance = false
        scrobbleIfNeeded(completed: false)
        clearEngine(retireForReplacement:true)

        if currentTrack?.id != track.id { outputRecoveryTrack=nil }
        currentTrack = track.withArtwork(LocalArtworkStorage.rebased(track.album.picUrl)?.absoluteString ?? track.album.picUrl)

        progress = resumeAt
        duration = track.duration

        servedQishuiQualityOption = nil
        servedQuality = nil
        unblockSource = nil



        isTrial = false
        if !keepRepeatLyrics {
            lyrics = nil
            resolvedLyricsSource = nil
            lyricsLoadFailed = false
        }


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

        NowPlayingManager.shared.updateMetadata(for: currentTrack ?? track, duration: track.duration)
        persistState(durable:true, deferResumeWrite:true)

        trackResolution?.task.cancel()
        let resolution = Task {
            defer {
                if trackResolution?.generation == generation { trackResolution = nil }
            }
            guard generation == resolveGeneration else { return }
            await resolveAndLoad(track, generation: generation, resumeAt: resumeAt)
        }
        trackResolution = (generation, resolution)
        if !keepRepeatLyrics {
            Task { await loadLyrics(for: track, generation: generation) }
        }
        if LocalMusicLibrary.isLocal(track) {
            LocalMusicLibrary.shared.prioritizeAutomaticPairing(for:track)
        }
        Task { await refreshCurrentArtwork() }
    }

    private func resolveAndLoad(_ track: Track, generation: Int, resumeAt: TimeInterval = 0) async {
        guard generation == resolveGeneration, !Task.isCancelled, LocalPlaybackAdmission.accepts(track) else { return }
        guard let url = LocalMusicLibrary.shared.fileURL(for: track), url.isFileURL else {
            stopUnavailableLocalTrack(track, generation: generation, missing: true)
            return
        }
        let quality = await Task.detached(priority:.userInitiated) {
            AudioQualityCheck.localTier(url:url,bitrate:nil,fallback:.standard)?.rawValue
        }.value
        guard generation == resolveGeneration, !Task.isCancelled else { return }
        if servedQuality != quality { servedQuality=quality }
        let result = await loadResolvedURL(track, url: url, durationMS: nil, generation: generation, resumeAt: resumeAt)
        if case .failed = result, isPlaying { stopUnavailableLocalTrack(track, generation: generation, missing: false) }
    }

    private func loadResolvedURL(
        _ track: Track,
        url: URL,
        durationMS: Int?,
        generation: Int,
        resumeAt: TimeInterval = 0
    ) async -> ResolvedURLLoadResult {
        guard LocalMusicLibrary.isLocal(track), url.isFileURL else { return .failed }
        let remote = url

        return await installResolvedAsset(
            AVURLAsset(url: remote), for: track, generation: generation,
            durationMS: durationMS, remoteURL: nil, resumeAt: resumeAt
        )
    }

    private func installResolvedAsset(
        _ asset: AVURLAsset,
        for track: Track,
        generation: Int,
        durationMS: Int?,
        remoteURL: URL? = nil,
        resumeAt: TimeInterval = 0
    ) async -> ResolvedURLLoadResult {
        guard LocalPlaybackAdmission.acceptsAsset(asset.url, track: track, remoteURL: remoteURL) else {


            return .failed
        }
        guard generation == resolveGeneration else {


            return .superseded
        }
        if engine.hasCurrentItem { clearEngine(retireForReplacement:true) }


        let installationID = engineInstallationID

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
            if self.singingRefreshWhenReady && self.engine.isReady {
                self.refreshSingingStems()
            }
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
                self.stopUnavailableLocalTrack(track, generation: generation, missing: false)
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
            if #available(iOS 18, *), !isTrial, unblockSource == nil {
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
            progress = livePlaybackTime
            updateLyricsCursor(at: progress)
            lyricsCursor.seekRevision &+= 1
            if isPlaying { scrobbleStartIfNeeded() }
            zzTrace("install loaded t=\(String(describing: engine.currentPlaybackTime)) progress=\(progress)")
        }
        return loaded ? .loaded : .failed
    }

    /// The song is playing for real: the failure streak is over.
    private func itemBecameReady(generation: Int) {
        guard generation == resolveGeneration else { return }
        consecutiveFailures = 0
    }

    private func stopUnavailableLocalTrack(_ track: Track, generation: Int, missing: Bool) {
        guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
        clearEngine()

        isPlaying = false
        isBuffering = false
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        persistState()
        ToastCenter.shared.show(missing
            ? HapticL10n.string( "本地歌曲已移动或删除，请重新扫描音乐文件夹")
            : HapticL10n.string( "无法播放此本地文件，请检查文件格式或文件是否完整"))
    }

    private func displayLyrics(_ response: LyricResponse) {
        let parsed = LyricsParser.parse(response, track: currentTrack)
        if let track = currentTrack { modelAlignmentJobs.publishAuthoredTiming(for: track, complete: parsed.hasCompleteAuthoredWordTiming) }
        lyrics = parsed
    }

    func selectLyricsSource(_ source: LyricsSource) async {
        guard let track = currentTrack else { return }
        lyricsLoad?.task.cancel()
        lyricsLoad = nil
        source.save(for: track.id)
        await loadLyrics(for: track, generation: resolveGeneration, userInitiated: true, ignoreManualMatch: true)
        scheduleLyricsResync()
    }

    /// Resolve the local artwork on startup and every actual cover change.
    /// Manual matches take precedence over embedded and automatic results.
    private var artworkRefreshRevision=UUID()
    private func refreshCurrentArtwork() async {
        guard let track=currentTrack,LocalMusicLibrary.isLocal(track) else {return}
        let revision=UUID()
        artworkRefreshRevision=revision
        let generation=resolveGeneration
        let manual=await ManualTrackArtwork.saved(for:track)
        guard revision == artworkRefreshRevision,generation == resolveGeneration,currentTrack?.id == track.id,!Task.isCancelled else {return}
        let address:String?
        if let manual { address=manual.absoluteString }
        else if let saved=LocalArtworkStorage.rebased(track.album.picUrl) {address=saved.absoluteString}
        else {address=await LocalMusicLibrary.shared.artwork(for:track.withArtwork(nil))}
        guard revision == artworkRefreshRevision,generation == resolveGeneration,currentTrack?.id == track.id,!Task.isCancelled,
              let current=currentTrack,let address,current.album.picUrl != address else {return}
        let enriched=current.withArtwork(address)
        currentTrack=enriched
        NowPlayingManager.shared.updateMetadata(for:enriched,duration:duration)
        persistState(durable:true)
    }

    func reloadManualLyrics(for request: ManualLyricsRequest, lyricsChanged: Bool = true) async {
        if lyricsChanged { modelAlignmentJobs.authoredLyricsChanged(for: request.track) }
        guard currentTrack?.id == request.track.id, request.isLocalRecording,
              LocalMusicLibrary.isLocal(request.track) else { return }
        lyricsLoad?.task.cancel()
        lyricsLoad = nil
        await refreshCurrentArtwork()
        await loadLyrics(for: request.track, generation: resolveGeneration, userInitiated: true)
        scheduleLyricsResync()
    }

    /// A late automatic result is only a fallback for the currently
    /// playing recording. It never replaces existing/manual lyrics or artwork.
    func reloadAutomaticLocalMetadata(for track:Track,lyricsReady:Bool,artworkReady:Bool) async {
        if lyricsReady { modelAlignmentJobs.authoredLyricsChanged(for: track) }
        let generation=resolveGeneration
        guard LocalMusicLibrary.isLocal(track),currentTrack?.id == track.id else {return}
        if artworkReady, currentTrack?.album.picUrl == nil,
           let address=await LocalMusicLibrary.shared.artwork(for:track),
           generation==resolveGeneration,currentTrack?.id==track.id,currentTrack?.album.picUrl==nil,
           let playing=currentTrack {
            let enriched=playing.withArtwork(address)
            currentTrack=enriched
            NowPlayingManager.shared.updateMetadata(for:enriched,duration:duration)
            persistState(durable:true)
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
        defer {
            if lyricsRequestID == requestID {
                lyricsSourceLoading = false
                if currentTrack.map(MusicAlignmentTrackKey.init) == MusicAlignmentTrackKey(track), let lyrics {
                    modelAlignmentJobs.publishAuthoredTiming(for: track, complete: lyrics.hasCompleteAuthoredWordTiming)
                }
            }
        }
        do {
            guard LocalMusicLibrary.isLocal(track) else { return }
            let isLocalTrack = true
            let deviceKey = await ManualLyricsRequest(track: track).storageKey()
            func stillCurrent() -> Bool {
                !Task.isCancelled && lyricsRequestID == requestID && generation == resolveGeneration && currentTrack?.id == track.id
            }
            func showDeviceLyrics(_ selection: LyricsSelection) -> Bool {
                guard stillCurrent() else { return false }
                let parsed = LyricsParser.parse(selection.response, track: track)
                guard !parsed.isEmpty || parsed.isInstrumental else { return false }
                modelAlignmentJobs.publishAuthoredTiming(for: track, complete: parsed.hasCompleteAuthoredWordTiming)
                lyrics = parsed
                lyricsSource = source
                resolvedLyricsSource = selection.source == .automatic ? nil : selection.source
                updateLyricsCursor(at: livePlaybackTime)
                return true
            }
            if !ignoreManualMatch {
                let request = ManualLyricsRequest(track: track)
                let key = deviceKey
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
                if request.isLocalRecording, let cover, let playing = currentTrack,
                   playing.album.picUrl != cover.absoluteString {
                    let enriched = playing.withArtwork(cover.absoluteString)
                    currentTrack = enriched
                    NowPlayingManager.shared.updateMetadata(for: enriched, duration: duration)
                }
                if let saved, request.isLocalRecording {
                    displayLyrics(saved.response)
                    lyricsSource = source
                    resolvedLyricsSource = saved.source
                    updateLyricsCursor(at: livePlaybackTime)
                    return
                }
            }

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
                    // Discard any read that started while the explicit selection
                    // was being persisted, including after a rapid song switch.
                    modelAlignmentJobs.authoredLyricsChanged(for: track)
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
                        modelAlignmentJobs.publishAuthoredTiming(for: track, complete: local.hasCompleteAuthoredWordTiming)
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

    private var usesOfflineQueue: Bool { networkState.isKnown && !networkState.connected }

    // MARK: - Scrobble

    private func samplePlaybackReporting() {
        guard !isScrubbing, pendingSeek == nil else { return }
        samplePlaybackReporting(position: engine.currentPlaybackTime ?? progress,
            advancing: isPlaying && !isBuffering && engine.state == .playing)
    }


    private func samplePlaybackReporting(position: TimeInterval, advancing: Bool) {
        localHistory.sample(position: position, advancing: advancing)
    }

    private func scrobbleStartIfNeeded() {
        guard let track = currentTrack, LocalMusicLibrary.isLocal(track) else { return }
        localHistory.begin(track)
    }

    private func scrobbleIfNeeded(completed: Bool) {
        localHistory.finish()
    }

    // MARK: - Shuffle helpers

    private func reshuffle(keeping first: Track) {
        var rest = queue
        if let index = rest.firstIndex(where: { $0.id == first.id }) { rest.remove(at: index) }
        rest.shuffle()
        shuffledQueue = [first] + rest
    }

    // MARK: - Persistence

    var playbackSession: PlaybackSession? {
        guard let currentTrack else { return nil }
        return PlaybackSession(queue: queue, orderedQueue: activeQueue,
                               currentIndex: currentIndex, currentTrack: currentTrack, playNext: playNextList,
                               source: source, repeatMode: repeatMode.rawValue, shuffled: shuffleEnabled,
                               progress: progress)
    }

    private func applyPlaybackSession(_ session: PlaybackSession) {
        // Materialize a Mac AutoMix order on iOS, which has no AutoMix engine.
        queue = session.queue
        shuffledQueue = session.shuffled ? session.orderedQueue : []
        shuffleEnabled = session.shuffled
        currentIndex = session.currentIndex
        currentTrack = session.currentTrack.withArtwork(LocalArtworkStorage.rebased(session.currentTrack.album.picUrl)?.absoluteString ?? session.currentTrack.album.picUrl)

        playNextList = session.playNext


        source = .none
        if let mode = RepeatMode(rawValue: session.repeatMode) { repeatMode = mode }


        progress = session.progress
        duration = session.currentTrack.duration

    }

    func checkpointPlayback(flush: Bool = false) {
        samplePlaybackReporting()
        if let seconds=engine.currentPlaybackTime,seconds.isFinite,pendingSeek == nil,!isScrubbing {progress=seconds}
        persistState(durable:true)
        if flush {PlaybackStateStorage.flush()}
    }

    private func checkpointPlaybackForBackground() {
        guard currentTrack != nil else {return}
        samplePlaybackReporting()
        // Do not publish a new UI position during the switcher's snapshot.
        // Persist an exact position while the actual audio clock continues.
        let position = pendingSeek == nil && !isScrubbing
            ? engine.currentPlaybackTime.flatMap { $0.isFinite ? $0 : nil } : nil
        let lease=PlaybackBackgroundWriteLease()
        lease.begin()
        persistState(durable:true,deferResumeWrite:true,checkpointPosition:position)
        PlaybackStateStorage.flushAsync {
            Task { @MainActor in lease.finish() }
        }
    }

    private func persistState(durable: Bool = false, deferResumeWrite:Bool = false,
                              checkpointPosition:TimeInterval? = nil) {
        guard let current=playbackSession else {return}
        let session=checkpointPosition.map {
            PlaybackSession(queue:current.queue,orderedQueue:current.orderedQueue,currentIndex:current.currentIndex,
                currentTrack:current.currentTrack,playNext:current.playNext,source:current.source,
                repeatMode:current.repeatMode,shuffled:current.shuffled,progress:$0)
        } ?? current
        lastPlaybackCheckpoint = .now
        let state=PlaybackState(session:session,audioQualityBadge:audioQualityBadgeState)
        if durable {
            PlaybackStateStorage.saveResume(.init(track:session.currentTrack,progress:session.progress,
                savedAt:state.savedAt ?? Date()),to:Self.resumeFileURL,asynchronous:deferResumeWrite)
        }
        PlaybackStateStorage.save(state,to:Self.stateFileURL)
    }

    private func restoreState() {
        let data=try? Data(contentsOf:Self.stateFileURL)
        let state=data.flatMap{try? JSONDecoder().decode(PlaybackState.self,from:$0)}
        let resume=(try? Data(contentsOf:Self.resumeFileURL)).flatMap{try? JSONDecoder().decode(LocalResumeCheckpoint.self,from:$0)}
        let fallback=[resume,data.flatMap(LocalResumeCheckpoint.recover)].compactMap{$0}.filter(\.isLocal).max{$0.savedAt < $1.savedAt}
        if let session=state?.session,
           LocalPlaybackAdmission.accepts(session.currentTrack),
           session.queue.allSatisfy(LocalPlaybackAdmission.accepts),
           session.orderedQueue.allSatisfy(LocalPlaybackAdmission.accepts),
           session.playNext.allSatisfy(LocalPlaybackAdmission.accepts) {
            if let fallback, fallback.savedAt > (state?.savedAt ?? .distantPast),
               fallback.track.id != session.currentTrack.id {
                applyPlaybackSession(fallback.session())
            } else if let fallback, fallback.track.id == session.currentTrack.id,
                      fallback.savedAt > (state?.savedAt ?? .distantPast) {
                let updated=PlaybackSession(queue:session.queue,orderedQueue:session.orderedQueue,
                    currentIndex:session.currentIndex,currentTrack:fallback.track,playNext:session.playNext,
                    source:.none,repeatMode:session.repeatMode,shuffled:session.shuffled,progress:fallback.progress)
                applyPlaybackSession(updated)
            } else { applyPlaybackSession(session) }
            audioQualityBadgeState=state?.audioQualityBadge
        } else if let fallback {
            applyPlaybackSession(fallback.session())
        } else if let legacy=state?.legacy,let id=legacy.currentID,
                  let current=legacy.queue.first(where:{$0.id == id && LocalPlaybackAdmission.accepts($0)}) {
            applyPlaybackSession(LocalResumeCheckpoint(track:current,progress:0).session())
        }
        if let currentTrack {
            NowPlayingManager.shared.updateMetadata(for:currentTrack,duration:duration)
            NowPlayingManager.shared.updateElapsed(progress,rate:0)
        }
    }

    private static var resumeFileURL: URL { HapticEngineDirectories.applicationSupport().appendingPathComponent("player-resume.json") }

    private static var stateFileURL: URL {
        HapticEngineDirectories.applicationSupport().appendingPathComponent("player-state.json")
    }
}

/// Retain the OS background execution budget until the serial writer has
/// flushed. Ending twice is safe when expiration and completion race.
@MainActor
private final class PlaybackBackgroundWriteLease {
    private var identifier:UIBackgroundTaskIdentifier = .invalid
    func begin() {
        identifier=UIApplication.shared.beginBackgroundTask(withName:"Playback checkpoint") { [weak self] in
            Task { @MainActor in self?.finish() }
        }
    }
    func finish() {
        guard identifier != .invalid else {return}
        let value=identifier;identifier = .invalid
        UIApplication.shared.endBackgroundTask(value)
    }
}

import os
private let zzLog = Logger(subsystem: "com.lubao.musichapticspreview.zz", category: "seek")
func zzTrace(_ m: String) { zzLog.notice("ZZ \(m, privacy: .public)") }
