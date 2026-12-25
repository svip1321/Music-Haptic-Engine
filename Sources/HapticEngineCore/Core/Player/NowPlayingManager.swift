import Combine
import Foundation
import MediaPlayer
import UIKit

/// Metadata is published as one transaction with the selected song's cover.
/// Never pair an old song's cover with a different recording's title.
enum NowPlayingArtworkHandoffPolicy {
    static func url(candidate: URL?, prepared: URL?, previous: URL?, sameTrack: Bool) -> URL? {
        sameTrack ? (candidate ?? prepared ?? previous) : (prepared ?? candidate)
    }
    enum InitialArtwork: Equatable { case target, retainedSameTrack, placeholder }
    static func initial(hasTarget: Bool, hasPrevious: Bool, sameTrack: Bool) -> InitialArtwork {
        if hasTarget { return .target }
        if sameTrack && hasPrevious { return .retainedSameTrack }
        return .placeholder
    }
    /// Look ahead in the actual queue, including play-next priority and repeat
    /// wraparound; also warm the previous item. Bounded work, no queue mutation.
    static func targets(queue: [Track], currentIndex: Int, inserted: [Track],
                        repeatAll: Bool, current: Track?) -> [Track] {
        let next = PlaybackQueuePlan.next(queue:queue,currentIndex:currentIndex,inserted:inserted,
                                          repeatAll:repeatAll,limit:3).map(\.track)
        var result = next
        if let previous = PlaybackAdvancePlan.previousIndex(queueCount:queue.count,
                        currentIndex:currentIndex,repeatMode:repeatAll ? .all : .off),
           queue.indices.contains(previous) { result.append(queue[previous]) }
        if let current { result.append(current) }
        var seen = Set<MusicAlignmentTrackKey>()
        return result.filter { seen.insert(MusicAlignmentTrackKey($0)).inserted }
    }
}

/// System Now Playing integration: media keys, Control Center, lock-screen metadata.
@MainActor
final class NowPlayingManager {
    static let shared = NowPlayingManager()

    private weak var player: PlayerService?
    private var artworkTask: Task<Void, Never>?
    private var artworkRevision = UUID()
    private var requestedArtworkURL: URL?
    private struct PreparedArtwork {
        let url: URL
        let image: PlatformImage
    }
    private var preparedArtwork: [MusicAlignmentTrackKey: PreparedArtwork] = [:]
    private var warmKeys: [MusicAlignmentTrackKey] = []
    private var warmTask: Task<Void,Never>?
    private var warmRevision = UUID()
    private lazy var placeholderArtwork: MPMediaItemArtwork = {
        // Always publish an actual image, even for a recording without any
        // cover. Previous-song artwork is never reused for a different song.
        let image = UIImage(named:"HapticEngineEmptyArtwork") ?? UIGraphicsImageRenderer(size:CGSize(width:160,height:160)).image { context in
            UIColor(white:0.22,alpha:1).setFill()
            context.fill(CGRect(x:0,y:0,width:160,height:160))
            if let note = UIImage(systemName:"music.note")?.withTintColor(.white,renderingMode:.alwaysOriginal) {
                note.draw(in:CGRect(x:53,y:48,width:54,height:64))
            }
        }
        return MPMediaItemArtwork(boundsSize:image.size) { _ in image }
    }()
    private var playbackStateCancellables: Set<AnyCancellable> = []
    private var info: [String: Any] = [:]
    private var trackIdentity: (provider: MusicProvider, id: Int)?
    private var nativeRecordingISRC: String?
    private var customMusicHapticsEnabled = false

    private init() {}

