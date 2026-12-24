import SwiftUI
import Combine
#if os(iOS)
import UIKit
import QuartzCore
#endif

#if os(iOS)
// SPDX-License-Identifier: GPL-3.0-only
// Motion adapted from youshen2/MeloX at 09713edb847a0f0a3515a34f779cc630d4fe5985:
// NowPlayingMotionSpec.swift and the shared overlay in NowPlayingView.swift.
// See ThirdPartyNotices/MeloX.md for iOS 16 and renderer adaptations.
private struct PortraitLyricsUtilitySlots: Equatable {
    static let target: CGFloat = 44
    // The selected Lyrics tile is 38 points inside its 44-point hit target.
    static let lyricsTileHalf: CGFloat = 19
    // CurrentPlaybackDeviceButton pads its name and glyph 8pt on both ends.
    static let deviceTrailingPadding: CGFloat = 8
    let width: CGFloat
    let gap: CGFloat
    let hasMicSlot: Bool
    let hasAnnotationSlot: Bool

    var lyricsX: CGFloat { width - Self.target / 2 }
    var lyricsTileLeading: CGFloat { lyricsX - Self.lyricsTileHalf }
    private var paired: Bool { hasMicSlot && hasAnnotationSlot }
    private var hasSingle: Bool { hasMicSlot != hasAnnotationSlot }

    func singleX(deviceWidth: CGFloat) -> CGFloat {
        // Compare the visible content, not the left button's hit rectangle.
        let deviceTrailing = max(0, deviceWidth - Self.deviceTrailingPadding)
        return (deviceTrailing + lyricsTileLeading) / 2
    }

    func annotationX(deviceWidth: CGFloat) -> CGFloat {
        paired ? lyricsX - (Self.target + gap) : singleX(deviceWidth: deviceWidth)
    }

    func micX(deviceWidth: CGFloat) -> CGFloat {
        paired ? lyricsX - 2 * (Self.target + gap) : singleX(deviceWidth: deviceWidth)
    }

    var deviceMaxWidth: CGFloat {
        if paired { return max(Self.target, micX(deviceWidth: 0) - Self.target / 2 - gap) }
        if hasSingle {
            // Keep both 44-point touch targets apart even with a long route
            // name, while giving it substantially more room than centering
            // the middle button against the entire screen.
            return max(Self.target, lyricsTileLeading - Self.target - 2 * max(gap, 12))
        }
        return max(Self.target, lyricsX - Self.target / 2 - gap)
    }
}

private struct PortraitLyricsUtilityLayout: Layout {
    let gap: CGFloat
    let hasOptionalItem: Bool
    var pairProgress: CGFloat

    // A Boolean layout change snaps its calculated frames on newer iOS.
    // Give the layout a real interpolation value for a late verified mic.
    var animatableData: CGFloat {
        get { pairProgress }
        set { pairProgress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? PortraitLyricsUtilitySlots.target)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let target = PortraitLyricsUtilitySlots.target
        let pair = PortraitLyricsUtilitySlots(width: bounds.width, gap: gap, hasMicSlot: true, hasAnnotationSlot: true)
        let single = PortraitLyricsUtilitySlots(width: bounds.width, gap: gap,
                                                 hasMicSlot: hasOptionalItem, hasAnnotationSlot: false)
        let progress = min(1, max(0, pairProgress))
        func blend(_ start: CGFloat, _ end: CGFloat) -> CGFloat { start + (end - start) * progress }
        let limit = blend(single.deviceMaxWidth, pair.deviceMaxWidth)
        let device = subviews[0].sizeThatFits(.init(width: limit, height: target))
        let actualWidth = min(limit, device.width)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: actualWidth, height: target))
        let middle = single.singleX(deviceWidth: actualWidth)
        let positions = [blend(middle, pair.micX(deviceWidth: actualWidth)),
                         blend(middle, pair.annotationX(deviceWidth: actualWidth)), pair.lyricsX]
        for (index, x) in positions.enumerated() {
            subviews[index + 1].place(at: CGPoint(x: bounds.minX + x, y: bounds.midY), anchor: .center,
                                     proposal: .init(width: target, height: target))
        }
    }
}

private enum PortraitPageMotion {
    static func artwork(reduced: Bool) -> Animation? {
        guard !reduced else { return nil }
        return smooth(duration: 0.30)
    }

    static func lyricsSpatial(reduced: Bool) -> Animation? {
        guard !reduced else { return nil }
        return .interpolatingSpring(mass: 1, stiffness: 350, damping: 40, initialVelocity: 0)
    }

    static func opacity(reduced: Bool) -> Animation? {
        reduced ? nil : .timingCurve(0.42, 0, 0.58, 1, duration: 0.18)
    }

    static func header(presented: Bool, reduced: Bool) -> Animation? {
        guard !reduced else { return nil }
        // Let the large metadata clear before revealing the compact header.
        return smooth(duration: presented ? 0.21 : 0.20).delay(presented ? 0.17 : 0)
    }

    static func smooth(duration: Double) -> Animation {
        if #available(iOS 17, *) { return .smooth(duration: duration) }
        // No-bounce spring fallback for the physical iPad on iPadOS 16.
        return .spring(response: duration, dampingFraction: 1)
    }
}
#endif

/// Immersive full-window now-playing page: artwork-driven flowing backdrop,
/// large artwork on the left, big synced lyrics on the right.
struct NowPlayingView: View {
    let onOpenDestination: (Destination) -> Void
    let backgroundColorScheme: ColorScheme

    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    #if os(macOS)
    @EnvironmentObject private var artworkStore: NowPlayingArtworkStore
    #endif
    #if os(iOS)
    @Environment(\.nowPlayingLyricsTouchLock) private var lyricsTouchLock
    @Environment(\.dismissNowPlayingAction) private var dismissNowPlayingAction
    @Environment(\.dismissNowPlayingThenAction) private var dismissNowPlayingThenAction
    #endif

    @Environment(\.accessibilityReduceMotion) private var reducePlayerMotion
    // A (original foreign-language track) is the new initial preference.
    // This dedicated key adopts that default once on upgrade, then keeps the user's manual choices.
    @AppStorage("player.lyricsLanguageMode.v2") private var preferredLyricsLanguageMode = LyricsLanguageMode.foreign
    @State private var lyricsLanguages = LyricsLanguageDisplayPlan(lines: [])

    @ScaledMetric(relativeTo: .title3) private var iPadMetadataHeight: CGFloat = 56
    #if os(iOS)
    // Restore the last explicit lyric/artwork choice across presentations and launches.
    @AppStorage("player.singleColumnLyricsVisible") private var showsSingleColumnLyrics = true
    @State private var loadedArtwork = CachedImageState()
    @State private var loadedArtworkColors: ArtworkColors = .fallback
    @State private var loadedArtworkKey: String?
    private struct DeferredArtwork {
        let image: PlatformImage?
        let url: URL?
        let key: String?
    }
    @State private var deferredArtwork: DeferredArtwork?
    @State private var artworkCommitFrozen = false
    @State private var artworkResumeID: UUID?
    @State private var portraitLyricsEntrancePresented = true
    @State private var portraitLyricsEntranceStartedAt: ContinuousClock.Instant?
    @State private var portraitLyricsExitStartedAt: ContinuousClock.Instant?
    @State private var portraitPreparedLyricsTrackID: Int?
    @State private var portraitArtworkPageFrame: CGRect = .zero
    @State private var portraitControlsCollapsed = false
    @State private var portraitControlsHeight: CGFloat = 320
    @State private var portraitControlsActivityGeneration = 0
    @State private var portraitControlsInteractionActive = false
    @State private var portraitSingInteractionActive = false
    @State private var lyricsClockOwner = UUID()
    @Environment(\.nowPlayingFluidPresented) private var playerSurfacePresented
    /// The page kept behind the large artwork. Closing a panel to the artwork
    /// keeps that panel until its exit finishes; only then do the lyrics load
    /// behind the artwork, so no switch ever passes through them.
    @State private var portraitPageBehindArtwork: NowPlayingContentPage = .lyrics
    /// The artwork state before the current update; onChange refreshes it
    /// after the render, so a switch away from the artwork still reads true.
    @State private var portraitArtworkWasShown = false
    @Environment(\.accessibilityVoiceOverEnabled) private var playerVoiceOverEnabled
    #endif
    @State private var showLyricsOnMobile = false
    private enum IPadPanel { case lyrics, queue, comments }
    @State private var iPadPanel: IPadPanel = .lyrics
    @State private var iPadComments: SongCommentsStore?
    @State private var playlistTrack: Track?

