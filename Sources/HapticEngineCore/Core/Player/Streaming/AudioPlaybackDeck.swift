// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX a41ea0e1 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
#if os(iOS) || MHE_STREAMING_TESTS
@preconcurrency import AVFoundation

enum AudioPlaybackState: Equatable { case idle, loading, paused, playing }

enum PlaybackOutputPolicy {
    static func gain(systemControlled:Bool,stored:Float)->Float {
        if systemControlled {return 1}
        return stored.isFinite ? min(1,max(0,stored)) : 1
    }
}

@MainActor
final class AudioPlaybackDeck: NSObject, @preconcurrency AudioPlayerDelegate {
    var onStateChanged: (() -> Void)?
    var onSeekCompleted: (() -> Void)?
    var onEnded: (() -> Void)?
    var onFailure: ((Error) -> Void)?

    private(set) var state: AudioPlaybackState = .idle
    private(set) var itemIdentifier: Int?
    private(set) var itemID: UUID?
    private(set) var error: Error?
    private(set) var channelCount: AVAudioChannelCount = 2
    private var multichannelSingingRoute: MusicStereoLayout.FrontRoute?
    private var player: AudioPlayer?
    private let retirement = PlaybackRetirementFence()
    private let preparationGate = MiniAudioCommandGate()
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var source: URL?
    private var finishedPosition: TimeInterval?
    private var currentEntryID: AudioEntryId?
    private var initialSeek: TimeInterval?
    private var isSeeking = false
    private var wantsPlayback = false
    private var miniTransportRequestID: UUID?
    var hasPendingMiniTransport: Bool { miniTransportRequestID != nil }
    private var playbackRate: Float = 1
    private var outputVolume: Float = 1
    var httpDataSink: ((HTTPAudioDataChunk) -> Void)?
    var sampleSink: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?

    var hasCurrentItem: Bool { itemID != nil }
    var sourceURL: URL? { source }
    var isReady: Bool { state == .playing || state == .paused }
    var outputActive: Bool {
        guard let player else {return false}
        #if targetEnvironment(simulator)
        return player.isEngineRunning
        #else
        return player.isEngineRunning && player.isHardwareRunning
        #endif
    }
    var currentPlaybackTime: TimeInterval? {
        guard let player, !isSeeking, initialSeek == nil else { return nil }
        return finishedPosition ?? max(player.progress, 0)
    }
    func playbackDuration(referenceDuration: TimeInterval) -> TimeInterval? {
        Self.validatedDuration(player?.exactDuration, referenceDuration: referenceDuration)
    }

