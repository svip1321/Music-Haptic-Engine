import Combine
import Foundation
import MediaPlayer

/// System Now Playing integration: media keys, Control Center, lock-screen metadata.
@MainActor
final class NowPlayingManager {
    static let shared = NowPlayingManager()

    private weak var player: PlayerService?
    private var artworkTask: Task<Void, Never>?
    private var artworkRevision = UUID()
    #if os(iOS)
    private var requestedArtworkURL: URL?
    #endif
    private var playbackStateCancellables: Set<AnyCancellable> = []
    private var info: [String: Any] = [:]
    #if os(iOS)
    private var trackIdentity: (provider: MusicProvider, id: Int)?
    private var pendingLikeTracks: Set<Int> = []
    private var nativeRecordingISRC: String?
    private var customMusicHapticsEnabled = false
    #endif

    private init() {}

    func attach(to player: PlayerService) {
        guard self.player !== player else { return }
        self.player = player
        playbackStateCancellables.removeAll()
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            #if os(iOS)
            player.setTransportPlayback(true)
            #else
            if !player.isPlaying { player.togglePlayPause() }
            #endif
            return .success
        }
        center.pauseCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            #if os(iOS)
            player.setTransportPlayback(false)
            #else
            if player.isPlaying { player.togglePlayPause() }
            #endif
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            player.togglePlayPause()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            player.next()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            player.previous()
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            player?.seek(to: event.positionTime)
            return .success
        }

        // Like feedback (Control Center long-press / CarPlay; isActive = hearted)
        center.likeCommand.isEnabled = true
        center.likeCommand.localizedTitle = HapticL10n.string( "喜欢")
        center.likeCommand.localizedShortTitle = HapticL10n.string( "喜欢")
        center.likeCommand.addTarget { [weak self, weak player] event in
            guard let track = player?.currentTrack else { return .noActionableNowPlayingItem }
            #if os(iOS)
            guard let self, track.provider.supportsFavoriteChanges,
                  AccountStore.shared.isLoggedIn(on: track.provider) else { return .commandFailed }
            guard self.pendingLikeTracks.insert(track.id).inserted else { return .commandFailed }
            let existing = AggregateMode.shared.likedIDs(of: track.provider).contains(track.id)
            let desired = (event as? MPFeedbackCommandEvent).map { !$0.isNegative } ?? !existing
            let accountID = AggregateMode.shared.userID(of: track.provider)
            Task { @MainActor in
                defer {
                    self.pendingLikeTracks.remove(track.id)
                    self.refreshLikeState()
                }
                guard accountID != nil, accountID == AggregateMode.shared.userID(of: track.provider) else { return }
                if desired != existing {
                    await AccountStore.shared.toggleLike(trackID: track.id, on: track.provider)
                }
            }
            #else
            Task { @MainActor in
                await AccountStore.shared.toggleLike(trackID: track.id)
                NowPlayingManager.shared.refreshLikeState()
            }
            #endif
            return .success
        }

        // NB: we deliberately do NOT register skipForward/skipBackward (±15s).
        // Enabling those commands makes iOS show "back 15s / forward 15s" on the
        // lock screen and Dynamic Island *instead of* previous/next track — a
        // podcast-style layout that's wrong for a music player and hid the
        // skip-track buttons (#83, #87). Previous/next above stay the system
        // media buttons everywhere, including CarPlay.

        // Shuffle / Repeat — backs the shuffle and repeat buttons on the CarPlay Now Playing screen.
        center.changeShuffleModeCommand.addTarget { [weak player] event in
            guard let player,
                  let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let wantOn = event.shuffleType != .off
            if player.shuffleEnabled != wantOn { player.toggleShuffle() }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak player] event in
            guard let player,
                  let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            // MPRepeatType: .off / .one / .all → RepeatMode: .off / .one / .all
            let target: RepeatMode? = switch event.repeatType {
                case .off:  .off
                case .one:  .one
                case .all:  .all
                default:    nil
            }
            if let target, player.repeatMode != target { player.repeatMode = target }
            return .success
        }

        #if os(macOS)
        // Shuffle is one of the queue orders on macOS (`shuffleEnabled` is
        // derived), so observe the order and map it back to on/off.
        player.$queueOrder
            .map { $0 == .shuffled }
            .removeDuplicates()
            .sink { enabled in
                center.changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
            }
            .store(in: &playbackStateCancellables)
        #else
        player.$shuffleEnabled
            .removeDuplicates()
            .sink { enabled in
                center.changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
            }
            .store(in: &playbackStateCancellables)
        #endif

        player.$repeatMode
            .removeDuplicates()
            .sink { mode in
                center.changeRepeatModeCommand.currentRepeatType = switch mode {
                case .off: .off
                case .one: .one
                case .all: .all
                }
            }
            .store(in: &playbackStateCancellables)
    }

    /// Reflects the current track's hearted state on the like command.
    func refreshLikeState() {
        guard let track = player?.currentTrack else {
            MPRemoteCommandCenter.shared().likeCommand.isActive = false
            return
        }
        #if os(iOS)
        MPRemoteCommandCenter.shared().likeCommand.isActive =
            AggregateMode.shared.likedIDs(of: track.provider).contains(track.id)
        #else
        MPRemoteCommandCenter.shared().likeCommand.isActive =
            AccountStore.shared.isLiked(track.id)
        #endif
    }

    func updateMetadata(for track: Track, duration: TimeInterval) {
        #if os(iOS)
        let sameTrack = trackIdentity.map { $0.id == track.id && $0.provider == track.provider } == true
        let previous = info
        let position = sameTrack ? (player?.livePlaybackTime ?? 0) : 0
        let rate = sameTrack ? (player?.systemNowPlayingRate ?? 0) : 0
        if !sameTrack { nativeRecordingISRC = nil }
        trackIdentity = (track.provider, track.id)
        #else
        let position = 0.0
        let rate = 1.0
        #endif
        info = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artistNames,
            MPMediaItemPropertyAlbumTitle: track.album.name,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            // Declare the session as audio so system surfaces treat it as a
            // complete now-playing app (best-effort hardening for #36/#40).
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        #if os(iOS)
        if sameTrack { info[MPMediaItemPropertyArtwork] = previous[MPMediaItemPropertyArtwork] }
        applyNativeRecordingISRC()
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .playing
        #endif
        refreshLikeState()
        // A local track can receive its matched cover after metadata has
        // already been published. A duration-only callback from the original
        // track must not clear or cancel the newer, enriched artwork.
        let candidate = track.album.picUrl?.resizedImageURL(1024)
        #if os(iOS)
        let url = candidate ?? (sameTrack ? requestedArtworkURL : nil)
        if sameTrack && url == requestedArtworkURL { return }
        requestedArtworkURL = url
        #else
        let url = candidate
        #endif
        artworkTask?.cancel()
        artworkTask = nil
        let revision = UUID()
        artworkRevision = revision
        guard let url else { return }
        artworkTask = Task { [weak self] in
            let apply: ImageCache.CachedImageHandler = { [weak self] image in
                guard let self, self.artworkRevision == revision, !Task.isCancelled else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = self.info
            }
            if let image = await ImageCache.shared.image(for: url, onCachedImage: apply) {
                apply(image)
            }
        }
    }

    #if os(iOS)
    func setCustomMusicHapticsEnabled(_ enabled: Bool) {
        guard customMusicHapticsEnabled != enabled else { return }
        customMusicHapticsEnabled = enabled
        applyNativeRecordingISRC()
        if !info.isEmpty { MPNowPlayingInfoCenter.default().nowPlayingInfo = info }
    }

    func updateNativeRecordingISRC(_ value: String?) {
        guard nativeRecordingISRC != value else { return }
        nativeRecordingISRC = value
        applyNativeRecordingISRC()
        if !info.isEmpty { MPNowPlayingInfoCenter.default().nowPlayingInfo = info }
    }

    private func applyNativeRecordingISRC() {
        guard #available(iOS 18, *), !info.isEmpty else { return }
        info[MPNowPlayingInfoPropertyInternationalStandardRecordingCode] =
            customMusicHapticsEnabled ? nil : nativeRecordingISRC
    }
    #endif

    func updateElapsed(_ elapsed: TimeInterval, rate: Double) {
        guard !info.isEmpty else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = rate > 0 ? .playing : .paused
        #endif
    }

    func clear() {
        artworkTask?.cancel()
        artworkTask = nil
        artworkRevision = UUID()
        #if os(iOS)
        requestedArtworkURL = nil
        #endif
        info = [:]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(iOS)
        trackIdentity = nil
        nativeRecordingISRC = nil
        #else
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
        MPRemoteCommandCenter.shared().likeCommand.isActive = false
    }
}