    var body: some View {
        GeometryReader { geo in
            #if os(iOS)
            let lyricsVisible = usesPortraitLyricsInterface &&
                (!usesPortraitLayout(size: geo.size) ||
                    (!portraitShowsArtwork && portraitLyricsEntrancePresented))
            #endif
            ZStack {
                #if os(iOS)
                NowPlayingTouchShield()
                    .ignoresSafeArea()
                #endif
                #if os(iOS)
                backdrop()
                #else
                backdrop()
                #endif

                #if os(iOS)
                if usesPortraitLayout(size: geo.size) {
                    portraitLayout(size: geo.size)
                } else {
                    regularLayout(size: geo.size)
                }
                #else
                if geo.size.width < WindowLayout.singleColumnPlayerWidth {
                    compactLayout(size: geo.size)
                } else {
                    regularLayout(size: geo.size)
                }
                #endif
            }
            // Pin to the screen width so an intrinsically-wide child can never
            // stretch the ZStack and push the corner overlays off-screen.
            .frame(width: geo.size.width)
            .environment(\.playlistPanelSelected, playlistTrack != nil)
            #if os(iOS)
            .onAppear { player.setNowPlayingLyricsVisible(lyricsVisible && playerSurfacePresented, owner: lyricsClockOwner) }
            .onChange(of: lyricsVisible && playerSurfacePresented) { visible in
                player.setNowPlayingLyricsVisible(visible, owner: lyricsClockOwner)
            }
            .onDisappear { player.setNowPlayingLyricsVisible(false, owner: lyricsClockOwner) }
            #endif
            #if os(macOS)
            .overlay(alignment: .top) {
                DesktopPlayerHandle(close: close)
                    .padding(.top, NowPlayingSplitGeometry.verticalInset(height: geo.size.height))
            }
            #endif

        }
        #if os(iOS)
        // Only the media surface uses dark ink context. Never publish a
        // window/presentation theme from the player or its menu.
        .environment(\.colorScheme, .dark)
        #else
        .environment(\.colorScheme, .dark)
        #endif
        #if os(iOS)
        .modifier(OfflinePlaybackAlert(player: player, onDownloads: { openTrackDestination(.downloaded) },
            enabled: player.showNowPlaying && !lyricsTouchLocked))
        .modifier(MeteredDownloadAlert(enabled: player.showNowPlaying && !lyricsTouchLocked))
        #endif
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            artworkResumeID = nil
            artworkCommitFrozen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            artworkResumeID = UUID()
        }
        .task(id: artworkResumeID) {
            guard let token = artworkResumeID else { return }
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            guard !Task.isCancelled, artworkResumeID == token,
                  UIApplication.shared.applicationState == .active else { return }
            artworkCommitFrozen = false
            if let deferred = deferredArtwork {
                deferredArtwork = nil
                if deferred.url == currentArtworkURL { commitArtwork(deferred) }
            }
        }
        .task(id: currentArtworkURL) {
            await loadArtwork()
        }
        .task(id: player.currentTrack?.id) {
            await player.loadCurrentLyricsIfNeeded()
        }
        #endif
        .onAppear { refreshLyricsLanguages() }
        .onChange(of: player.lyrics) { _ in refreshLyricsLanguages() }
        .onChange(of: player.currentTrack?.id) { _ in
            if playlistTrack != nil { playlistTrack = player.currentTrack }
            iPadComments = iPadPanel == .comments
                ? player.currentTrack.map { SongCommentsStore(trackID: $0.id) } : nil
        }
        #if os(macOS)
        .onExitCommand {
            close()
        }
        #endif
    }

    private var hasLyricsColumn: Bool {
        if let lyrics = player.lyrics, !lyrics.isEmpty { return true }
        return player.lyrics == nil // still loading — keep layout stable
    }

    private func close() {
        #if os(iOS)
        if let dismissNowPlayingAction {
            dismissNowPlayingAction()
        } else {
            withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = false
            }
        }
        #else
        player.showNowPlaying = false
        #endif
    }

    private func openTrackDestination(_ destination: Destination) {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad,
           player.showNowPlaying,
           let dismissThen = dismissNowPlayingThenAction {
            dismissThen.perform { onOpenDestination(destination) }
            return
        }
        #endif
        onOpenDestination(destination)
    }

    // MARK: - Backdrop

    private var artworkImage: PlatformImage? {
        #if os(macOS)
        artworkStore.artwork
        #else
        // First presentation of a resident cover should not start with a
        // different palette while an asynchronous cache lookup runs.
        if let image=loadedArtwork.image(for:loadedArtwork.url) { return image }
        if let url=currentArtworkURL { return ImageCache.shared.cachedImage(for:url) }
        return nil
        #endif
    }

    private var colors: ArtworkColors {
        #if os(macOS)
        artworkStore.colors
        #else
        if loadedArtwork.url != nil { return loadedArtworkColors }
        if let image=artworkImage,let key=player.currentTrack?.album.picUrl {
            return ArtworkPalette.extract(from:image,cacheKey:key)
        }
        return .fallback
        #endif
    }

    private func backdrop() -> some View {
        #if os(iOS)
        let key = loadedArtworkKey ?? (artworkImage != nil ? player.currentTrack?.album.picUrl : nil)
        #else
        let key = player.currentTrack?.album.picUrl
        #endif
        return NowPlayingFluidBackground(artwork: artworkImage, artworkKey: key,
                                  colors: colors, playing: player.isPlaying)
            .environment(\.colorScheme, backgroundColorScheme)
    }

    #if os(iOS)
    private var currentArtworkURL: URL? {
        player.currentTrack?.album.picUrl?.resizedImageURL(1536)
    }
    private var displayedArtworkURL:URL? {
        loadedArtwork.url ?? (artworkImage != nil ? currentArtworkURL : nil)
    }

    private func loadArtwork() async {
        guard let urlString = player.currentTrack?.album.picUrl,
              let url = currentArtworkURL else {
            queueArtwork(.init(image: nil, url: nil, key: nil))
            return
        }
        // Hold the last displayed cover while the current one loads. A cancelled
        // request is never allowed to replace it with an intervening song.
        let image = await ImageCache.shared.image(for: url) { preview in
            applyArtwork(preview, for: url, cacheKey: urlString)
        }
        if let image { applyArtwork(image, for: url, cacheKey: urlString) }
        else if !Task.isCancelled, currentArtworkURL == url, loadedArtwork.url != url {
            queueArtwork(.init(image: nil, url: url, key: nil))
        }
    }

    private func applyArtwork(_ image: PlatformImage, for url: URL, cacheKey: String) {
        guard !Task.isCancelled, currentArtworkURL == url else { return }
        queueArtwork(.init(image: image, url: url, key: cacheKey))
    }

    private func queueArtwork(_ update: DeferredArtwork) {
        if artworkCommitFrozen || UIApplication.shared.applicationState != .active {
            deferredArtwork = update
        } else {
            deferredArtwork = nil
            commitArtwork(update)
        }
    }

    private func commitArtwork(_ update: DeferredArtwork) {
        if let image = update.image, let url = update.url, let key = update.key {
            guard artworkImage !== image || loadedArtwork.url != url else { return }
            let palette = ArtworkPalette.extract(from: image, cacheKey: key)
            withAnimation(reducePlayerMotion ? nil : .easeInOut(duration: 0.23)) {
                loadedArtwork = CachedImageState(url: url, image: image)
                loadedArtworkKey = key
                loadedArtworkColors = palette
            }
        } else {
            guard loadedArtwork.url != nil else { return }
            withAnimation(reducePlayerMotion ? nil : .easeInOut(duration: 0.23)) {
                loadedArtwork = CachedImageState()
                loadedArtworkKey = nil
                loadedArtworkColors = .fallback
            }
        }
    }
    #endif

    // MARK: - Layouts

    /// Slider dimensions shared across devices; the iPhone also uses this spacing rhythm.
    private struct ControlMetrics {
        let scale: CGFloat
        init(width: CGFloat) { scale = min(1.15, max(0.95, width / 356)) }
        init(scale: CGFloat) { self.scale = scale }
        var progressHeight: CGFloat { 52 * scale }
        var progressGap: CGFloat { 24 * scale }
        var transportHeight: CGFloat { 82 * scale }
        var transportGap: CGFloat { 36 * scale }
        var volumeHeight: CGFloat { 32 * scale }
        var utilityGap: CGFloat { 4 * scale }
        var utilityHeight: CGFloat { 50 * scale }
        var trackHeight: CGFloat { 7 * scale }
        var totalHeight: CGFloat { 280 * scale }
    }

    private func playbackControls<Utility: View>(width: CGFloat, animated: Bool = false,
                                                 metrics: ControlMetrics? = nil,
                                                 playPauseOnly: Bool = false,
                                                 utilityOwnsMotion: Bool = false,
                                                 @ViewBuilder utility: () -> Utility) -> some View {
        let metrics = metrics ?? ControlMetrics(width: width)
        return VStack(spacing: 0) {
            controlLayer(animated: animated, offset: 180, showDelay: 0.025, hideDelay: 0.075) {
                NowPlayingScrubber(showsRemainingTime: true, rowHeight: metrics.progressHeight,
                                   trackHeight: metrics.trackHeight)
                    .allowsHitTesting(!playPauseOnly)
                    .accessibilityHidden(playPauseOnly)
            }
            Color.clear.frame(height: metrics.progressGap)
            controlLayer(animated: animated, offset: 165, showDelay: 0.05, hideDelay: 0.05) {
                PlayerTransportControls(width: width, height: metrics.transportHeight,
                                        playPauseOnly: playPauseOnly)
            }
            Color.clear.frame(height: metrics.transportGap)
            controlLayer(animated: animated, offset: 148, showDelay: 0.075, hideDelay: 0.025) {
                volumeControl(rowHeight: metrics.volumeHeight, trackHeight: metrics.trackHeight)
                    .allowsHitTesting(!playPauseOnly)
                    .accessibilityHidden(playPauseOnly)
            }
            Color.clear.frame(height: metrics.utilityGap)
            controlLayer(animated: animated && !utilityOwnsMotion, offset: 128, showDelay: 0.10, hideDelay: 0) {
                utility().frame(height: metrics.utilityHeight)
                    .allowsHitTesting(!playPauseOnly)
                    .accessibilityHidden(playPauseOnly)
            }
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func controlLayer<Content: View>(animated: Bool, offset: CGFloat,
                                             showDelay: Double, hideDelay: Double,
                                             @ViewBuilder content: () -> Content) -> some View {
        #if os(iOS)
        if animated {
            portraitControlLayer(offset: offset, showDelay: showDelay, hideDelay: hideDelay, content: content)
        } else {
            content()
        }
        #else
        content()
        #endif
    }

    @ViewBuilder
    private func regularLayout(size: CGSize) -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            phoneRegularLayout(size: size)
        } else {
            iPadRegularLayout(size: size)
        }
        #else
        desktopRegularLayout(size: size)
        #endif
    }

    private func usesPortraitLayout(size: CGSize) -> Bool {
        #if os(iOS)
        return size.width < 600 || size.height > size.width
        #else
        return false
        #endif
    }

    #if os(iOS)
    private var phoneLyricsHeaderLock: Binding<Bool>? {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              iPadPanel == .lyrics, playlistTrack == nil else { return nil }
        return lyricsTouchLock
    }
    private var lyricsTouchLocked: Bool { lyricsTouchLock?.wrappedValue == true }
    #endif

    private func singleColumnTrackHeader(width: CGFloat) -> some View {
        HStack(spacing: 12) {
            #if os(iOS)
            portraitArtworkLink(size: 72, expanded: false)
                .allowsHitTesting(!lyricsTouchLocked)
                .accessibilityHidden(lyricsTouchLocked)
            #else
            artworkView(size: 72, cornerRadius: 12)
            #endif
            NowPlayingTrackInfoRow(
                onOpenDestination: openTrackDestination,
                largeMetadata: true,
                usesPortraitHeaderSizing: true,
                movesMoreToDeviceRow: true,
                showsMoreBesideFavorite: true,
                metadataWidth: max(0, width - 72 - 12 - (player.currentTrack == nil ? 0 : 132 + 3 * Theme.Spacing.small)),
                onAddToPlaylist: togglePlaylistPanel
            )
            #if os(iOS)
            .environment(\.nowPlayingLyricsTouchLock, phoneLyricsHeaderLock)
            #endif
            .frame(maxWidth: .infinity)
        }
        .frame(width: width)
        .frame(minHeight: max(72, iPadMetadataHeight))
        .fixedSize(horizontal: false, vertical: true)
    }

    #if os(iOS)
    /// Shared vertical composition for iPad portrait and iPhone. The viewport
    /// reuses the landscape panels while the controls keep their own space.
    private func portraitLayout(size: CGSize) -> some View {
        portraitControlsAutoHide(portraitLayoutContent(size: size), showsArtwork: portraitShowsArtwork)
    }

    private var portraitShowsArtwork: Bool {
        !showsSingleColumnLyrics && iPadPanel == .lyrics && playlistTrack == nil
    }

    /// The playback controls float over the lyrics and fade out after 3s of
    /// inactivity while playing. Shared by iPhone portrait and landscape.
    private func portraitControlsAutoHide<Content: View>(_ content: Content, showsArtwork: Bool) -> some View {
        content
            .onPreferenceChange(PortraitControlsHeightKey.self) { height in
                if height > 0 { portraitControlsHeight = height }
            }
            // Rotation swaps the layout subtree; keep the remembered collapse
            // state and only restart the idle timer. Artwork mode always shows them.
            .onAppear {
                if showsArtwork { registerPortraitControlsActivity() } else { restartPortraitControlsIdleTimer() }
            }
            .onChange(of: player.showNowPlaying) { shown in
                if shown { registerPortraitControlsActivity() }
            }
            .onChange(of: iPadPanel) { _ in registerPortraitControlsActivity() }
            .onChange(of: playlistTrack?.id) { _ in registerPortraitControlsActivity() }
            .onChange(of: usesPortraitLyricsInterface) { usesLyrics in
                // A track change clears lyrics while the next ones load; keep
                // collapsed controls hidden then. Reveal only for a song without lyrics.
                if usesLyrics || player.lyrics == nil {
                    restartPortraitControlsIdleTimer()
                } else {
                    registerPortraitControlsActivity()
                }
            }
            .onChange(of: player.currentTrack?.id) { _ in restartPortraitControlsIdleTimer() }
            .onChange(of: player.isPlaying) { _ in registerPortraitControlsActivity() }
            .onChange(of: playerVoiceOverEnabled) { _ in registerPortraitControlsActivity() }
            .task(id: portraitControlsActivityGeneration) {
                guard !showsArtwork, player.isPlaying, usesPortraitLyricsInterface, !portraitControlsCollapsed,
                      !playerVoiceOverEnabled, !portraitControlsInteractionActive,
                      !portraitSingInteractionActive else { return }
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                guard !Task.isCancelled, usesPortraitLyricsInterface else { return }
                setPortraitControlsVisible(false)
            }
    }

    private func portraitLayoutContent(size: CGSize) -> some View {
        let isNarrow = size.width < 600
        let inset: CGFloat = isNarrow ? 24 : min(72, size.width * 0.06)
        let width = max(0, min(size.width - inset * 2, 960))
        // The header and panels share the progress bar's width, as on Mac.
        let contentWidth = portraitControlsWidth(availableWidth: width)
        let showsFullControls = iPadPanel == .lyrics && playlistTrack == nil
        let showsArtwork = !showsSingleColumnLyrics && showsFullControls
        let lyricsVisible = !showsArtwork && portraitLyricsEntrancePresented
        // Lyrics, comments, queue and playlist are independent pages: the
        // artwork switches straight to a panel and back, never via the lyrics.
        let contentPage = currentContentPage
        let displayedPage = showsArtwork ? portraitPageBehindArtwork : contentPage
        let trackID = player.currentTrack?.id
        let lyricsPrepared = !showsFullControls || player.lyrics?.isEmpty != false
            || portraitPreparedLyricsTrackID == trackID
        return ZStack(alignment: .bottom) {
            // Keep the lyric viewport alive across artwork toggles. Recreating
            // its native text hosts during the transition stalls the first frames.
            VStack(spacing: isNarrow ? Theme.Spacing.small : Theme.Spacing.component) {
                singleColumnTrackHeader(width: contentWidth)
                .offset(y: showsArtwork && !reducePlayerMotion ? 40 : 0)
                .opacity(showsArtwork ? 0 : 1)
                .animation(PortraitPageMotion.header(presented: !showsArtwork, reduced: reducePlayerMotion),
                           value: showsArtwork)

                // Pages crossfade only while the panel is on screen; a page
                // chosen from the artwork is in place before the panel appears.
                playbackContentPanel(page: displayedPage,
                                     animated: !showsArtwork && !portraitArtworkWasShown)
                    .environment(\.nowPlayingLyricsPresented, !showsArtwork)
                    .environment(\.nowPlayingLyricsInitialFocusPrepared, {
                        guard player.currentTrack?.id == trackID else { return }
                        portraitPreparedLyricsTrackID = trackID
                    })
                    .environment(\.nowPlayingLyricsInterface, usesPortraitLyricsInterface ? NowPlayingLyricsInterface(
                        isVisible: !portraitControlsCollapsed,
                        bottomOverlayHeight: portraitControlsHeight,
                        onVisibilityChange: { setPortraitControlsVisible($0) },
                        onInteraction: togglePortraitControlsFromTap
                    ) : nil)
                    .padding(.bottom, usesPortraitLyricsInterface ? 0 : portraitControlsHeight)
                    // As on Mac, lyrics, comments, queue and playlist panels
                    // start at the header's leading edge with no own gutter.
                    .environment(\.nowPlayingFlushPanelEdges, true)
                    .allowsHitTesting(!lyricsTouchLocked)
                    .accessibilityHidden(lyricsTouchLocked)
                    .layoutPriority(-1)
                    .scaleEffect(!lyricsVisible && !reducePlayerMotion ? 0.90 : 1)
                    .animation(PortraitPageMotion.lyricsSpatial(reduced: reducePlayerMotion), value: lyricsVisible)
                    .opacity(lyricsVisible ? 1 : 0)
                    .animation(PortraitPageMotion.opacity(reduced: reducePlayerMotion), value: lyricsVisible)
            }
            .frame(width: contentWidth)
            .allowsHitTesting(!showsArtwork)
            .accessibilityHidden(showsArtwork)

            portraitArtworkContent(width: width)
                .offset(y: showsArtwork || reducePlayerMotion ? 0 : -300)
                .opacity(showsArtwork ? 1 : 0)
                .allowsHitTesting(showsArtwork)
                .accessibilityHidden(!showsArtwork)
                .animation(reducePlayerMotion ? nil : PortraitPageMotion.smooth(
                    duration: showsArtwork ? 0.22 : 0.16).delay(showsArtwork ? 0.14 : 0), value: showsArtwork)

            // One controls tree remains in place for both content presentations.
            Group {
                if showsFullControls {
                    portraitPlaybackControls(width: width, allowsArtwork: true,
                                             singReplacesQueue: !showsArtwork, utilityOwnsMotion: true)
                } else {
                    portraitUtilityBar(allowsArtwork: true)
                        .frame(width: portraitControlsWidth(availableWidth: width),
                               height: ControlMetrics(width: portraitControlsWidth(availableWidth: width)).utilityHeight)
                        .allowsHitTesting(!lyricsTouchLocked)
                        .accessibilityHidden(lyricsTouchLocked)
                }
            }
            .background {
                GeometryReader { controls in
                    Color.clear.preference(key: PortraitControlsHeightKey.self, value: controls.size.height)
                }
            }
            .allowsHitTesting(!showsFullControls || !portraitControlsCollapsed)
            .accessibilityHidden(showsFullControls && portraitControlsCollapsed)


        }
        .frame(width: width)
        .background {
            portraitArtworkContent(width: width, measuresArtwork: true)
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            portraitSharedArtwork(expanded: showsArtwork, headerLeading: (width - contentWidth) / 2)
        }
        .overlayPreferenceValue(PortraitSingButtonAnchorKey.self) { anchor in
            if let anchor {
                // Keep the verified-ready transition inside the fixed slot.
                // Already-ready songs use the same footer motion as their
                // neighbours; a late result fades without moving any control.
                GeometryReader { proxy in
                    let restingButton = proxy[anchor]
                    ZStack {
                        if player.currentTrack != nil {
                            portraitUtilityItem(animated: true) {
                                MusicSingControl(buttonBounds: restingButton, level: player.singVocalLevel,
                                                 setLevel: { player.setSingVocalLevel($0) },
                                                 available: player.singingControlReady,
                                                 interactionEnabled: player.singingControlReady && !lyricsTouchLocked,
                                                 interactionChanged: { active in
                                    portraitSingInteractionActive = active
                                    if active { registerPortraitControlsActivity() }
                                    else { restartPortraitControlsIdleTimer() }
                                })
                                .id(trackID)
                                .coordinateSpace(name: MusicSingControl.coordinateSpace)
                            }
                            .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .animation(reducePlayerMotion || portraitControlsCollapsed ? nil : .easeOut(duration: 0.20),
                               value: player.singingControlReady)
                }
                .allowsHitTesting(player.singingControlReady && !portraitControlsCollapsed && !lyricsTouchLocked)
                .accessibilityHidden(player.currentTrack == nil || portraitControlsCollapsed || lyricsTouchLocked)
            }
        }
        .coordinateSpace(name: "NowPlayingPortraitArtwork")
        .onPreferenceChange(PortraitArtworkFrameKey.self) { frame in
            guard frame.width > 0, frame.height > 0,
                  frame.minX.isFinite, frame.minY.isFinite,
                  frame.width.isFinite, frame.height.isFinite else { return }
            if abs(frame.minX - portraitArtworkPageFrame.minX) > 0.5
                || abs(frame.minY - portraitArtworkPageFrame.minY) > 0.5
                || abs(frame.width - portraitArtworkPageFrame.width) > 0.5
                || abs(frame.height - portraitArtworkPageFrame.height) > 0.5 {
                portraitArtworkPageFrame = frame
            }
        }
        .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 64 : 34)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onChange(of: contentPage) { page in
            if !showsArtwork { portraitPageBehindArtwork = page }
        }
        .onAppear { portraitArtworkWasShown = showsArtwork }
        .onChange(of: showsArtwork) { expanded in
            portraitArtworkWasShown = expanded
            registerPortraitControlsActivity()
            if !expanded { portraitPageBehindArtwork = contentPage }
            if expanded {
                portraitLyricsExitStartedAt = .now
                portraitLyricsEntrancePresented = false
                portraitLyricsEntranceStartedAt = nil
            } else {
                // Reversing an unfinished exit continues immediately.
                let reversesExit = portraitLyricsExitStartedAt.map {
                    $0.duration(to: .now) < .seconds(0.18)
                } ?? false
                portraitLyricsEntrancePresented = reversesExit || reducePlayerMotion
                portraitLyricsEntranceStartedAt = .now
            }
        }
        .task(id: showsArtwork) {
            guard showsArtwork, portraitPageBehindArtwork != .lyrics else { return }
            do { try await Task.sleep(for: .seconds(0.6)) } catch { return }
            guard showsArtwork else { return }
            portraitPageBehindArtwork = .lyrics
        }
        .task(id: PortraitLyricsEntranceID(expanded: showsArtwork, trackID: trackID, prepared: lyricsPrepared)) {
            guard !showsArtwork, !portraitLyricsEntrancePresented else { return }
            await Task.yield()
            let start = portraitLyricsEntranceStartedAt ?? .now
            let deadline = start.advanced(by: .seconds(reducePlayerMotion ? 0 : lyricsPrepared ? 0.13 : 0.35))
            do {
                let remaining = ContinuousClock.now.duration(to: deadline)
                if remaining > .zero { try await Task.sleep(for: remaining) }
                try Task.checkCancellation()
            } catch { return }
            portraitLyricsEntrancePresented = true
        }
        .accessibilityIdentifier("portraitNowPlaying")
    }

    /// Artwork occupies the space above metadata and the same playback controls.
    /// Its size follows the available height so small phones keep every control reachable.
    private func portraitArtworkContent(width: CGFloat, measuresArtwork: Bool = false) -> some View {
        GeometryReader { available in
            let controlsWidth = portraitControlsWidth(availableWidth: width)
            let metrics = ControlMetrics(width: controlsWidth)
            let controlsHeight = metrics.progressHeight + metrics.progressGap
                + metrics.transportHeight + metrics.transportGap
                + metrics.volumeHeight + metrics.utilityGap + metrics.utilityHeight
            let coverSize = max(0, min(width,
                available.size.height - controlsHeight - iPadMetadataHeight - 32))
            VStack(spacing: 0) {
                portraitArtworkLink(size: coverSize, expanded: true)
                    .background {
                        if measuresArtwork {
                            GeometryReader { geometry in
                                Color.clear.preference(key: PortraitArtworkFrameKey.self,
                                    value: geometry.frame(in: .named("NowPlayingPortraitArtwork")))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                NowPlayingTrackInfoRow(
                    onOpenDestination: openTrackDestination,
                    largeMetadata: true,
                    usesPortraitHeaderSizing: true,
                    movesMoreToDeviceRow: true,
                    showsMoreBesideFavorite: true,
                    metadataWidth: max(0, controlsWidth - portraitMetadataActionsWidth),
                    onAddToPlaylist: togglePlaylistPanel
                )
                .frame(width: controlsWidth, alignment: .leading)
                .frame(minHeight: iPadMetadataHeight)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 20)
                .padding(.bottom, 12)
                Color.clear.frame(height: controlsHeight)
                    .accessibilityHidden(true)
            }
            .frame(width: width, height: available.size.height)
        }
    }

    /// One overlay travels between the stationary artwork-page measurement and
    /// the 72pt song header; page details animate independently underneath it.
    @ViewBuilder
    private func portraitSharedArtwork(expanded: Bool, headerLeading: CGFloat) -> some View {
        if portraitArtworkPageFrame.width > 0 {
            let frame = expanded ? portraitArtworkPageFrame : CGRect(x: headerLeading, y: 0, width: 72, height: 72)
            let pausedInset = expanded && !player.isPlaying ? frame.width * (1 - 0.74) / 2 : 0
            let displayedFrame = frame.insetBy(dx: pausedInset, dy: pausedInset)
            NowPlayingPortraitArtwork(image: artworkImage, imageKey: displayedArtworkURL,
                                      isArtworkPage: expanded, isPlaying: player.isPlaying)
                .frame(width: displayedFrame.width, height: displayedFrame.height)
                .position(x: displayedFrame.midX, y: displayedFrame.midY)
                .animation(PortraitPageMotion.artwork(reduced: reducePlayerMotion), value: expanded)
                .animation(reducePlayerMotion ? nil : PortraitPageMotion.smooth(duration: 0.48),
                           value: player.isPlaying)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func portraitArtworkLink(size: CGFloat, expanded: Bool) -> some View {
        if let album = player.currentTrack?.album, album.id != 0 {
            Button {
                openTrackDestination(.album(album.id))
            } label: {
                Color.clear
                    .frame(width: size, height: size)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .noFocusRing()
            .accessibilityLabel("打开专辑：\(album.name)")
            .accessibilityIdentifier(expanded ? "portraitLargeArtwork" : "portraitSmallArtwork")
        } else {
            Color.clear.frame(width: size, height: size)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var portraitMetadataActionsWidth: CGFloat {
        player.currentTrack == nil ? 0 : 132 + 3 * Theme.Spacing.small
    }

    private var usesPortraitLyricsInterface: Bool {
        iPadPanel == .lyrics && playlistTrack == nil && player.lyrics?.isEmpty == false
    }

    private func portraitControlsWidth(availableWidth: CGFloat) -> CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad
            ? max(0, availableWidth) : max(0, min(availableWidth - 16, 420))
    }

    private func portraitPlaybackControls(width: CGFloat, allowsArtwork: Bool,
                                          metrics: ControlMetrics? = nil,
                                          singReplacesQueue: Bool = false,
                                          utilityOwnsMotion: Bool = false) -> some View {
        let controlsWidth = portraitControlsWidth(availableWidth: width)
        return playbackControls(width: controlsWidth, animated: true, metrics: metrics,
                                playPauseOnly: lyricsTouchLocked, utilityOwnsMotion: utilityOwnsMotion) {
            portraitUtilityBar(allowsArtwork: allowsArtwork, singReplacesQueue: singReplacesQueue,
                               ownsMotion: utilityOwnsMotion)
        }
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture {}
                .allowsHitTesting(!lyricsTouchLocked)
        }
        .background {
            NowPlayingControlsTouchObserver(isEnabled: !lyricsTouchLocked && !portraitControlsCollapsed) { active in
                portraitControlsInteractionActive = active
            }
        }
        .onChange(of: portraitControlsInteractionActive) { _ in
            // Cancel the pending hide on touch-down; start a fresh idle interval
            // on release (including gesture cancellation), even after a long hold.
            registerPortraitControlsActivity()
        }
    }

    private func portraitControlLayer<Content: View>(
        offset: CGFloat, showDelay: Double, hideDelay: Double,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .offset(y: portraitControlsCollapsed && !reducePlayerMotion ? offset : 0)
            .opacity(portraitControlsCollapsed ? 0 : 1)
            .animation(portraitInterfaceAnimation(duration: 0.24,
                delay: portraitControlsCollapsed ? hideDelay : showDelay), value: portraitControlsCollapsed)
    }

    private func portraitInterfaceAnimation(duration: Double, delay: Double = 0) -> Animation? {
        guard !reducePlayerMotion else { return nil }
        if #available(iOS 17, *) {
            return .smooth(duration: duration).delay(delay)
        }
        // SwiftUI's smooth spring is unavailable on the deployment target.
        return .timingCurve(0.4, 0, 0.2, 1, duration: duration).delay(delay)
    }

    private func registerPortraitControlsActivity() {
        portraitControlsActivityGeneration &+= 1
        withAnimation(portraitInterfaceAnimation(duration: 0.34)) {
            portraitControlsCollapsed = false
        }
    }

    /// Restarts the 3s idle interval without revealing collapsed controls.
    private func restartPortraitControlsIdleTimer() {
        portraitControlsActivityGeneration &+= 1
    }

    /// A tap on blank lyric space toggles the controls. Hiding by hand also
    /// works while paused; VoiceOver keeps them visible.
    private func togglePortraitControlsFromTap() {
        guard !portraitControlsCollapsed, usesPortraitLyricsInterface, !playerVoiceOverEnabled,
              !portraitControlsInteractionActive, !portraitSingInteractionActive else {
            registerPortraitControlsActivity()
            return
        }
        portraitControlsActivityGeneration &+= 1
        withAnimation(portraitInterfaceAnimation(duration: 0.34)) {
            portraitControlsCollapsed = true
        }
    }

    private func setPortraitControlsVisible(_ visible: Bool) {
        if visible {
            registerPortraitControlsActivity()
        } else {
            guard player.isPlaying, usesPortraitLyricsInterface, !playerVoiceOverEnabled,
                  !portraitControlsCollapsed, !portraitControlsInteractionActive,
                  !portraitSingInteractionActive else { return }
            portraitControlsActivityGeneration &+= 1
            withAnimation(portraitInterfaceAnimation(duration: 0.34)) {
                portraitControlsCollapsed = true
            }
        }
    }

    @ViewBuilder
    private var portraitLyricsAnnotationSlot: some View {
        if lyricsLanguages.modes.count > 1 {
            lyricsAnnotationButtonContents
        } else {
            // Reserve the slot so adjoining buttons never shift.
            Color.clear.frame(width: 44, height: 44)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func portraitUtilityItem<Content: View>(animated: Bool,
                                                    @ViewBuilder content: () -> Content) -> some View {
        controlLayer(animated: animated, offset: 128, showDelay: 0.10, hideDelay: 0, content: content)
    }

    private func portraitUtilityBar(allowsArtwork: Bool, singReplacesQueue: Bool = false,
                                    ownsMotion: Bool = false) -> some View {
        Group {
            if singReplacesQueue && UIDevice.current.userInterfaceIdiom == .phone {
                portraitLyricsUtilityBar(allowsArtwork: allowsArtwork, ownsMotion: ownsMotion)
            } else {
                HStack(spacing: 0) {
                    portraitUtilityItem(animated: ownsMotion) {
                        CurrentPlaybackDeviceButton(usesPlaybackPageDeviceIcons: true)
                    }
                    .layoutPriority(-1)
                    Spacer(minLength: 12)
                    HStack(spacing: Theme.Spacing.small) {
                        portraitUtilityItem(animated: ownsMotion) {
                            portraitLyricsAnnotationSlot
                        }
                        portraitUtilityItem(animated: ownsMotion) {
                            iPadPanelButton("list.bullet", label: "待播清单",
                                            selected: iPadPanel == .queue && playlistTrack == nil,
                                            footerGlyph: .queue) {
                                let showsLyrics = !allowsArtwork || showsSingleColumnLyrics
                                let wasShowingLyrics = showsLyrics && iPadPanel == .lyrics && playlistTrack == nil
                                let nextPanel: IPadPanel = iPadPanel == .queue && playlistTrack == nil ? .lyrics : .queue
                                let willShowLyrics = showsLyrics && nextPanel == .lyrics
                                iPadPanel = nextPanel
                                playlistTrack = nil
                                if wasShowingLyrics != willShowLyrics, player.lyrics?.isEmpty == false {
                                    animateUtilityGlyph(.lyrics, linked: true)
                                }
                            }
                        }
                        portraitUtilityItem(animated: ownsMotion) {
                            portraitLyricsToggle(allowsArtwork: allowsArtwork)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private func portraitLyricsUtilityBar(allowsArtwork: Bool, ownsMotion: Bool) -> some View {
        let target = PortraitLyricsUtilitySlots.target
        // Reserve the microphone for every loaded song. Verification changes
        // only its enabled state, never the neighbouring button positions.
        let hasMic = player.currentTrack != nil
        let hasAnnotation = lyricsLanguages.modes.count > 1
        let paired = hasMic && hasAnnotation
        let reflow: Animation? = portraitControlsCollapsed || reducePlayerMotion
            || portraitSingInteractionActive ? nil : .easeInOut(duration: 0.24)
        return PortraitLyricsUtilityLayout(gap: Theme.Spacing.small, hasOptionalItem: hasMic || hasAnnotation,
                                           pairProgress: paired ? 1 : 0) {
            portraitUtilityItem(animated: ownsMotion) {
                CurrentPlaybackDeviceButton(usesPlaybackPageDeviceIcons: true)
            }

            Color.clear.frame(width: target, height: target)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .anchorPreference(key: PortraitSingButtonAnchorKey.self, value: .bounds) { $0 }

            portraitUtilityItem(animated: ownsMotion) {
                portraitLyricsAnnotationSlot
            }

            portraitUtilityItem(animated: ownsMotion) {
                portraitLyricsToggle(allowsArtwork: allowsArtwork)
            }
        }
        .animation(reflow, value: paired)
    }

    private func portraitLyricsToggle(allowsArtwork: Bool) -> some View {
        iPadPanelButton("quote.bubble", label: "歌词",
                        selected: iPadPanel == .lyrics && playlistTrack == nil
                            && (!allowsArtwork || showsSingleColumnLyrics),
                        footerGlyph: .lyrics) {
            // Only the resident page layers animate. Do not propagate
            // a layout animation into the lyric glyphs or volume slider.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                portraitControlsCollapsed = false
            }
            if allowsArtwork {
                showsSingleColumnLyrics = iPadPanel == .lyrics && playlistTrack == nil
                    ? !showsSingleColumnLyrics : true
            }
            playlistTrack = nil
            iPadPanel = .lyrics
        }
        .accessibilityValue(iPadPanel == .lyrics && playlistTrack == nil
            && (!allowsArtwork || showsSingleColumnLyrics) ? "已显示" : "已收起")
        .accessibilityHint(allowsArtwork ? "切换歌词与大封面" : "显示歌词")
        .accessibilityIdentifier("portraitLyricsToggle")
    }

    #endif

    private var currentContentPage: NowPlayingContentPage {
        if let playlistTrack { return .playlist(playlistTrack) }
        switch iPadPanel {
        case .lyrics: return .lyrics
        case .queue: return .queue
        case .comments: return .comments
        }
    }

    private var playbackContentPanel: some View {
        playbackContentPanel(page: currentContentPage, animated: true)
    }

    /// Shows exactly one page. Only the outgoing and incoming pages take part
    /// in a switch; nothing else is mounted underneath.
    private func playbackContentPanel(page: NowPlayingContentPage, animated: Bool) -> some View {
        ZStack {
            switch page {
            case .playlist(let track):
                NowPlayingAddToPlaylistColumn(track: track) { playlistTrack = nil }
                    .id(track.id)
                    .transition(.opacity)
            case .comments:
                if let track = player.currentTrack, let comments = iPadComments,
                   comments.trackID == track.id {
                    SongCommentsColumn(track: track, model: comments)
                        .id(track.id)
                        .transition(.opacity)
                }
            case .queue:
                IOSInlinePlaybackQueueView()
                    .transition(.opacity)
            case .lyrics:
                lyricsPanelContent
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(animated ? .easeInOut(duration: 0.24) : nil, value: page)
    }

    @ViewBuilder
    private var lyricsPanelContent: some View {
        if hasLyricsColumn || player.lyrics?.isInstrumental == true {
            lyricsColumn
        } else {
            VStack(spacing: Theme.Spacing.control) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 32, weight: .light))
                Text("暂无歌词")
                    .font(.subheadline)
            }
            .foregroundStyle(.white.opacity(0.5))
        }
    }

    private func iPadRegularLayout(size: CGSize) -> some View {
        #if os(macOS)
        let allowsHidingVolume = true
        #else
        let allowsHidingVolume = false
        #endif
        // Cover, controls and gaps are solved together so tall viewports
        // scale and center the column instead of leaving a hole above the footer.
        let plan = NowPlayingSplitColumnPlan(size: size, metadataHeight: iPadMetadataHeight,
                                             allowsHidingVolume: allowsHidingVolume)
        let layout = plan.geometry
        let footerHeight = plan.footerHeight
        return HStack(spacing: 0) {
            playbackControlColumn(plan: plan, columnWidth: layout.halfWidth,
                                  onAddToPlaylist: togglePlaylistPanel)
                .frame(height: layout.contentHeight, alignment: .top)
            VStack(spacing: Theme.Spacing.small) {
                playbackContentPanel
                    .environment(\.nowPlayingFlushPanelEdges, true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                HStack {
                    Spacer(minLength: 0)
                    splitLyricsAnnotationButtons
                }
                .frame(height: footerHeight, alignment: .bottom)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("splitPlayerRightFooter")
            }
            .frame(width: layout.panelWidth, height: layout.contentHeight)
            .padding(.trailing, layout.horizontalInset)
        }
        .frame(width: size.width, height: layout.contentHeight, alignment: .top)
        .padding(.top, layout.top)
        .padding(.bottom, layout.verticalInset)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    #if os(iOS)
    /// iPhone landscape: the left column only carries the artwork and song
    /// actions; the right column mirrors portrait, with the playback controls
    /// floating over the lyrics and fading out after 3s of inactivity.
    private func phoneRegularLayout(size: CGSize) -> some View {
        // Same split rules as iPad and Mac: the halves meet at the centered
        // handle, and the cover keeps equal margins on both sides.
        let metadataSpacing: CGFloat = 14
        func geometry(reserving reserved: CGFloat) -> NowPlayingSplitGeometry {
            NowPlayingSplitGeometry(size: size, reservedLeftHeight: reserved,
                                    handleWidth: NowPlayingPresentationMetrics.indicatorWidth,
                                    handleToContentSpacing: 16,
                                    preferredHorizontalInset: 20)
        }
        // Content height does not depend on the reserved height.
        let contentHeight = geometry(reserving: 0).contentHeight
        // Landscape height is scarce; size the controls by height so the
        // lyrics keep a usable band while the controls are showing.
        let metrics = ControlMetrics(scale: min(1, max(0.72, contentHeight * 0.62 / 280)))
        // The song row shares its center line with the right column's bottom
        // utility bar (device, comments, queue, lyrics), so the playlist and
        // favorite buttons sit level with them. A taller row may reach into
        // the bottom inset rather than shrink the cover.
        let rowBottomInset = max(-geometry(reserving: 0).verticalInset,
                                 (metrics.utilityHeight - iPadMetadataHeight) / 2)
        let rowHeight = iPadMetadataHeight + metadataSpacing + rowBottomInset
        let layout = geometry(reserving: rowHeight)
        let leftWidth = layout.halfWidth
        let rightWidth = layout.panelWidth
        let coverSize = max(0, min(layout.playerWidth, contentHeight - rowHeight))
        let content = HStack(spacing: 0) {
            VStack(spacing: 0) {
                artworkView(size: coverSize, swipesTracks: true)
                    .accessibilityIdentifier("landscapePlayerArtwork")
                    .allowsHitTesting(!lyricsTouchLocked)
                    .accessibilityHidden(lyricsTouchLocked)
                Spacer(minLength: metadataSpacing)
                NowPlayingTrackInfoRow(onOpenDestination: openTrackDestination,
                                       largeMetadata: true, movesMoreToDeviceRow: true,
                                       showsMoreBesideFavorite: true,
                                       onAddToPlaylist: togglePlaylistPanel)
                    .environment(\.nowPlayingLyricsTouchLock, phoneLyricsHeaderLock)
                    .frame(width: coverSize, height: iPadMetadataHeight)
                    .offset(y: -rowBottomInset)
            }
            .frame(width: leftWidth, height: contentHeight)

            landscapeLyricsColumn(width: rightWidth, metrics: metrics)
                .frame(width: rightWidth, height: contentHeight)
                .padding(.trailing, layout.horizontalInset)
        }
        .frame(width: size.width, height: contentHeight, alignment: .top)
        .padding(.top, layout.top)
        .padding(.bottom, layout.verticalInset)
        .frame(width: size.width, height: size.height, alignment: .top)
        .background {
            // All blank page space, including the margins and safe-area
            // edges, toggles the controls like blank lyric space. The
            // artwork, buttons and lyric lines keep their own taps.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { togglePortraitControlsFromTap() }
                .allowsHitTesting(!lyricsTouchLocked)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .accessibilityIdentifier("landscapeNowPlaying")
        return portraitControlsAutoHide(content, showsArtwork: false)
    }

    private func landscapeLyricsColumn(width: CGFloat, metrics: ControlMetrics) -> some View {
        // portraitControlsWidth subtracts 16pt on iPhone; add it back so the
        // controls span the whole column.
        let controlsWidth = width + 16
        let showsFullControls = iPadPanel == .lyrics && playlistTrack == nil
        return ZStack(alignment: .bottom) {
            playbackContentPanel
                .environment(\.nowPlayingLyricsInterface, usesPortraitLyricsInterface ? NowPlayingLyricsInterface(
                    isVisible: !portraitControlsCollapsed,
                    bottomOverlayHeight: portraitControlsHeight,
                    onVisibilityChange: { setPortraitControlsVisible($0) },
                    onInteraction: togglePortraitControlsFromTap
                ) : nil)
                .padding(.bottom, usesPortraitLyricsInterface ? 0 : portraitControlsHeight)
                .environment(\.nowPlayingFlushPanelEdges, true)
                .allowsHitTesting(!lyricsTouchLocked)
                .accessibilityHidden(lyricsTouchLocked)

            // Playlist, comments and queue panels keep only the bottom bar, as in portrait.
            Group {
                if showsFullControls {
                    portraitPlaybackControls(width: controlsWidth, allowsArtwork: false, metrics: metrics)
                } else {
                    portraitUtilityBar(allowsArtwork: false)
                        .frame(width: portraitControlsWidth(availableWidth: controlsWidth),
                               height: metrics.utilityHeight)
                        .allowsHitTesting(!lyricsTouchLocked)
                        .accessibilityHidden(lyricsTouchLocked)
                }
            }
            .background {
                GeometryReader { controls in
                    Color.clear.preference(key: PortraitControlsHeightKey.self, value: controls.size.height)
                }
            }
            .allowsHitTesting(!showsFullControls || !portraitControlsCollapsed)
            .accessibilityHidden(showsFullControls && portraitControlsCollapsed)
        }
    }
    #endif

    private func lyricsPanelSelected(singleColumn: Bool) -> Bool {
        #if os(macOS)
        return iPadPanel == .lyrics && playlistTrack == nil
            && (!singleColumn || showLyricsOnMobile)
        #else
        return iPadPanel == .lyrics && playlistTrack == nil
        #endif
    }

    private func playbackPanelButtons(singleColumn: Bool = false) -> some View {
        HStack(spacing: Theme.Spacing.small) {
                #if os(macOS)
                iPadPanelButton("text.bubble", label: "歌曲评论", selected: iPadPanel == .comments && playlistTrack == nil) {
                    if let track = player.currentTrack, iPadComments?.trackID != track.id {
                        iPadComments = SongCommentsStore(trackID: track.id)
                    }
                    iPadPanel = iPadPanel == .comments && playlistTrack == nil ? .lyrics : .comments
                    playlistTrack = nil
                }
                .disabled(player.currentTrack == nil)
                #endif
                iPadPanelButton("list.bullet", label: "播放队列", selected: iPadPanel == .queue && playlistTrack == nil) {
                    iPadPanel = iPadPanel == .queue && playlistTrack == nil ? .lyrics : .queue
                    playlistTrack = nil
                }
                iPadPanelButton("quote.bubble", label: "歌词", selected: lyricsPanelSelected(singleColumn: singleColumn)) {
                    #if os(macOS)
                    // A second tap returns the single-column player to its large artwork.
                    showLyricsOnMobile = singleColumn ? !lyricsPanelSelected(singleColumn: true) : true
                    #else
                    showLyricsOnMobile = true
                    #endif
                    playlistTrack = nil
                    iPadPanel = .lyrics
                }
        }
    }

    private var splitLyricsAnnotationButtons: some View {
        HStack(spacing: Theme.Spacing.small) {
            if iPadPanel == .lyrics && playlistTrack == nil {
                lyricsAnnotationButtonContents
            }
        }
        .frame(height: 44)
        .accessibilityIdentifier("splitLyricsAnnotationControls")
    }

    private func togglePlaylistPanel() {
        playlistTrack = playlistTrack == nil ? player.currentTrack : nil
    }

    private func refreshLyricsLanguages() {
        lyricsLanguages = LyricsLanguageDisplayPlan(lines: player.lyrics?.lines ?? [])
    }

    private var lyricsLanguage: LyricsLanguageMode {
        lyricsLanguages.effective(preferredLyricsLanguageMode)
    }

    @ViewBuilder
    private var lyricsAnnotationButtonContents: some View {
        if lyricsLanguages.modes.count > 1 {
            let current = lyricsLanguage
            iPadPanelButton("translate", label: "歌词显示方式",
                            selected: current != .foreign,
                            annotationGlyph: current) {
                preferredLyricsLanguageMode = lyricsLanguages.next(after: current)
            }
            .accessibilityValue(Text(lyricsLanguageLabel))
            .accessibilityHint("切换下一种歌词语言")
            .accessibilityIdentifier("iPadLyricsTranslationButton")
        }
    }

    private var lyricsLanguageLabel: LocalizedStringKey {
        switch lyricsLanguage {
        case .chinese: "只看中文"
        case .foreign: "只看外语"
        case .bilingual: "中外双语"
        case .romanization: "只看罗马音"
        }
    }

    @State private var utilityGlyphTapDates: [PlayerFooterGlyph: Date] = [:]
    @State private var lyricsPulseIsLinked = false

    private func animateUtilityGlyph(_ glyph: PlayerFooterGlyph, linked: Bool = false) {
        // Repeated taps still run their original actions, but don't snap an
        // already moving glyph back to its first frame.
        guard !reducePlayerMotion, utilityGlyphTapDates[glyph] == nil else { return }
        let date = Date.now
        if glyph == .lyrics { lyricsPulseIsLinked = linked }
        let duration = linked ? LyricsFooterTapMotion.linkedDuration : glyph.duration
        utilityGlyphTapDates[glyph] = date
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if utilityGlyphTapDates[glyph] == date { utilityGlyphTapDates[glyph] = nil }
        }
    }

    private func iPadPanelButton(_ icon: String, label: String, selected: Bool,
                                 annotationGlyph: LyricsLanguageMode? = nil,
                                 footerGlyph: PlayerFooterGlyph? = nil,
                                 action: @escaping () -> Void) -> some View {
        let button = Button {
            if let footerGlyph { animateUtilityGlyph(footerGlyph) }
            action()
        } label: {
            Group {
                if let annotationGlyph {
                    LyricsLanguageGlyph(mode: annotationGlyph)
                        .animation(reducePlayerMotion ? nil : .easeInOut(duration: 0.18),
                                   value: annotationGlyph)
                        .accessibilityHidden(true)
                } else if footerGlyph == .lyrics {
                    LyricsFooterLiveGlyph(
                        tapDate: reducePlayerMotion ? nil : utilityGlyphTapDates[.lyrics],
                        selected: selected,
                        linked: lyricsPulseIsLinked
                    )
                } else if let footerGlyph {
                    PlayerFooterGlyphContent(kind:footerGlyph,selected:selected,
                                             tapDate: reducePlayerMotion ? nil : utilityGlyphTapDates[footerGlyph])
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: icon == "quote.bubble" ? .semibold : .medium))
                }
            }
                .foregroundStyle(.white.opacity(annotationGlyph != nil || selected ? 1 : 0.65))
                .frame(width: 44, height: 44)
                .background {
                    if footerGlyph != .lyrics {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.white.opacity(annotationGlyph != nil || selected ? 0.16 : 0))
                            .padding(3)
                    }
                }
                .contentShape(Rectangle())
        }
        return Group {
            if annotationGlyph != nil { button.buttonStyle(LyricsAnnotationPressStyle()) }
            else if footerGlyph == .lyrics { button.buttonStyle(LyricsFooterPreviewButtonStyle()) }
            else { button.buttonStyle(.pressable) }
        }
        .animation(reducePlayerMotion ? nil : .easeInOut(duration: 0.2), value: selected)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func playbackControlColumn(plan: NowPlayingSplitColumnPlan, columnWidth: CGFloat,
                                       onAddToPlaylist: (() -> Void)? = nil) -> some View {
        let controlsWidth = plan.controlsWidth
        let trackHeight = 7 * min(1.1, plan.scale)
        return VStack(spacing: 0) {
            Color.clear.frame(height: plan.topPadding)
            artworkView(size: plan.coverSize, swipesTracks: true)
                .accessibilityIdentifier("splitPlayerArtwork")
                .padding(.bottom, plan.artworkGap)
            VStack(spacing: 0) {
                NowPlayingTrackInfoRow(onOpenDestination: openTrackDestination,
                                       largeMetadata: true, movesMoreToDeviceRow: true,
                                       showsMoreBesideFavorite: true,
                                       metadataScale: plan.scale * iPadMetadataHeight
                                           / NowPlayingSplitColumnPlan.baseMetadataHeight,
                                       onAddToPlaylist: onAddToPlaylist)
                    .frame(height: plan.metadataHeight)
                    .padding(.bottom, plan.metadataGap)
                NowPlayingScrubber(showsRemainingTime: true, rowHeight: plan.progressHeight,
                                   trackHeight: trackHeight)
                    .padding(.bottom, plan.progressGap)
                PlayerTransportControls(width: controlsWidth, height: plan.transportHeight,
                                        maxGlyphScale: plan.scale)
                if plan.showsVolume {
                    volumeControl(rowHeight: plan.volumeHeight, trackHeight: trackHeight)
                        .padding(.top, plan.transportGap)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: controlsWidth)
            Spacer(minLength: NowPlayingSplitColumnPlan.minimumFooterGap)
            HStack {
                CurrentPlaybackDeviceButton(usesPlaybackPageDeviceIcons: true)
                    .layoutPriority(-1)
                Spacer(minLength: 0)
                playbackPanelButtons()
            }
            .frame(width: controlsWidth, height: 44)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("splitPlayerLeftFooter")
        }
        .frame(width: columnWidth)
    }

    private func volumeControl(rowHeight: CGFloat,
                               trackHeight: CGFloat = NowPlayingSliderStyle.trackHeight) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            Image(systemName: "speaker.fill").font(.system(size: 13))
            #if os(iOS) && !targetEnvironment(simulator)
            IOSSystemVolumeSlider(trackHeight: trackHeight, showsLevelIcon: true).frame(height: rowHeight)
            #else
            // The simulator has no system volume route (MPVolumeView shows
            // "No Volume Available"), so drive the in-app gain there instead.
            PlayerSlider(fraction: Double(player.volume), trackHeight: trackHeight,
                         onChanged: { player.volume = Float($0) },
                         onEnded: { player.volume = Float($0) })
                .frame(height: rowHeight)
            PlayerVolumeIcon(volume: Double(player.volume))
            #endif
        }
        .foregroundStyle(.white.opacity(0.6))
        .frame(height: rowHeight)
    }

    private func desktopRegularLayout(size: CGSize) -> some View {
        iPadRegularLayout(size: size)
    }

    private func compactLayout(size: CGSize) -> some View {
        let width = max(0, min(size.width - 64, 420))
        let artworkDim = max(0, min(width, size.height - 420))
        let metrics = ControlMetrics(width: width)
        let showsContentPanel = showLyricsOnMobile || playlistTrack != nil || iPadPanel != .lyrics
        return VStack(spacing: Theme.Spacing.small) {
            if showsContentPanel {
                singleColumnTrackHeader(width: width)
                playbackContentPanel
                    .environment(\.nowPlayingFlushPanelEdges, true)
                    .frame(maxHeight: .infinity)
            } else {
                artworkView(size: artworkDim)
                    .frame(maxHeight: .infinity)
            }
            if !showsContentPanel {
                NowPlayingTrackInfoRow(onOpenDestination: openTrackDestination,
                                       largeMetadata: true, usesPortraitHeaderSizing: true,
                                       movesMoreToDeviceRow: true, showsMoreBesideFavorite: true,
                                       onAddToPlaylist: togglePlaylistPanel)
            }
            NowPlayingScrubber(showsRemainingTime: true, rowHeight: metrics.progressHeight,
                               trackHeight: metrics.trackHeight)
                .frame(width: width)
            PlayerTransportControls(width: width)
            volumeControl(rowHeight: metrics.volumeHeight, trackHeight: metrics.trackHeight)
            HStack {
                CurrentPlaybackDeviceButton(showsName: false, usesPlaybackPageDeviceIcons: true)
                Spacer()
                playbackPanelButtons(singleColumn: true)
            }
        }
        .frame(width: width)
        .padding(.top, 34)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Views

    private func artworkView(size: CGFloat, cornerRadius: CGFloat? = nil,
                             swipesTracks: Bool = false) -> some View {
        Group {
            #if os(iOS)
            if swipesTracks, player.currentTrack != nil {
                swipeableArtwork(size: size, cornerRadius: cornerRadius)
            } else {
                tappableArtwork(size: size, cornerRadius: cornerRadius)
            }
            #else
            tappableArtwork(size: size, cornerRadius: cornerRadius)
            #endif
        }
    }

    #if os(iOS)
    /// Landscape artwork: swipe left/right to skip, tap to open the album.
    private func swipeableArtwork(size: CGFloat, cornerRadius: CGFloat?) -> some View {
        let album = player.currentTrack?.album
        let opensAlbum = album.map { $0.id != 0 && !$0.name.isEmpty } ?? false
        let canGoPrevious = PlaybackAdvancePlan.previousIndex(
            queueCount: player.activeQueue.count, currentIndex: player.currentIndex,
            isFM: player.isFMMode, repeatMode: player.repeatMode) != nil
        return NowPlayingArtworkSwipe(
            cardWidth: size,
            canGoPrevious: canGoPrevious,
            onOpen: opensAlbum ? { if let id = album?.id { openTrackDestination(.album(id)) } } : nil,
            onPrevious: { player.previous() },
            onNext: { player.next() }
        ) {
            artworkSurface(size: size, cornerRadius: cornerRadius)
        }
        .accessibilityLabel(opensAlbum ? "打开专辑：\(album?.name ?? "")" : "专辑封面")
        .accessibilityHint("左右滑动切换上一首或下一首")
    }
    #endif

    @ViewBuilder
    private func tappableArtwork(size: CGFloat, cornerRadius: CGFloat?) -> some View {
        Group {
            if let album = player.currentTrack?.album, album.id != 0, !album.name.isEmpty {
                Button {
                    openTrackDestination(.album(album.id))
                } label: {
                    artworkSurface(size: size, cornerRadius: cornerRadius)
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .accessibilityLabel("打开专辑：\(album.name)")
            } else {
                artworkSurface(size: size, cornerRadius: cornerRadius)
            }
        }
    }

    private func artworkSurface(size: CGFloat, cornerRadius: CGFloat? = nil) -> some View {
        ZStack {
            Rectangle()
                .fill(.white.opacity(0.06))
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                )
            if let artworkImage {
                Image(platformImage: artworkImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    #if os(iOS)
                    .id(displayedArtworkURL)
                    #endif
                    .transition(.opacity)
            }
        }
        #if os(iOS)
        .animation(reducePlayerMotion ? nil : .easeInOut(duration: 0.23), value: displayedArtworkURL)
        #endif
        .modifier(PlayerArtworkFrame(size: size, style: .detail, cornerRadius: cornerRadius))
        .shadow(color: .black.opacity(0.45), radius: 36, y: 18)
        #if os(macOS)
        .animation(.easeIn(duration: 0.25), value: artworkImage != nil)
        #endif
        .scaleEffect(player.isPlaying ? 1 : 0.95)
        .animation(AppAnimation.bouncy, value: player.isPlaying)
    }

    // MARK: - Lyrics column

    @ViewBuilder
    private var lyricsColumn: some View {
        if let lyrics = player.lyrics, !lyrics.isEmpty {
            #if os(iOS)
            AppleMusicLyricsColumn(lyrics: lyrics, languagePlan: lyricsLanguages, languageMode: lyricsLanguage,
                                   wordTimingRows: player.lyricHighlightRows)
                .id(player.currentTrack?.id)
            #else
            AppleMusicLyricsColumn(lyrics: lyrics, languagePlan: lyricsLanguages, languageMode: lyricsLanguage)
                .id(player.currentTrack?.id)
            #endif
        } else if player.lyrics?.isInstrumental == true {
            VStack(spacing: 10) {
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.4))
                Text("纯音乐，请欣赏")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if player.lyrics != nil {
            Text("暂无歌词")
                .foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: Theme.Spacing.control) {
                #if os(iOS)
                if player.lyricsLoadFailed {
                    Text("歌词加载失败")
                        .foregroundStyle(.white.opacity(0.6))
                    Button("重新加载") {
                        Task { await player.loadCurrentLyricsIfNeeded() }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                } else {
                    ProgressView().controlSize(.small).tint(.white)
                }
                #else
                ProgressView().controlSize(.small).tint(.white)
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }


}


/// Uses the same foreground and selection surface as the adjacent controls.
private struct LyricsLanguageGlyph: View {
    var mode: LyricsLanguageMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBilingual: Bool { mode == .bilingual }

    var body: some View {
        ZStack {
            Text(verbatim: "文")
                .font(.system(size: 20, weight: .heavy))
                .scaleEffect(isBilingual ? 0.69 : 1)
                .offset(x: isBilingual ? -5 : 0, y: isBilingual ? -4 : (mode == .foreign || mode == .romanization) && !reduceMotion ? -6 : 0)
                .opacity(mode == .foreign || mode == .romanization ? 0 : 1)
            Text(verbatim: "A")
                .font(.system(size: 20, weight: .heavy))
                .scaleEffect(isBilingual ? 0.72 : 1)
                .offset(x: isBilingual ? 5 : 0, y: isBilingual ? 4 : (mode == .chinese || mode == .romanization) && !reduceMotion ? 6 : 0)
                .opacity(mode == .chinese || mode == .romanization ? 0 : 1)
            Text(verbatim: "音")
                .font(.system(size: 20, weight: .heavy))
                .offset(y: mode != .romanization && !reduceMotion ? 6 : 0)
                .opacity(mode == .romanization ? 1 : 0)
        }
        .frame(width: 26, height: 25)
        .clipped()
    }
}

/// Native press state follows touch down, hold and release without a delayed pulse.
private struct LyricsAnnotationPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.08)
                       : (configuration.isPressed ? .easeOut(duration: 0.065)
                          : .spring(response: 0.22, dampingFraction: 0.88)),
                       value: configuration.isPressed)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

// MARK: - Player footer tap motion

private enum PlayerFooterGlyph: Hashable {
    case queue
    case lyrics

    var duration: TimeInterval {
        switch self {
        case .queue: 0.30
        case .lyrics: LyricsFooterTapMotion.duration
        }
    }
}

/// Keep SwiftUI button dispatch and hit testing, but don't add a second
/// whole-control shrink/dim pulse over the approved separated motion.
private struct LyricsFooterPreviewButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// Exact motion from the approved 50 fps preview. The 88 px glyph crop and
/// 120 px tile are normalized to their native 28pt and 38pt frames; retained
/// SF vector layers and the player's theme replace the preview's static pixels.
private enum LyricsFooterTapMotion {
    enum Layer {
        case bubble, opening, closing

        var motion: (delayFrames: Double, risePixels: Double, driftPixels: Double) {
            switch self {
            case .bubble: (0, 11.4, 1.7)
            case .opening: (1.55, 13.2, -3.1)
            case .closing: (3.05, 8.6, 3.8)
            }
        }
    }

    static let framesPerSecond = 50.0
    static let duration = (17 + Layer.closing.motion.delayFrames) / framesPerSecond
    static let linkedDuration = 0.29

    private static func lift(frame: Double) -> Double {
        func smooth(_ value: Double) -> Double {
            let q = min(max(value, 0), 1)
            return q * q * (3 - 2 * q)
        }
        return smooth(frame / 5.6) * (1 - smooth((frame - 6.7) / 10.3))
    }

    static func offset(_ layer: Layer, at elapsed: TimeInterval, strength: CGFloat = 1) -> CGSize {
        let motion = layer.motion
        let scale = (28.0 / 88.0) * strength
        let amount = lift(frame: elapsed * framesPerSecond - motion.delayFrames)
        return CGSize(width: scale * motion.driftPixels * amount,
                      height: -scale * motion.risePixels * amount)
    }

    static func tileY(at elapsed: TimeInterval, strength: CGFloat = 1) -> CGFloat {
        -2.2 * (38.0 / 120.0) * lift(frame: elapsed * framesPerSecond) * strength
    }
}

/// Draw the symbol as separate layers only while the tap is animating.
/// The hit target, selection surface and native press style live in the button.
private struct PlayerFooterGlyphContent: View {
    let kind: PlayerFooterGlyph
    var selected:Bool = false
    let tapDate: Date?

    @ViewBuilder var body: some View {
        #if os(iOS)
        if kind == .queue {
            NativeUtilityFooterSurface(kind:.queue,tapDate:tapDate,selected:selected,linked:false)
                .frame(width:27,height:26).accessibilityHidden(true)
        } else {EmptyView()}
        #else
        Group {
            if let tapDate {
                TimelineView(.animation(minimumInterval: AppDisplayMotion.timelineInterval)) { timeline in
                    let elapsed = timeline.date.timeIntervalSince(tapDate)
                    glyph(at: elapsed)
                }
                // Selection changes already have their own animation. They must
                // not interpolate the offsets of this independently sampled pulse.
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
            } else {
                glyph(at: 0)
            }
        }
        .accessibilityHidden(true)
        #endif
    }

    @ViewBuilder
    private func glyph(at time: TimeInterval) -> some View {
        switch kind {
        case .queue:
            ZStack {
                VStack(spacing: 3.5) {
                    ForEach(0..<3) { _ in Capsule().frame(width: 16, height: 2.65) }
                }
                .offset(x: 2.55, y: Self.lift(time, amount: 3.55))
                VStack(spacing: 3.35) {
                    ForEach(0..<3) { _ in Circle().frame(width: 2.8, height: 2.8) }
                }
                .offset(x: -9.35, y: Self.lift(time, amount: 2.2, lag: 0.040))
            }
            .frame(width: 27, height: 26)
        case .lyrics:
            EmptyView() // Lyrics uses the separate stable three-layer renderer.
        }
    }

    fileprivate static func lift(_ time: TimeInterval, amount: CGFloat, lag: TimeInterval = 0) -> CGFloat {
        let elapsed = time - lag
        guard elapsed > 0, time < PlayerFooterGlyph.queue.duration else { return 0 }
        let up = 0.108
        let down = PlayerFooterGlyph.queue.duration - lag - up
        func ease(_ t: Double) -> CGFloat {
            let p = min(max(t, 0), 1)
            return CGFloat(p * p * p * (p * (p * 6 - 15) + 10))
        }
        return -amount * (elapsed < up ? ease(elapsed / up) : 1 - ease((elapsed - up) / down))
    }

}

/// Keep one vector hierarchy for the idle and moving frames. In particular,
/// never transition between a complete glyph and a second moving glyph.
private struct LyricsFooterLiveGlyph: View {
    let tapDate: Date?
    let selected: Bool
    let linked: Bool

    @ViewBuilder var body: some View {
        #if os(iOS)
        NativeUtilityFooterSurface(kind:.lyrics,tapDate:tapDate,selected:selected,linked:linked)
            .frame(width:44,height:44)
            .accessibilityHidden(true)
        #else
        TimelineView(.animation(minimumInterval: AppDisplayMotion.timelineInterval, paused: tapDate == nil)) { timeline in
            let elapsed = max(0, tapDate.map { timeline.date.timeIntervalSince($0) } ?? 0)
            let time = linked ? elapsed * LyricsFooterTapMotion.duration / LyricsFooterTapMotion.linkedDuration : elapsed
            let strength: CGFloat = linked ? 0.50 : 1
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.white)
                    .padding(3)
                    .offset(y: LyricsFooterTapMotion.tileY(at: time, strength: strength))
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
                    .opacity(selected ? 0.16 : 0)
                ZStack {
                    quotePart(.bubble).offset(LyricsFooterTapMotion.offset(.bubble, at: time, strength: strength))
                    quotePart(.opening).offset(LyricsFooterTapMotion.offset(.opening, at: time, strength: strength))
                    quotePart(.closing).offset(LyricsFooterTapMotion.offset(.closing, at: time, strength: strength))
                }
                .frame(width: 28, height: 28)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
            }
            .frame(width: 44, height: 44)
        }
        .accessibilityHidden(true)
        #endif
    }

    private func quotePart(_ part: QuoteRegion.Part) -> some View {
        Image(systemName: "quote.bubble")
            .font(.system(size: 20, weight: .semibold))
            .frame(width: 28, height: 28)
            .mask {
                QuoteRegion(part: part).fill(.white, style: FillStyle(eoFill: true, antialiased: false))
            }
    }

    fileprivate struct QuoteRegion: Shape {
        enum Part { case bubble, opening, closing }
        let part: Part

        func path(in rect: CGRect) -> Path {
            // Cut transparent gaps in the original SF symbol, not approximated
            // outlines. The quote masks are complementary when motion is idle.
            let left = CGRect(x: rect.midX - 6.2, y: rect.midY - 6.5, width: 6.2, height: 9)
            let right = left.offsetBy(dx: 6.2, dy: 0)
            var path = Path()
            switch part {
            case .bubble:
                path.addRect(rect)
                path.addRect(left.union(right))
            case .opening:
                path.addRect(left)
            case .closing:
                path.addRect(right)
            }
            return path
        }
    }
}

#if os(iOS)
private struct NativeUtilityFooterSurface:UIViewRepresentable {
    let kind:PlayerFooterGlyph
    let tapDate:Date?
    let selected:Bool
    let linked:Bool
    @Environment(\.scenePhase) private var phase
    func makeUIView(context:Context)->NativeUtilityFooterHost { .init(kind:kind) }
    func updateUIView(_ view:NativeUtilityFooterHost,context:Context) {
        view.update(tapDate:phase == .active ? tapDate:nil,selected:selected,linked:linked)
    }
    static func dismantleUIView(_ view:NativeUtilityFooterHost,coordinator:()) {view.stop()}
}

@MainActor
private final class NativeUtilityFooterHost:UIView {
    private let kind:PlayerFooterGlyph
    private var parts:[CALayer]=[]
    private let tile=CALayer()
    private var lastDate:Date?
    private var lastLinked:Bool?
    private var lastSelected:Bool?
    init(kind:PlayerFooterGlyph) {
        self.kind=kind
        super.init(frame:.zero)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true;clipsToBounds=false
        if kind == .queue {
            // Exact original capsule/dot sizes and spacing, separate groups.
            let strokes=CAShapeLayer(),dots=CAShapeLayer()
            let strokePath=CGMutablePath(),dotPath=CGMutablePath()
            for i in 0..<3 {
                let y=CGFloat(i)*6.15
                strokePath.addRoundedRect(in:CGRect(x:0,y:y,width:16,height:2.65),cornerWidth:1.325,cornerHeight:1.325)
                dotPath.addEllipse(in:CGRect(x:0,y:y,width:2.8,height:2.8))
            }
            strokes.path=strokePath;dots.path=dotPath
            strokes.fillColor=UIColor.white.cgColor;dots.fillColor=UIColor.white.cgColor
            layer.addSublayer(strokes);layer.addSublayer(dots);parts=[strokes,dots]
        } else {
            tile.backgroundColor=UIColor.white.cgColor;tile.cornerRadius=10;tile.cornerCurve = .continuous
            layer.addSublayer(tile)
            for part in [LyricsFooterLiveGlyph.QuoteRegion.Part.bubble,.opening,.closing] {
                // Draw the exact SwiftUI SF Symbol and its same static
                // ownership mask just once. Animate the hosted layer only.
                let configuration=UIHostingConfiguration {
                    Image(systemName:"quote.bubble")
                        .font(.system(size:20,weight:.semibold))
                        .frame(width:28,height:28)
                        .foregroundStyle(.white)
                        .mask {
                            LyricsFooterLiveGlyph.QuoteRegion(part:part)
                                .fill(.white,style:FillStyle(eoFill:true,antialiased:false))
                        }
                }.margins(.all,0).minSize(width:0,height:0)
                let content=configuration.makeContentView()
                content.backgroundColor = .clear;content.isUserInteractionEnabled=false
                content.accessibilityElementsHidden=true
                addSubview(content);parts.append(content.layer)
            }
        }
    }
    required init?(coder:NSCoder){nil}
    override func layoutSubviews(){
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer{CATransaction.commit()}
        let mid=CGPoint(x:bounds.midX,y:bounds.midY)
        if kind == .queue {
            parts[0].bounds=CGRect(x:0,y:0,width:16,height:14.95)
            parts[0].position=CGPoint(x:mid.x+2.55,y:mid.y)
            parts[1].bounds=CGRect(x:0,y:0,width:2.8,height:15.1)
            parts[1].position=CGPoint(x:mid.x-9.35,y:mid.y)
        } else {
            tile.bounds=CGRect(x:0,y:0,width:38,height:38);tile.position=mid
            for view in subviews {
                view.bounds=CGRect(x:0,y:0,width:28,height:28)
                view.center=mid
            }
        }
    }
    func stop(){for part in parts+[tile]{part.removeAnimation(forKey:"footer.move");part.transform=CATransform3DIdentity}}
    private func select(_ selected:Bool) {
        for part in parts {
            let target:Float=selected ? 1:0.65
            let from=part.presentation()?.opacity ?? part.opacity
            part.opacity=target
            if lastSelected != nil {
                let animation=CABasicAnimation(keyPath:"opacity")
                animation.fromValue=from;animation.toValue=target;animation.duration=0.2
                animation.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
                part.add(animation,forKey:"footer.tint")
            }
        }
        let target:Float=selected ? 0.16:0
        let from=tile.presentation()?.opacity ?? tile.opacity
        tile.opacity=target
        if lastSelected != nil {
            let animation=CABasicAnimation(keyPath:"opacity")
            animation.fromValue=from;animation.toValue=target;animation.duration=0.2
            tile.add(animation,forKey:"footer.selection")
        }
    }
    func update(tapDate:Date?,selected:Bool,linked:Bool) {
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer{CATransaction.commit()}
        if selected != lastSelected {select(selected);lastSelected=selected}
        guard lastDate != tapDate || lastLinked != linked else{return}
        lastDate=tapDate;lastLinked=linked
        let list=kind == .queue ? parts:parts+[tile]
        let from=list.map{$0.presentation()?.transform ?? $0.transform}
        let active=list.contains{$0.animation(forKey:"footer.move") != nil}
        stop()
        guard let tapDate else{return}
        let duration=kind == .queue ? kind.duration:(linked ? LyricsFooterTapMotion.linkedDuration:kind.duration)
        let age=max(0,Date().timeIntervalSince(tapDate)),remaining=duration-age
        guard remaining>0 else{return}
        let controls=48
        func displacement(_ index:Int,_ time:Double)->CGSize {
            if kind == .queue {
                return CGSize(width:0,height:index==0 ? PlayerFooterGlyphContent.lift(time,amount:3.55):
                        PlayerFooterGlyphContent.lift(time,amount:2.2,lag:0.040))
            }
            let t=linked ? time*LyricsFooterTapMotion.duration/LyricsFooterTapMotion.linkedDuration:time
            let strength:CGFloat=linked ? 0.50:1
            if index==3 {return CGSize(width:0,height:LyricsFooterTapMotion.tileY(at:t,strength:strength))}
            return LyricsFooterTapMotion.offset([.bubble,.opening,.closing][index],at:t,strength:strength)
        }
        for (index,layer) in list.enumerated() {
            var values=(0...controls).map { i -> NSValue in
                let p=displacement(index,age+remaining*Double(i)/Double(controls))
                return NSValue(caTransform3D:CATransform3DMakeTranslation(p.width,p.height,0))
            }
            if active {values[0]=NSValue(caTransform3D:from[index])}
            let animation=CAKeyframeAnimation(keyPath:"transform")
            animation.values=values;animation.duration=remaining;animation.calculationMode = .linear
            animation.keyTimes=(0...controls).map{NSNumber(value:Double($0)/Double(controls))}
            layer.add(animation,forKey:"footer.move")
        }
    }
}
#endif

/// The main lyric line. Renders karaoke-style per-character highlighting from
/// verbatim (`yrc`) timings, driven live by the player, when the line is active
/// and verbatim data exists; otherwise a plain line.
///
/// Whether the line carries furigana is `LyricText`'s decision; the wipe is
/// handed down as per-character opacity so it reads the same either way.
struct LyricMainText: View {
    let line: LyricLine
    let isActive: Bool
    let size: CGFloat
    let weight: Font.Weight
    let verbatim: Bool
    var inactiveOpacity: Double = 0.45

    var body: some View {
        let words = line.words ?? []
        let wordTimed = verbatim && !words.isEmpty
        let karaoke = isActive && wordTimed
        Group {
            if karaoke {
                ActiveKaraokeLyricText(line: line, words: words, size: size, weight: weight)
                    .allowsHitTesting(false)
            } else {
                LyricText(
                    line: line, size: size, weight: weight,
                    color: .white.opacity(isActive && !wordTimed ? 1 : (verbatim ? min(inactiveOpacity, 0.25) : inactiveOpacity)),
                    coreTextLayout: wordTimed
                )
            }
        }
        // The scroll and row motion remain animated, but replacing the ink
        // must be atomic: never fade old lyric glyphs over the new renderer.
        .transition(.identity)
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
        .accessibilityRepresentation { Text(line.text.isEmpty ? "♪" : line.text) }
    }

    /// One opacity per character of `line.text`: sung characters are bright,
    /// the current one fades in, unsung stay dim.
    static func alphas(for line: LyricLine, words: [LyricWord], at time: TimeInterval) -> [Double] {
        let syllables = words.map {
            LyricSyllable(text: $0.text, startTime: $0.start, endTime: $0.end, uniformLinear:$0.uniformLinear)
        }
        let timing = TimedLyricTextBuilder.attributes(from: syllables)
        let alphas = timing.map {
            let progress = LyricHighlightRevealProgress.progress(
                playbackTime: time, timing: $0, detectionMode: .character,
                durationThreshold: 0.95)
            return 0.28 + 0.72 * progress
        }
        let joined = words.map(\.text).joined()
        guard joined.count != line.text.count else { return alphas }
        let leading = joined.count - joined.drop(while: \.isWhitespace).count
        return Array(alphas.dropFirst(leading).prefix(line.text.count))
    }
}

private struct ActiveKaraokeLyricText: View {
    let line: LyricLine
    let words: [LyricWord]
    let size: CGFloat
    let weight: Font.Weight
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var cursor = PlayerService.shared.lyricsCursor
    @ObservedObject private var windowVisibility = MainWindowVisibility.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nowPlayingLyricsPresented) private var lyricsPresented

    private var allowsAnimation: Bool {
        #if os(iOS)
        // KaraokeLineView suspends on didEnterBackground and resumes on
        // didBecomeActive itself. On iPadOS 16 the scenePhase environment
        // inside the equatable lyric row stays `.background` after returning,
        // which froze the active line's wipe.
        return true
        #else
        // A visible Mac window keeps singing when another app takes focus.
        return scenePhase != .background
        #endif
    }

    var body: some View {
        // Native display-link drawing on iOS too: SwiftUI never receives a
        // playback tick or re-lays out LazyVStack during a karaoke wipe.
        KaraokeLyricLine(
            line: line, words: words, size: size, weight: weight,
            revision: cursor.seekRevision,
            playing: lyricsPresented && player.isPlaying && windowVisibility.isVisible && allowsAnimation
        )
        .padding(-8) // Native drawing reserves room for glow and lifted ascenders.
    }
}

// MARK: - Track info row

/// The header only needs the track. Playback clock and loading changes
/// must not rebuild the lock/heart/menu view hierarchy.
@MainActor
private final class NowPlayingHeaderTrackDisplay:ObservableObject {
    @Published private(set) var currentTrack:Track?
    private var subscription:AnyCancellable?
    init() {
        let player=PlayerService.shared
        currentTrack=player.currentTrack
        subscription=player.$currentTrack.removeDuplicates().sink { [weak self] next in
            guard let self,self.currentTrack != next else{return}
            self.currentTrack=next
        }
    }
}

private struct NowPlayingTrackInfoRow: View {
    @StateObject private var headerTrack=NowPlayingHeaderTrackDisplay()
    @EnvironmentObject private var account: AccountStore
    #if os(iOS)
    @ObservedObject private var localFavorites = PreviewLocalFavorites.shared
    #endif
    @Environment(\.playlistPanelSelected) private var playlistPanelSelected
    @State private var showAddToPlaylist = false
    #if os(iOS)
    @Environment(\.nowPlayingLyricsTouchLock) private var lyricsTouchLock
    #endif

    private var lyricsHeaderLocked: Bool {
        #if os(iOS)
        lyricsTouchLock?.wrappedValue == true
        #else
        false
        #endif
    }
    let onOpenDestination: (Destination) -> Void
    var metadataOnly = false
    var actionsOnly = false
    var largeMetadata = false
    var usesPortraitHeaderSizing = false
    var movesMoreToDeviceRow = false
    var showsMoreBesideFavorite = false
    var metadataWidth: CGFloat? = nil
    /// Split player: metadata text follows the cover scale (Dynamic Type included).
    var metadataScale: CGFloat? = nil
    var onAddToPlaylist: (() -> Void)? = nil

    private var titleFont: Font {
        if let metadataScale { return .system(size: 17 * metadataScale, weight: .semibold) }
        return usesPortraitHeaderSizing ? .title3.weight(.semibold) : (largeMetadata ? Theme.Typography.cardTitle : Theme.Typography.trackTitle)
    }

    private var subtitleFont: Font {
        if let metadataScale { return .system(size: 15 * metadataScale) }
        return usesPortraitHeaderSizing ? .title3 : Theme.Typography.secondary
    }

    var body: some View {
        Group {
            if metadataOnly {
                metadata(alignment: .center, textAlignment: .center)
                    .padding(.horizontal, 48)
            } else if actionsOnly {
                if let track = headerTrack.currentTrack {
                    HStack {
                        favoriteButton(for: track)
                        Spacer()
                        NowPlayingTrackMoreMenu(track: track, onOpenDestination: onOpenDestination)
                    }
                }
            } else {
                HStack(spacing: Theme.Spacing.small) {
                    metadata(alignment: .leading, textAlignment: .leading)
                        .frame(width: metadataWidth, alignment: .leading)
                        .clipped()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(!lyricsHeaderLocked)
                        .accessibilityHidden(lyricsHeaderLocked)

                    headerActions
                }
            }
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = headerTrack.currentTrack {
                AddToPlaylistSheet(track: track)
            }
        }
    }

    @ViewBuilder
    private var headerActions: some View {
        #if os(iOS)
        if let lyricsTouchLock, let track = headerTrack.currentTrack {
            LyricsTouchLockActions(isLocked: lyricsTouchLock, liked: localFavorites.ids.contains(track.id)) {
                favoriteButton(for: track)
            } more: {
                NowPlayingTrackMoreMenu(track: track, onOpenDestination: onOpenDestination, animatesLyricsHeaderDots: true)
            }
        } else {
            regularHeaderActions
        }
        #else
        regularHeaderActions
        #endif
    }

    @ViewBuilder
    private var regularHeaderActions: some View {
        if let track = headerTrack.currentTrack {
            #if os(macOS)
            if movesMoreToDeviceRow { addToPlaylistButton(for: track) }
            #endif
            favoriteButton(for: track)
            if !movesMoreToDeviceRow || showsMoreBesideFavorite {
                NowPlayingTrackMoreMenu(track: track, onOpenDestination: onOpenDestination)
            }
        }
    }

    private func metadata(
        alignment: HorizontalAlignment,
        textAlignment: TextAlignment
    ) -> some View {
        VStack(alignment: alignment, spacing: usesPortraitHeaderSizing ? 2 : Theme.Spacing.tight) {
            HStack(spacing: 6) {
                Text(headerTrack.currentTrack?.name ?? "")
                    .font(titleFont)
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            if let track = headerTrack.currentTrack {
                NowPlayingTrackDestinationLinks(
                    track: track,
                    font: subtitleFont,
                    color: .white.opacity(0.62),
                    onOpenDestination: onOpenDestination
                )
            }
        }
        .multilineTextAlignment(textAlignment)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("immersiveTrackMetadata")
    }

    private func addToPlaylistButton(for track: Track) -> some View {
        Button {
            if let onAddToPlaylist { onAddToPlaylist() }
            else { showAddToPlaylist = true }
        } label: {
            Image(track.provider.addToPlaylistIcon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.white.opacity((playlistPanelSelected || showAddToPlaylist) ? 0.16 : 0))
                        .padding(3)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits((playlistPanelSelected || showAddToPlaylist) ? .isSelected : [])
        .accessibilityLabel("添加到歌单")
        .accessibilityValue(track.provider.name)
        .accessibilityIdentifier("iPadAddToPlaylistButton")
    }

    private func favoriteButton(for track: Track) -> some View {
        PlayerFavoriteButton(trackID: track.id, size: 22, side: 44, tint: .white)
            .accessibilityIdentifier("immersiveFavoriteButton")
    }
}

struct NowPlayingTrackMoreMenu: View {
    @EnvironmentObject private var player: PlayerService
    let track: Track
    var tint: Color = .white
    var accessibilityID = "immersiveMoreMenu"
    var showsLyricsAdjustment = true
    var showsPlaybackControls = false
    var showsPlaybackPanels = false
    var usesPortraitStyle = true
    var onAddToPlaylist: (() -> Void)? = nil
    var onOpenDestination: ((Destination) -> Void)? = nil
    var animatesLyricsHeaderDots = false
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared

    #if os(iOS)
    @State private var lyricsDotsPulse: Date?
    #endif

    #if os(macOS)
    @EnvironmentObject private var settings: SettingsManager
    @State private var showsMorePopover = false
    #endif

    var body: some View {
        menu.task(id: usesPortraitStyle && player.showNowPlaying ? track.id : nil) {
            // Skipping through songs should not search for each of them.
            guard player.showNowPlaying, usesPortraitStyle,
                  (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            #if os(macOS)
            await PlaybackPlatforms.shared.prepare(track)
            #endif
        }
    }

    @ViewBuilder
    private var menu: some View {
        #if os(macOS)
        Button { showsMorePopover.toggle() } label: {
            moreButtonLabel
        }
        .buttonStyle(.pressable)
        .popover(isPresented: $showsMorePopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                if showsPlaybackPanels {
                    Button {
                        player.activePanel = player.activePanel == .lyrics ? nil : .lyrics
                        showsMorePopover = false
                    } label: { Label("歌词", systemImage: "quote.bubble") }
                    Button {
                        settings.showDesktopLyrics.toggle()
                        showsMorePopover = false
                    } label: { Label("桌面歌词", systemImage: "inset.filled.bottomthird.square") }
                    Button {
                        player.activePanel = player.activePanel == .queue ? nil : .queue
                        showsMorePopover = false
                    } label: { Label("播放列表", systemImage: "list.bullet") }
                    .disabled(player.isFMMode)
                    Divider()
                }
                menuContents
            }
            .padding(12)
            .frame(width: 286)
            .buttonStyle(LyricsMoreMenuRowStyle())
            // Submenus reuse the row button style so they match the other rows.
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("更多操作")
        .accessibilityIdentifier(accessibilityID)
        #else
        if animatesLyricsHeaderDots {
            // Keep the actual native Menu and its actions intact. UIKit can
            // snapshot the label on opening; the live dots must be a sibling.
            ZStack {
                moreButtonLabel
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Menu { menuContents } label: {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .tint(.white)
                .buttonStyle(.pressable)
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier(accessibilityID)
            }
            .frame(width:44,height:44)
            .background {
                LibraryMenuPulseWitness(enabled:true) { lyricsDotsPulse = Date() }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        } else {
            Menu { menuContents } label: { moreButtonLabel }
                .menuOrder(.fixed)
                .tint(.white)
                .buttonStyle(.pressable)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier(accessibilityID)
        }
        #endif
    }

    private var moreButtonLabel: some View {
        Group {
            #if os(iOS)
            if animatesLyricsHeaderDots {
                LibraryShortcutAnimatedGlyph(kind: .more, pulse: lyricsDotsPulse)
            } else {
                staticMoreGlyph
            }
            #else
            staticMoreGlyph
            #endif
        }
            .foregroundStyle(tint)
            .frame(width: usesPortraitStyle ? 40 : 44, height: usesPortraitStyle ? 40 : 44)
            .contentShape(Circle())
    }

    private var staticMoreGlyph: some View {
        Image(systemName: "ellipsis")
            .font(usesPortraitStyle ? .title3.weight(.semibold) : .system(size: 22, weight: .medium))
    }

    @ViewBuilder
    private var menuContents: some View {
        if usesPortraitStyle {
            portraitMenuContents
        } else {
            standardMenuContents
        }
    }

    @ViewBuilder
    private var portraitMenuContents: some View {
        if showsPlaybackControls {
            playbackControls
            Divider()
        }
        #if os(macOS)
        if track.localRelativePath == nil {
            PlaybackPlatformMenu(track: track)
            playbackSourceButton
        }
        #endif
        #if os(macOS)
        LyricsSourceMenu()
        #endif
        if showsLyricsAdjustment {
            lyricsTimingControls
        }
        #if os(iOS)
        Divider()
        SleepTimerMenu(player: player)
        #endif
        Divider()
        #if os(macOS)
        if track.album.id != 0 {
            let album = track.album
            Button { onOpenDestination?(.album(album.id)) } label: {
                Label("前往专辑：" + album.name, systemImage: "music.note.list")
            }
        }
        Menu {
            ForEach(track.artists.filter { $0.id != 0 }) { artist in
                Button(artist.name) { onOpenDestination?(.artist(artist.id)) }
            }
        } label: { Label("前往歌手", systemImage: "music.mic") }
        Divider()
        if let url = track.musicShareURL {
            ShareLink(item: url) { Label("分享", systemImage: "square.and.arrow.up") }
        }
        #if os(macOS)
        if track.localRelativePath == nil { TrackDownloadActions(track: track, showsIcons: true) }
        #endif
        #endif
    }

    private var playbackSourceButton: some View {
        Button {
            #if os(macOS)
            showsMorePopover = false
            #endif
            MeteredDownloadCenter.shared.playbackSourceRequest = DownloadSourceRequest(track: track)
        } label: {
            Label("音源优选", systemImage: "slider.horizontal.3")
        }
        .disabled(player.currentTrack?.id != track.id)
        .accessibilityIdentifier("playbackSourcePicker")
    }

    @ViewBuilder
    private var standardMenuContents: some View {
        if showsPlaybackControls {
            playbackControls
            Divider()
        }
        if let shareURL = track.musicShareURL {
            Button {
                Platform.copyToPasteboard(string: shareURL.absoluteString)
                ToastCenter.shared.show(HapticL10n.string( "链接已复制"))
                #if os(macOS)
                showsMorePopover = false
                #endif
            } label: {
                Label("复制链接", systemImage: "link")
            }
        }

        #if os(iOS)
        Divider()
        SleepTimerMenu(player: player)
        #endif

        Divider()
        #if os(macOS)
        if track.localRelativePath == nil {
            PlaybackPlatformMenu(track: track)
            playbackSourceButton
        }
        #endif
        #if os(macOS)
        LyricsSourceMenu()
        #endif
        if showsLyricsAdjustment {
            lyricsTimingControls
        }

        Divider()
        #if os(macOS)
        if track.localRelativePath == nil { TrackDownloadActions(track: track, showsIcons: true) }
        #endif
    }

    @ViewBuilder
    private var playbackControls: some View {
        if player.isFMMode {
            Button { player.fmTrash() } label: {
                Label("不喜欢，换一首", systemImage: "trash")
            }
        } else {
            #if os(macOS)
            Button { player.cycleQueueOrder() } label: {
                Label(player.queueOrder.controlHelp, systemImage: player.queueOrder.symbolName)
            }
            #else
            Toggle(isOn: Binding(get: { player.shuffleEnabled }, set: { _ in player.toggleShuffle() })) {
                Label("随机播放", systemImage: "shuffle")
            }
            #endif
            Button { player.cycleRepeatMode() } label: {
                Label(player.repeatMode == .one ? "单曲循环" : (player.repeatMode == .off ? "循环关闭" : "列表循环"),
                      systemImage: player.repeatMode == .one ? "repeat.1" : "repeat")
            }
        }
        #if os(iOS)
        Button {
            player.activePanel = player.activePanel == .queue ? nil : .queue
        } label: {
            Label("播放列表", systemImage: "list.bullet")
        }
        .disabled(player.isFMMode)
        #endif
    }

    @ViewBuilder
    private var lyricsTimingControls: some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            lyricsTimingButtons.menuActionDismissBehavior(.disabled)
        } else {
            lyricsTimingButtons
        }
        #else
        VStack(alignment: .leading, spacing: 10) {
            Text("歌词时间调节")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                timingButton("-0.2s", symbol: "arrow.left") {
                    player.adjustLyricsTiming(by: -2)
                }
                timingButton("还原", symbol: "arrow.counterclockwise") {
                    player.setLyricsTiming(steps: 0)
                }
                timingButton("+0.2s", symbol: "arrow.right") {
                    player.adjustLyricsTiming(by: 2)
                }
            }
        }
        .padding(.vertical, 4)
        .disabled(player.lyrics?.isEmpty != false || player.currentTrack?.id != track.id)
        #endif
    }

    #if os(macOS)
    private func timingButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 21, weight: .medium))
                    .frame(height: 25)
                Text(title)
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel(title)
    }
    #endif

    #if os(iOS)
    private var lyricsTimingButtons: some View {
        ControlGroup {
            Button {
                player.adjustLyricsTiming(by: -2)
            } label: {
                lyricsTimingLabel("-0.2s", image: "LyricsTimingEarlier")
            }
            .accessibilityLabel("歌词快了，延后零点二秒")

            Button {
                player.setLyricsTiming(steps: 0)
            } label: {
                lyricsTimingLabel("还原", image: "LyricsTimingReset")
            }
            .accessibilityLabel("还原歌词时间")

            Button {
                player.adjustLyricsTiming(by: 2)
            } label: {
                lyricsTimingLabel("+0.2s", image: "LyricsTimingLater")
            }
            .accessibilityLabel("歌词慢了，提前零点二秒")
        }
        .disabled(player.lyrics?.isEmpty != false || player.currentTrack?.id != track.id)
    }

    private func lyricsTimingLabel(_ title: String, image: String) -> some View {
        Label {
            Text(title)
                .font(.system(size: 12))
        } icon: {
            Image(image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(.white)
        }
    }
    #endif

}


#if os(macOS)
private struct LyricsMoreMenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .background(configuration.isPressed ? Color.primary.opacity(0.1) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
    }
}
#endif

// MARK: - Scrubber (white-on-dark variant)

/// What the scrubber's refresh task depends on; a change restarts it.
private struct ScrubberTick: Equatable {
    var interval: TimeInterval
    var running: Bool
}

struct NowPlayingScrubber: View {
    var showsRemainingTime = false
    var rowHeight: CGFloat = 44
    var trackHeight: CGFloat = NowPlayingSliderStyle.trackHeight
    var tint: Color = .white
    var showsQualityControl = true
    var alignsWithTrackSummary = false
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var clock = PlayerService.shared.clock
    @ObservedObject private var windowVisibility = MainWindowVisibility.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var isDragging = false
    @State private var dragProgress: Double = 0
    @State private var dragDuration: TimeInterval = 0
    @State private var dragTrackID: Int?
    @State private var cancelledDuringGesture = false
    @State private var tick: UInt = 0

    private var updatesContinuously: Bool {
        player.isPlaying && !player.isBuffering && !isDragging
            && windowVisibility.isVisible && scenePhase != .background
    }

    var body: some View {
        // Read the engine clock without publishing per-frame playback updates
        // to the rest of the player; see `refreshInterval(width:)` for the rate.
        // No TimelineView: on macOS a running one, whatever its schedule, kept
        // the hosting view re-laying out the whole window on every display
        // frame for as long as music played. A sleeping task bumps `tick`, and
        // reading it here re-runs this body, which samples the live clock.
        let _ = tick
        GeometryReader { geo in
            let interval = refreshInterval(width: geo.size.width)
            let duration = isDragging ? dragDuration : player.duration
            let position = isDragging ? dragProgress : player.livePlaybackTime
            let elapsed = position.isFinite ? max(position, 0) : clock.progress
            let fraction = duration.isFinite && duration > 0 ? min(elapsed / duration, 1) : 0
            scrubber(fraction: fraction, elapsed: elapsed, size: geo.size)
                .task(id: ScrubberTick(interval: interval, running: updatesContinuously)) {
                    guard updatesContinuously else { return }
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(interval))
                        guard !Task.isCancelled else { return }
                        self.tick &+= 1
                    }
                }
        }
        .frame(height: rowHeight)
        // Keep quality controls outside the seek gesture's subtree.
        .overlay(alignment: .bottom) {
            if showsQualityControl {
                NowPlayingQualityControl()
                    .frame(width: 148, height: 24)
                    .contentShape(Rectangle())
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nowPlayingProgress")
        .onChange(of: player.currentTrack?.id) { _ in
            if isDragging {
                cancelledDuringGesture = true
                cancelScrubbing()
            }
        }
        .onDisappear { cancelScrubbing() }
    }

    private func scrubber(fraction: Double, elapsed: TimeInterval, size: CGSize) -> some View {
        VStack(spacing: 5) {
            PlayerSlider(fraction: fraction, fillColor: tint,
                         trackColor: tint.opacity(NowPlayingSliderStyle.trackOpacity),
                         trackHeight: trackHeight, onChanged: { value in
                guard !cancelledDuringGesture else { return }
                if !isDragging {
                    guard player.duration.isFinite, player.duration > 0 else { return }
                    dragDuration = player.duration
                    dragTrackID = player.currentTrack?.id
                    isDragging = true
                    player.isScrubbing = true
                }
                guard dragTrackID == player.currentTrack?.id else {
                    cancelledDuringGesture = true
                    cancelScrubbing()
                    return
                }
                dragProgress = value * dragDuration
            }, onEnded: { value in
                if isDragging, dragTrackID == player.currentTrack?.id {
                    player.seek(to: value * dragDuration)
                }
                cancelScrubbing()
                cancelledDuringGesture = false
            }, onCancelled: {
                cancelScrubbing()
                cancelledDuringGesture = false
            })
            .frame(height: 24)
            // The dock title is centered 9.5pt above the summary's midpoint.
            .offset(y: alignsWithTrackSummary ? -(16 + 3) / 2 : 0)

            if !alignsWithTrackSummary {
                timeLabels(elapsed: elapsed)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay {
            if alignsWithTrackSummary {
                // Match the dock's 18pt title + 3pt gap above its 16pt artist line.
                timeLabels(elapsed: elapsed).offset(y: (18 + 3) / 2)
            }
        }
    }

    /// Steps the fill about half a point (a pixel on Retina) at a time: a
    /// four-minute song on a 400 pt bar moves under 2 pt a second, so a fixed
    /// 30 Hz spent most ticks re-rendering and re-laying out the window for no
    /// visible change. Never slower than the time labels need, never faster
    /// than 30 Hz.
    private func refreshInterval(width: CGFloat) -> TimeInterval {
        let duration = player.duration
        guard duration.isFinite, duration > 0, width > 0 else { return 1.0 / 30 }
        return min(max(duration / Double(width) * 0.5, 1.0 / 30), 0.25)
    }

    private func timeLabels(elapsed: TimeInterval) -> some View {
        HStack {
            Text(Formatters.duration(elapsed))
                .accessibilityIdentifier("nowPlayingElapsedTime")
            Spacer()
            if showsRemainingTime {
                Text("−" + Formatters.duration(max(0, player.duration - elapsed)))
                    .accessibilityIdentifier("nowPlayingRemainingTime")
            } else {
                Text(Formatters.duration(player.duration))
            }
        }
        .font(Theme.Typography.caption.monospacedDigit())
        .foregroundStyle(tint.opacity(0.55))
    }

    private func cancelScrubbing() {
        guard isDragging else { return }
        isDragging = false
        dragTrackID = nil
        dragDuration = 0
        player.isScrubbing = false
    }


}

// MARK: - Mini lyrics (compact now-playing)


/// Moves the current song to another platform; no account is needed to find it there.
private struct PlaybackPlatformMenu: View {
    let track: Track
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var mode = AggregateMode.shared
    @ObservedObject private var platforms = PlaybackPlatforms.shared

    var body: some View {
        let providers = platforms.providers(for: track)
        if providers.contains(where: { $0 != track.provider }) {
            Menu {
                ForEach(providers) { provider in
                    let missing = platforms.isMissing(track, on: provider)
                    Button {
                        Task { await platforms.switchCurrent(track, to: provider, player: player) }
                    } label: {
                        if provider == track.provider {
                            Label(provider.name, systemImage: "checkmark")
                        } else {
                            Text(missing ? HapticL10n.string( "\(provider.name)（暂无此歌曲）") : provider.name)
                        }
                    }
                    .disabled(missing)
                }
            } label: {
                Label(platforms.switchingTo == nil ? "播放平台" : "播放平台（切换中…）", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(platforms.switchingTo != nil || player.currentTrack?.id != track.id)
            .accessibilityIdentifier("playbackPlatformMenu")
        }
    }
}

/// Shared by the iPad/iPhone detail controls and the desktop detail menu.
private struct LyricsSourceMenu: View {
    @EnvironmentObject private var player: PlayerService
    @Environment(\.locale) private var locale

    private var selectedSourceTitle: String {
        let mode = LyricsSource.saved(for: player.currentTrack?.id ?? 0)
        if mode == .automatic && player.lyricsSourceLoading { return HapticL10n.raw("自动优选中…",locale:locale) }
        guard let source = player.resolvedLyricsSource else { return "" }
        let wordTimed = player.lyrics?.lines.contains { ($0.words?.count ?? 0) > 1 } == true
        let format = player.lyrics?.isInstrumental == true ? "纯音乐" : (wordTimed ? "逐字歌词" : "逐行歌词")
        return HapticL10n.string("当前：\(HapticL10n.raw(source.title,locale:locale)) · \(HapticL10n.raw(format,locale:locale))",locale:locale)
    }

    var body: some View {
        Menu {
            ForEach(player.currentTrack?.localRelativePath == nil ? LyricsSource.allCases : LyricsSource.localChoices) { source in
                Button {
                    Task { await player.selectLyricsSource(source) }
                } label: {
                    if source == player.lyricsSource {
                        Label(HapticL10n.raw(source.title,locale:locale), systemImage: "checkmark")
                    } else {
                        Text(HapticL10n.raw(source.title,locale:locale))
                    }
                }
            }
            if !selectedSourceTitle.isEmpty {
                Divider()
                Text(selectedSourceTitle)
            }
        } label: {
            Label(player.lyricsSourceLoading ? "歌词来源（加载中…）" : "歌词来源", systemImage: "quote.bubble")
        }
        .disabled(player.currentTrack == nil)
        .accessibilityIdentifier("lyricsSourceMenu")
    }
}

#if os(iOS)
private struct PortraitSingButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

private struct PortraitControlsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
#endif

enum NowPlayingContentPage: Equatable {
    case lyrics, queue, comments
    case playlist(Track)
}

private struct PlaylistPanelSelectedKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var playlistPanelSelected: Bool {
        get { self[PlaylistPanelSelectedKey.self] }
        set { self[PlaylistPanelSelectedKey.self] = newValue }
    }
}

#if os(macOS)
/// The player's top handle: click to close, or drag down to pull the player
/// away and release past the threshold to close it.
private struct DesktopPlayerHandle: View {
    let close: () -> Void
    @Environment(\.desktopNowPlayingDrag) private var drag
    @State private var isDragging = false
    @State private var isHovering = false

    var body: some View {
        Capsule().fill(.white.opacity(isDragging || isHovering ? 0.6 : 0.38))
            .frame(width: 44, height: NowPlayingSplitGeometry.handleHeight)
            .frame(width: 120, height: 24, alignment: .top)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: isDragging || isHovering)
            .onHover { isHovering = $0 }
            .gesture(
                // Global space: the surface moves under the pointer while dragging.
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        let moved = abs(value.translation.height) > 3 || abs(value.translation.width) > 3
                        guard isDragging || moved else { return }
                        isDragging = true
                        drag?.changed(value.translation.height)
                    }
                    .onEnded { value in
                        guard isDragging else {
                            close()
                            return
                        }
                        isDragging = false
                        let shouldClose = drag?.ended(value.translation.height,
                                                      value.predictedEndTranslation.height) ?? false
                        if shouldClose { close() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("收起播放页")
            .accessibilityHint("向下拖动或点按以收起")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { close() }
    }
}
#endif