    func attach(to player: PlayerService) {
        guard self.player !== player else { return }
        self.player = player
        playbackStateCancellables.removeAll()
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            player.setTransportPlayback(true)
            return .success
        }
        center.pauseCommand.addTarget { [weak player] _ in
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            player.setTransportPlayback(false)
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

        center.likeCommand.isEnabled = false
        center.dislikeCommand.isEnabled = false
        center.bookmarkCommand.isEnabled = false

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

        player.$shuffleEnabled
            .removeDuplicates()
            .sink { enabled in
                center.changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
            }
            .store(in: &playbackStateCancellables)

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

        let queueChanges: [AnyPublisher<Void,Never>] = [
            player.$queue.map { _ in () }.eraseToAnyPublisher(),
            player.$shuffledQueue.map { _ in () }.eraseToAnyPublisher(),
            player.$playNextList.map { _ in () }.eraseToAnyPublisher(),
            player.$currentIndex.map { _ in () }.eraseToAnyPublisher(),
            player.$shuffleEnabled.map { _ in () }.eraseToAnyPublisher(),
            player.$repeatMode.map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(queueChanges)
            .debounce(for:.milliseconds(120),scheduler:DispatchQueue.main)
            .sink { [weak self] _ in self?.prepareUpcomingArtwork() }
            .store(in:&playbackStateCancellables)
        NotificationCenter.default.publisher(for:.manualTrackArtworkChanged)
            .merge(with:NotificationCenter.default.publisher(for:.localAutomaticArtworkChanged))
            .receive(on:DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.preparedArtwork.removeAll()
                self.warmKeys = []
                self.prepareUpcomingArtwork()
            }
            .store(in:&playbackStateCancellables)
    }

    private func coverURL(for track:Track) -> URL? {
        // The home/queue rows already resolve local and manually matched
        // artwork. Use that resident identity before falling back to a URL.
        let address=ManualTrackArtwork.cachedAddress(for:track)?.absoluteString
            ?? LocalArtworkStorage.rebased(track.album.picUrl)?.absoluteString
            ?? LocalMusicLibrary.shared.cachedArtworkAddress(for:track)
            ?? track.album.picUrl
        return address?.resizedImageURL(1024)
    }

    private func residentImage(for url:URL) -> PlatformImage? {
        if let exact=ImageCache.shared.cachedImage(for:url) { return exact }
        let source=url.imageSourceURL
        if let resident=ImageCache.shared.cachedImage(for:source) { return resident }
        // Home and queue may have loaded a smaller version of exactly this
        // cover. Present it in the same metadata write without waiting for 1K.
        for size in [768,512,384,256,192,160,128,96] {
            if let variant=source.absoluteString.resizedImageURL(size),
               let image=ImageCache.shared.cachedImage(for:variant) { return image }
        }
        return nil
    }

    private func makeMediaArtwork(_ image:PlatformImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize:image.size) { _ in image }
    }

    private func prepareUpcomingArtwork() {
        guard let player else { return }
        let tracks=NowPlayingArtworkHandoffPolicy.targets(
            queue:player.activeQueue,currentIndex:player.currentIndex,inserted:player.playNextList,
            repeatAll:player.repeatMode == .all,current:player.currentTrack)
        let keys=tracks.map(MusicAlignmentTrackKey.init)
        guard keys != warmKeys else { return }
        warmKeys=keys
        warmTask?.cancel()
        let revision=UUID();warmRevision=revision
        // Retain only the bounded neighborhood and the current cover, so it
        // remains immediately available on a fast previous/next tap.
        let keep=Set(keys)
        preparedArtwork=preparedArtwork.filter { keep.contains($0.key) }
        warmTask=Task { [weak self] in
            for track in tracks {
                guard let self,!Task.isCancelled,self.warmRevision==revision else { return }
                let key=MusicAlignmentTrackKey(track)
                if self.preparedArtwork[key] != nil { continue }
                let manual=await ManualTrackArtwork.saved(for:track)
                guard !Task.isCancelled,self.warmRevision==revision else { return }
                let address:String?
                if let manual { address=manual.absoluteString }
                else if let known=LocalArtworkStorage.rebased(track.album.picUrl) { address=known.absoluteString }
                else { address=await LocalMusicLibrary.shared.artwork(for:track.withArtwork(nil)) }
                guard !Task.isCancelled,self.warmRevision==revision,
                      let url=address?.resizedImageURL(1024),url.isFileURL else { continue }
                guard let image=await ImageCache.shared.image(for:url),
                      !Task.isCancelled,self.warmRevision==revision else { continue }
                self.preparedArtwork[key]=PreparedArtwork(url:url,image:image)
                // If a very rapid skip reached this item while warming,
                // replace only its placeholder, never another track's image.
                if self.player?.currentTrack.map(MusicAlignmentTrackKey.init)==key,
                   self.trackIdentity?.id==track.id,self.trackIdentity?.provider==track.provider,
                   self.requestedArtworkURL == nil {
                    self.requestedArtworkURL=url
                    self.info[MPMediaItemPropertyArtwork]=self.makeMediaArtwork(image)
                    MPNowPlayingInfoCenter.default().nowPlayingInfo=self.info
                }
            }
        }
    }