    /// Some external streams contain bogus packet/frame counts. Even a parser's
    /// "exact" duration must agree with the catalog before replacing its clock.
    /// Shorter media remains valid (for example a 30-second preview).
    static func validatedDuration(_ duration: TimeInterval?, referenceDuration: TimeInterval) -> TimeInterval? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        if referenceDuration.isFinite, referenceDuration > 0,
           duration > referenceDuration + max(30, referenceDuration * 0.2) {
            return nil
        }
        return duration
    }
    var rate: Float {
        get { state == .playing ? playbackRate : 0 }
        set {
            if newValue == 0 { pause() }
            else {
                playbackRate = newValue
                player?.rate = newValue
                play()
            }
        }
    }
    var volume: Float {
        get { outputVolume }
        set {
            outputVolume = PlaybackOutputPolicy.gain(systemControlled:false,stored:newValue)
            if isReady && !isSeeking { player?.volume = outputVolume }
        }
    }

    func load(_ source: URL, identifier: Int? = nil,
              startAt: TimeInterval = 0, autoplay: Bool = false, bufferDuration: TimeInterval = 8) async -> Bool {
        clear(retireForReplacement:true)
        let id = UUID()
        itemID = id
        itemIdentifier = identifier
        self.source = source
        wantsPlayback = autoplay
        initialSeek = max(startAt, 0)
        isSeeking = true
        transition(to: .loading)
        let format = await AudioPlaybackFormat.load(from: source)
        // A rapidly replaced recording may still be retiring on its own
        // serial audio queue. It is muted; do not start overlapping hardware.
        await retirement.wait()
        guard itemID == id, !Task.isCancelled else { return false }
        // Hold the retirement fence throughout preparation, including a
        // superseded player that must be stopped before the next one opens.
        // Hardware/session setup and installing the PCM tap can block; none
        // of them belongs to the main actor driving the cover animation.
        retirement.begin()
        let ticket=preparationGate.issue()
        let gate=preparationGate
        let route=format.flatMap {
            MusicStereoLayout.resolve(format:$0,isFLAC:source.isFileURL && source.pathExtension.lowercased()=="flac")?.route
        }
        let sink=sampleSink
        let dataSink=httpDataSink
        let prepared:Result<AudioPlayer?,Error> = await PlaybackPreparationLane.run {
            guard gate.contains(ticket) else {return .success(nil)}
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                guard gate.contains(ticket) else {return .success(nil)}
                let candidate=AudioPlayer(
                    configuration:AudioPlayerConfiguration(
                        bufferSizeInSeconds:max(bufferDuration,8),
                        secondsRequiredToStartPlaying:0.3,gracePeriodAfterSeekInSeconds:0.1),
                    outputFormat:format,httpDataSink:dataSink)
                guard candidate.waitForOutputUnitPreparation() else {
                    return .failure(AudioPlayerError.audioSystemError(.playerNotFound))
                }
                candidate.singingMixer.setMultichannelRoute(route)
                candidate.volume=0
                if let sink {
                    candidate.frameFiltering.add(entry:"hapticEngine.spectrum") { buffer,when in sink(buffer,when) }
                }
                return .success(candidate)
            } catch {return .failure(error)}
        }
        guard itemID == id, !Task.isCancelled, gate.contains(ticket) else {
            if case .success(let candidate?) = prepared {
                let fence=retirement
                candidate.retireForReplacement {fence.finish()}
            } else {retirement.finish()}
            return false
        }
        retirement.finish()
        let player:AudioPlayer
        switch prepared {
        case .success(let candidate?): player=candidate
        case .success(nil): return false
        case .failure(let error):
            self.error=error
            transition(to:.paused)
            return false
        }
        self.player=player
        channelCount=format?.channelCount ?? 2
        multichannelSingingRoute=route
        player.delegate=self
        return await withCheckedContinuation { continuation in
            loadContinuation=continuation
            player.startInitialPlayback(url:source)
        }
    }

    var supportsSinging: Bool { isReady && ((1...2).contains(channelCount) || multichannelSingingRoute?.channels == Int(channelCount)) }
    func setSingingPCM(_ pcm: MusicSingingPCM?, level: Double = 1) {
        player?.singingMixer.setPCM(pcm, level: level)
    }
    func setSingingLevel(_ level: Double) { player?.singingMixer.setLevel(level) }

    func play() {
        cancelMiniTransport()
        wantsPlayback = true
        guard initialSeek == nil else {return}
        zzTrace("deck.play playerState=\(String(describing: player?.state)) progress=\(String(describing: player?.progress))")
        if player?.state == .stopped { seek(to: 0) }
        player?.resume()
        // resume() can fail while the system audio session is unavailable.
        // Only report playing once the underlying player accepted the resume.
        if let player {
            switch player.state {
            case .playing: reconcileReadyOutput()
            case .running,.bufferring: transition(to:.loading)
            case .paused: transition(to:.paused)
            default: break
            }
        }
    }

    func play(atRate rate: Float) { self.rate = rate }

    func pause() {
        cancelMiniTransport()
        wantsPlayback = false
        // A muted seek keeps decoding until it can settle at the requested sample.
        if !isSeeking {
            player?.pause()
            if hasCurrentItem { transition(to: .paused) }
        }
    }

    /// The one ready-item transport request uses AudioPlayer's existing
    /// serialization queue. Other paths retain the original synchronous API.
    @discardableResult
    func requestMiniTransport(_ wanted: Bool, retargeting: Bool = false, completion: @escaping (Bool) -> Void) -> Bool {
        guard (isReady || (retargeting && state == .loading)), !isSeeking, initialSeek == nil, let player else { return false }
        let stable = player.state == .paused || player.state == .playing
        let settling = retargeting && (player.state == .running || player.state == .bufferring)
        guard stable || settling else { return false }
        let id = UUID()
        miniTransportRequestID = id
        wantsPlayback = wanted
        player.requestMiniTransport(wanted) { [weak self, weak player] in
            guard let self, let player, self.player === player,
                  self.miniTransportRequestID == id else { return }
            self.miniTransportRequestID = nil
            let playing = wanted && (player.state == .playing || player.state == .running || player.state == .bufferring)
            if playing {
                if player.state == .playing {self.reconcileReadyOutput()}
                else {self.transition(to:.loading)}
            } else {self.transition(to:.paused)}
            completion(playing)
        }
        return true
    }

    func cancelMiniTransport() {
        guard miniTransportRequestID != nil else { return }
        miniTransportRequestID = nil
        player?.cancelMiniTransport()
    }

    func seek(to seconds: TimeInterval) {
        guard initialSeek == nil,let player else { initialSeek = max(seconds, 0); return }
        isSeeking = true
        finishedPosition = nil
        player.volume = 0
        transition(to: .loading)
        if player.state == .stopped, let source {
            initialSeek = max(seconds, 0)
            currentEntryID = nil
            player.play(url: source)
            return
        }
        player.seek(to: max(seconds, 0))
        player.resume()
    }

    func clear(retireForReplacement:Bool = false) {
        preparationGate.cancel()
        cancelMiniTransport()
        itemID = nil
        itemIdentifier = nil
        source = nil
        finishedPosition = nil
        currentEntryID = nil
        if let old=player {
            old.delegate=nil
            player=nil
            if retireForReplacement {
                retirement.begin()
                let fence=retirement
                old.retireForReplacement { fence.finish() }
            } else {
                old.stop()
            }
        }
        initialSeek = nil
        isSeeking = false
        wantsPlayback = false
        playbackRate = 1
        error = nil
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        transition(to: .idle)
    }

    private func transition(to newState: AudioPlaybackState) {
        guard state != newState else { return }
        state = newState
        onStateChanged?()
    }

    func audioPlayerDidStartPlaying(player: AudioPlayer, with entryId: AudioEntryId) {
        guard player === self.player else { return }
        currentEntryID = entryId
        guard let target = initialSeek else { return }
        initialSeek = nil
        player.seek(to: target)
    }

    func audioPlayerStateChanged(player: AudioPlayer,
                                 with newState: AudioPlayerState, previous: AudioPlayerState) {
        guard player === self.player else { return }
        switch newState {
        case .playing:
            reconcileReadyOutput()
        case .bufferring, .running:
            if player.state == newState {transition(to: .loading)}
        case .paused:
            if !isSeeking && player.state == .paused { transition(to: .paused) }
        case .ready, .stopped, .error, .disposed:
            break
        }
    }

    /// Reconcile against the current decoder state, not a stale queued
    /// callback. It also closes the seek gain gate if a state notification
    /// was coalesced during a quick pause/seek/route change.
    func reconcileReadyOutput() {
        guard let player,initialSeek == nil,!player.isSeeking,player.state == .playing else {return}
        let completedSeek=isSeeking
        isSeeking=false
        if !wantsPlayback && miniTransportRequestID == nil {player.pause()}
        if player.volume != outputVolume {player.volume=outputVolume}
        transition(to:wantsPlayback ? .playing : .paused)
        loadContinuation?.resume(returning:true)
        loadContinuation=nil
        if completedSeek {onSeekCompleted?()}
    }

    func audioPlayerDidFinishPlaying(player: AudioPlayer, entryId: AudioEntryId,
                                     stopReason: AudioPlayerStopReason, progress: Double, duration: Double) {
        zzTrace("deck.didFinish reason=\(stopReason) progress=\(progress) duration=\(duration) same=\(player === self.player) entryMatch=\(currentEntryID == entryId)")
        guard player === self.player, currentEntryID == entryId, stopReason == .eof else { return }
        finishedPosition = progress
        isSeeking = false
        wantsPlayback = false
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        transition(to: .paused)
        onEnded?()
    }
    func audioPlayerUnexpectedError(player: AudioPlayer, error: AudioPlayerError) {
        guard player === self.player else { return }
        self.error = error
        isSeeking = false
        wantsPlayback = false
        transition(to: .paused)
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        onFailure?(error)
    }
    func audioPlayerDidFinishBuffering(player: AudioPlayer, with entryId: AudioEntryId) {}
    func audioPlayerDidCancel(player: AudioPlayer, queuedItems: [AudioEntryId]) {}
    func audioPlayerDidReadMetadata(player: AudioPlayer, metadata: [String: String]) {}
}

#endif

/// One serial worker for audio-session / manual-engine preparation. Awaiting
/// its result suspends the caller instead of blocking the UI transaction.
enum PlaybackPreparationLane {
    private static let queue=DispatchQueue(label:"music.haptic.audio.prepare",qos:.userInitiated)
    static func run<T>(_ operation:@escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {continuation.resume(returning:operation())}
        }
    }
}

@MainActor
final class PlaybackRetirementFence {
    private var pending=0
    private var waiters:[CheckedContinuation<Void,Never>]=[]
    var isIdle:Bool { pending == 0 }
    func begin() { pending += 1 }
    func finish() {
        guard pending > 0 else { return }
        pending -= 1
        guard pending == 0 else { return }
        let ready=waiters
        waiters.removeAll(keepingCapacity:true)
        for waiter in ready { waiter.resume() }
    }
    func wait() async {
        guard pending > 0 else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