    func updateMetadata(for track: Track, duration: TimeInterval) {
        let sameTrack = trackIdentity.map { $0.id == track.id && $0.provider == track.provider } == true
        let previous = info
        let previousURL = requestedArtworkURL
        let prepared=preparedArtwork[MusicAlignmentTrackKey(track)]
        let url=NowPlayingArtworkHandoffPolicy.url(candidate:coverURL(for:track),
                    prepared:prepared?.url,previous:previousURL,sameTrack:sameTrack)
        let preparedImage=prepared.flatMap { item in item.url==url ? item.image : nil }
        let ready=preparedImage ?? url.flatMap(residentImage(for:))
        let priorArtwork=previous[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
        let artwork:MPMediaItemArtwork
        if sameTrack, previousURL==url, let priorArtwork, priorArtwork !== placeholderArtwork {
            // Repeated duration callbacks must not create a fresh artwork
            // object and animate a cover that is already displayed.
            artwork=priorArtwork
        } else {
            switch NowPlayingArtworkHandoffPolicy.initial(hasTarget:ready != nil,hasPrevious:priorArtwork != nil,sameTrack:sameTrack) {
            case .target: artwork=makeMediaArtwork(ready!)
            case .retainedSameTrack: artwork=priorArtwork!
            case .placeholder: artwork=placeholderArtwork
            }
        }
        let position = sameTrack ? (player?.livePlaybackTime ?? 0) : 0
        let rate = sameTrack ? (player?.systemNowPlayingRate ?? 0) : 0
        if !sameTrack { nativeRecordingISRC = nil }
        trackIdentity = (track.provider, track.id)
        info = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artistNames,
            MPMediaItemPropertyAlbumTitle: track.album.name,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPMediaItemPropertyArtwork: artwork
        ]
        applyNativeRecordingISRC()
        // The lock screen never observes a metadata dictionary with its artwork
        // key briefly removed. Prepared artwork is published with the title.
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        prepareUpcomingArtwork()
        // Duration-only callbacks keep the current image; only a changed
        // request restarts loading.
        if sameTrack && url==previousURL { return }
        requestedArtworkURL=url
        artworkTask?.cancel();artworkTask=nil
        let revision=UUID();artworkRevision=revision
        guard let url else { return }
        if let image=preparedImage ?? ImageCache.shared.cachedImage(for:url) {
            preparedArtwork[MusicAlignmentTrackKey(track)]=PreparedArtwork(url:url,image:image)
            return
        }
        artworkTask=Task { [weak self] in
            let apply:ImageCache.CachedImageHandler = { [weak self] image in
                guard let self,self.artworkRevision==revision,!Task.isCancelled,
                      self.trackIdentity?.id==track.id,self.trackIdentity?.provider==track.provider else { return }
                self.info[MPMediaItemPropertyArtwork]=self.makeMediaArtwork(image)
                self.preparedArtwork[MusicAlignmentTrackKey(track)]=PreparedArtwork(url:url,image:image)
                MPNowPlayingInfoCenter.default().nowPlayingInfo=self.info
            }
            if let image=await ImageCache.shared.image(for:url,onCachedImage:apply) { apply(image) }
        }
    }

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

    func updateElapsed(_ elapsed: TimeInterval, rate: Double) {
        guard !info.isEmpty else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        artworkTask?.cancel()
        artworkTask = nil
        warmTask?.cancel(); warmTask=nil; warmKeys=[]; warmRevision=UUID(); preparedArtwork.removeAll()
        artworkRevision = UUID()
        requestedArtworkURL = nil
        info = [:]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        trackIdentity = nil
        nativeRecordingISRC = nil
    }
}
