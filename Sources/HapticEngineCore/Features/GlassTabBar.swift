import SwiftUI
import Combine

enum IOSTab: Hashable {
    case home, search, library
}

extension IOSTab {
    /// Bottom navigation order shared by iPhone and compact windows.
    static let barItems: [GlassTabBar.Item] = [
        .init(tab: .home, title: "推荐", icon: "house"),
        .init(tab: .search, title: "协议", icon: "doc.text.fill"),
        .init(tab: .library, title: "设置", icon: "gearshape.fill"),
    ]
}

private struct CompactWindowLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var compactWindowLayout: Bool {
        get { self[CompactWindowLayoutKey.self] }
        set { self[CompactWindowLayoutKey.self] = newValue }
    }
}

/// The phone presentation is shared by iPhone and every compact app window.
struct PhonePageLayout: DynamicProperty {
    var contentInset: CGFloat { isEnabled ? Theme.Spacing.phonePage : Theme.Layout.contentInset }
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    var isEnabled: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone || compactWindowLayout
        #else
        compactWindowLayout
        #endif
    }
}

enum WindowLayout {
    static let compactWidth: CGFloat = 760
    #if os(macOS)
    // Playback needs more room for two columns than browsing with a sidebar.
    static let singleColumnPlayerWidth: CGFloat = 1180
    #endif
    static let minimumWidth: CGFloat = 360
}


/// The navigation capsule stays fully expanded; every tab, search included,
/// is a regular item in it.
struct GlassTabBar: View {
    struct Item: Identifiable {
        let tab: IOSTab
        let title: LocalizedStringKey
        let icon: String
        var id: IOSTab { tab }
    }

    let items: [Item]
    @Binding var selection: IOSTab
    var onReselect: (IOSTab) -> Void = { _ in }
    var onTapItem: (IOSTab) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Finger x (in content space) while actively dragging the pill; nil at rest.
    @State private var dragX: CGFloat?
    @State private var isDragging = false

    private let innerInset: CGFloat = 4
    private let contentHeight: CGFloat = 56
    private var settle: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.82)
    }

    var body: some View {
        GeometryReader { geo in
            let count = max(items.count, 1)
            let cellW = max(geo.size.width, 1) / CGFloat(count)
            let selectedIndex = items.firstIndex { $0.tab == selection } ?? 0
            let restX = cellW * (CGFloat(selectedIndex) + 0.5)
            let pillX = isDragging
                ? min(max(dragX ?? restX, cellW / 2), geo.size.width - cellW / 2)
                : restX

            ZStack(alignment: .leading) {
                selectionPill
                    .frame(width: cellW - 8, height: contentHeight)
                    .position(x: pillX, y: geo.size.height / 2)

                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        onTapItem(item.tab)
                        if selection == item.tab { onReselect(item.tab) }
                        else { withAnimation(settle) { selection = item.tab } }
                    } label: {
                        itemLabel(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == item.tab ? .isSelected : [])
                    .frame(width: cellW, height: contentHeight)
                    .position(x: cellW * (CGFloat(index) + 0.5), y: contentHeight / 2)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(cellW: cellW, count: count))
        }
        .frame(height: contentHeight)
        .padding(innerInset)
        .blocksTouchPassThrough(in: Capsule())
        .modifier(LegacyTabSurface())
    }

    private func itemLabel(_ item: GlassTabBar.Item) -> some View {
        let isSelected = selection == item.tab
        return VStack(spacing: 3) {
            Group {
                if item.icon == NavigationSymbol.library {
                    LibraryStackIcon().frame(width: 26, height: 26)
                } else {
                    Image(systemName: item.icon)
                        .font(.system(size: 23, weight: .semibold))
                        .symbolVariant(.fill)
                }
            }
            Text(item.title)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(isSelected
                         ? AnyShapeStyle(Theme.accent)
                         : AnyShapeStyle(Color.primary.opacity(0.8)))
        .appPageElementMotion(.button)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    /// The sliding indicator — a bar-height capsule with Telegram's faint tint.
    private var selectionPill: some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark
                  ? Color.white.opacity(0.10)
                  : Color.black.opacity(0.075))
    }

    private func index(for x: CGFloat, cellW: CGFloat, count: Int) -> Int {
        min(max(Int(x / cellW), 0), count - 1)
    }

    private func dragGesture(cellW: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                // Wait for a clear horizontal intent before "lifting" the pill,
                // so a plain tap slides rather than teleporting to the finger.
                guard abs(value.translation.width) > abs(value.translation.height), !items.isEmpty else { return }
                if !isDragging && abs(value.translation.width) < 8 { return }
                isDragging = true
                dragX = value.location.x
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                if tab != selection { selection = tab }   // live switch, pill tracks finger
            }
            .onEnded { value in
                guard isDragging, !items.isEmpty else { return }
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                withAnimation(settle) { selection = tab; dragX = nil; isDragging = false }
            }
    }
}

/// Shared floating glass material for the tab capsule.
struct LegacyTabSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.modifier(FloatingGlassSurface(shape: Capsule()))
    }
}

/// Renders mini-player content inside either a system-owned tab accessory or
/// the material-backed compatibility overlay used before iOS 26.
///
/// Do not add a background for `bottomAccessory` or `inlineAccessory`: the
/// tab view owns their Liquid Glass surface and adding another material creates
/// a visibly nested card.
/// The accessory only renders a tiny subset of PlayerService. Coalesce
/// the original synchronous publications into one visual snapshot per
/// run loop; unrelated lyrics, queue and diagnostics no longer rebuild it.
@MainActor
private final class MiniPlayerDisplayState: ObservableObject {
    struct Snapshot:Equatable {
        let trackID:Int?
        let title:String?
        let artist:String?
        let artwork:URL?
        let fm:Bool
    }
    static let shared=MiniPlayerDisplayState()
    @Published private(set) var snapshot:Snapshot
    private var subscription:AnyCancellable?
    private var pending:Snapshot?
    private var scheduled=false
    private init() {
        let player=PlayerService.shared
        snapshot=Self.read(player.currentTrack,fm:player.isFMMode)
        // Track metadata is not a playback toggle or a buffer progress event.
        // Only these two publishers can invalidate the artwork/title region.
        subscription=Publishers.CombineLatest(player.$currentTrack,player.$isFMMode)
            .map{Self.read($0.0,fm:$0.1)}
            .removeDuplicates()
            .sink { [weak self] next in self?.enqueue(next) }
    }
    private func enqueue(_ next:Snapshot) {
        pending=next
        guard !scheduled else{return}
        scheduled=true
        DispatchQueue.main.async { [weak self] in
            guard let self else{return}
            self.scheduled=false
            guard let next=self.pending else{return}
            self.pending=nil
            if self.snapshot != next {self.snapshot=next}
        }
    }
    private static func read(_ track:Track?,fm:Bool)->Snapshot {
        .init(trackID:track?.id,title:track?.name,artist:track?.artistNames,
              artwork:track?.album.picUrl?.resizedImageURL(128),fm:fm)
    }
}

@MainActor
private final class MiniPlayerPlayPauseDisplay:ObservableObject {
    struct Snapshot:Equatable {let loading:Bool;let playing:Bool}
    static let shared=MiniPlayerPlayPauseDisplay()
    @Published private(set) var snapshot:Snapshot
    private var subscription:AnyCancellable?
    private var queued=false
    private init() {
        let player=PlayerService.shared
        snapshot=Self.read(player)
        #if os(iOS)
        let updates = player.objectWillChange.merge(with: player.miniTransportIntentChanged).eraseToAnyPublisher()
        #else
        let updates = player.objectWillChange.eraseToAnyPublisher()
        #endif
        subscription=updates.sink { [weak self] _ in
            guard let self,!self.queued else{return}
            self.queued=true
            DispatchQueue.main.async { [weak self] in
                guard let self else{return}
                self.queued=false
                let next=Self.read(PlayerService.shared)
                if self.snapshot != next {self.snapshot=next}
            }
        }
    }
    private static func read(_ player:PlayerService)->Snapshot {
        #if os(iOS)
        return .init(loading:player.showsPlaybackLoading && player.pendingMiniTransportPlayback != false,
                     playing:player.miniTransportIsPlaying)
        #else
        return .init(loading:player.showsPlaybackLoading,playing:player.isPlaying)
        #endif
    }
}

struct IOSMiniPlayerBar: View {
    enum Presentation {
        case bottomAccessory
        case inlineAccessory
        case legacyOverlay
        case landscapeOverlay
        case compactOverlay

        var isInline: Bool { self == .inlineAccessory || self == .compactOverlay }
        var drawsBackground: Bool { self == .legacyOverlay || self == .landscapeOverlay || self == .compactOverlay }
    }

    private let player = PlayerService.shared
    @ObservedObject private var display = MiniPlayerDisplayState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var transportPressed = false
    @State private var previousMotion: MiniTransportMotionCue?
    @State private var nextMotion: MiniTransportMotionCue?
    @State private var playPauseMotion: MiniTransportMotionCue?
    #if os(iOS)
    @State private var trackSummaryPulse = MiniTransportPulseState()
    @State private var trackSummaryRun: MiniSummaryRenderRun?
    #endif
    #if os(iOS)
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.30, dampingFraction: 0.80)))
    private var upwardPreview: CGFloat = 0
    #endif
    let presentation: Presentation
    var tabMotion: Date?
    var tabMotionChannel:AppChromePulseChannel? = nil
    @State private var receivedTabMotion:Date?
    var onTransportControlTap: ((Date) -> Void)?
    var onSummaryControlTap: (() -> Void)?
    
    private var phoneTransportMotion: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    /// The existing drag takes precedence over decorative glyph frames.
    /// This never alters its translation, gesture competition, or thresholds.
    private var previewingUpwardDrag: Bool {
        #if os(iOS)
        upwardPreview > 0
        #else
        false
        #endif
    }

    private var tabCue: MiniTransportMotionCue? {
        [tabMotion,receivedTabMotion].compactMap{$0}.max().map { .init(date: $0, grouped: true) }
    }

    private var sharedCue: MiniTransportMotionCue? {
        .latest(playPauseMotion, .latest(previousMotion, .latest(nextMotion, tabCue)))
    }

    var body: some View {
        playerBarSurface
            .modifier(MiniPlayerTransportScale(isPressed: transportPressed, reduceMotion: reduceMotion))
            #if os(iOS)
            .scaleEffect(reduceMotion ? 1 : 1 + 0.045 * upwardPreview / 36)
            .offset(y: reduceMotion ? 0 : -upwardPreview)
            #endif
            .onPreferenceChange(MiniPlayerTransportPressKey.self) { pressed in
                guard pressed != transportPressed else { return }
                // Publish the press state without animating the entire accessory.
                // Playback and loading can update in the same render pass.
                transportPressed = pressed
            }
            .onReceive(tabMotionChannel?.events ?? AppChromePulseChannel.empty) { stamp in
                guard let stamp,Date().timeIntervalSince(stamp)<AppTabMotionTiming.duration,
                      receivedTabMotion.map({stamp>$0}) ?? true else{return}
                receivedTabMotion=stamp
            }
            .onDisappear { transportPressed = false }
            .simultaneousGesture(expandGesture)
    }

    @ViewBuilder
    private var playerBarSurface: some View {
        if presentation.drawsBackground {
            content
                .blocksTouchPassThrough(in: Capsule())
                .modifier(FloatingGlassSurface(shape: Capsule()))
        } else {
            content
        }
    }

    // Cover, type, control sizes and spacing follow MeloX's iOS mini player.
    private var content: some View {
        HStack(spacing: presentation.isInline ? 8 : 10) {
            Button {
                onSummaryControlTap?()
                showNowPlaying()
            } label: {
                trackSummary
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint("打开正在播放")

            if !presentation.isInline {
                PlayerTransportButton(icon: "backward.fill", label: "上一首", size: controlIconSize,
                                      width: controlSize, tint: PlayerControlAppearance.barTint, height: controlSize, disabled: display.snapshot.fm,
                                      miniMotionGlyph: phoneTransportMotion,
                                      suspendsMiniMotion: previewingUpwardDrag,
                                      miniMotion: .latest(sharedCue, previousMotion),
                                      action: {
                                          let tap=Date()
                                          if phoneTransportMotion && !reduceMotion { previousMotion = .init(date: tap, grouped: true) }
                                          player.previous()
                                          onTransportControlTap?(tap)
                                      })
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }

            miniPlayPauseButton

            if !presentation.isInline {
                PlayerTransportButton(icon: "forward.fill", label: "下一首", size: controlIconSize,
                                      width: controlSize, tint: PlayerControlAppearance.barTint, height: controlSize,
                                      miniMotionGlyph: phoneTransportMotion,
                                      suspendsMiniMotion: previewingUpwardDrag,
                                      miniMotion: .latest(sharedCue, nextMotion),
                                      action: {
                                          let tap=Date()
                                          if phoneTransportMotion && !reduceMotion { nextMotion = .init(date: tap, grouped: true) }
                                          player.next()
                                          onTransportControlTap?(tap)
                                      })
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }
        }
        .padding(.horizontal, presentation.isInline ? 8 : 12)
        .padding(.vertical, presentation == .landscapeOverlay ? (LandscapeChromeBar.shortcutSide - artworkSize) / 2 : (presentation.isInline ? 3 : 6))
        .frame(maxWidth: .infinity)
        .frame(height: presentation == .landscapeOverlay ? LandscapeChromeBar.shortcutSide : nil)
    }

    private var miniPlayPauseButton: some View {
        MiniPlayerPlayPauseControl(cue:sharedCue,phoneTransportMotion:phoneTransportMotion,
                                   previewingUpwardDrag:previewingUpwardDrag,
                                   controlSize:controlSize,controlIconSize:controlIconSize) {
            let tap=Date()
            if phoneTransportMotion && !reduceMotion {
                #if os(iOS)
                playPauseMotion = .init(date:tap,grouped:true,wasPlaying:player.miniTransportIsPlaying)
                #else
                playPauseMotion = .init(date:tap,grouped:true,wasPlaying:player.isPlaying)
                #endif
            }
            onTransportControlTap?(tap)
            #if os(iOS)
            player.requestMiniTransportToggle()
            #else
            player.togglePlayPause()
            #endif
        }
    }

    @ViewBuilder private var trackSummary: some View {
        #if os(iOS)
        let cue = MiniTransportMotionCue.latest(sharedCue, .latest(previousMotion, nextMotion))
        let enabled = phoneTransportMotion && !reduceMotion
        trackSummaryContent(run: enabled && !previewingUpwardDrag ? trackSummaryRun : nil)
            .onAppear { startSummary(cue,enabled:enabled) }
            .onChange(of: cue) { startSummary($0,enabled:enabled) }
            .onChange(of: enabled) { active in
                if !active { suspendSummary(cue) }
                else { startSummary(cue,enabled:true) }
            }
            .onChange(of: previewingUpwardDrag) { suspended in
                if suspended { suspendSummary(cue) }
            }
            .onDisappear { suspendSummary(cue) }
        #else
        trackSummaryContent(run:nil)
        #endif
    }

    #if os(iOS)
    private func startSummary(_ cue: MiniTransportMotionCue?,enabled:Bool) {
        guard cue != trackSummaryRun?.cue else { return }
        guard trackSummaryPulse.start(cue,enabled:enabled,suspended:previewingUpwardDrag,now:Date(),
                                      duration:AppTabMotionTiming.duration) != nil,
              let cue, let next = MiniSummaryRenderRun.next(cue:cue,now:Date(),
                         uptime:ProcessInfo.processInfo.systemUptime,previous:trackSummaryRun) else { return }
        withAnimation(.linear(duration:next.duration)) { trackSummaryRun=next }
    }
    private func suspendSummary(_ cue: MiniTransportMotionCue?) {
        trackSummaryPulse.suspend(cue)
        var t=Transaction();t.disablesAnimations=true
        withTransaction(t) { trackSummaryRun=nil }
    }
    #endif

    private func trackSummaryContent(run: MiniSummaryRenderRun?) -> some View {
        HStack(spacing: presentation.isInline ? 8 : 10) {
            MiniSummaryArtwork(url:display.snapshot.artwork,size:artworkSize,corner:presentation.isInline ? 8:9, empty: display.snapshot.title == nil)
                .equatable()
                #if os(iOS)
                .modifier(MiniSummaryAffineEffect(part:.artwork,progress:run?.target ?? 0,run:run).ignoredByLayout())
                #endif
            VStack(alignment:.leading,spacing:1) {
                Text(display.snapshot.title ?? HapticL10n.string("未在播放"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    #if os(iOS)
                    .modifier(MiniSummaryAffineEffect(part:.title,progress:run?.target ?? 0,run:run).ignoredByLayout())
                    #endif
                if !presentation.isInline {
                    Text(display.snapshot.artist ?? HapticL10n.raw("触感引擎"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        #if os(iOS)
                        .modifier(MiniSummaryAffineEffect(part:.subtitle,progress:run?.target ?? 0,run:run).ignoredByLayout())
                        #endif
                }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .contentShape(Rectangle())
        .frame(maxWidth:.infinity,alignment:.leading)
    }

    private var artworkSize: CGFloat {
        presentation.isInline ? 30 : 40
    }

    /// 36pt hit area with a `.title3`-sized (20pt) symbol.
    private let controlSize: CGFloat = 36
    private let controlIconSize: CGFloat = 20

    private var nowPlayingAccessibilityLabel: String {
        let title = display.snapshot.title ?? HapticL10n.string( "正在播放")
        guard let artist = display.snapshot.artist, !artist.isEmpty else {
            return title
        }
        return "\(title)，\(artist)"
    }

    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            #if os(iOS)
            .updating($upwardPreview) { value, preview, transaction in
                guard player.hasCurrentTrack, !reduceMotion,
                      -value.translation.height > abs(value.translation.width) || preview > 0 else { return }
                let travel = max(0, -value.translation.height)
                transaction.animation = nil
                preview = 36 * travel / (36 + travel)
            }
            #endif
            .onEnded { value in
                #if os(iOS)
                guard max(-value.translation.height, -value.predictedEndTranslation.height)
                    > abs(value.translation.width), NowPlayingPresentationMetrics.shouldExpandFromMiniPlayer(
                    translation: value.translation.height,
                    predictedTranslation: value.predictedEndTranslation.height
                ) else { return }
                #else
                guard value.translation.height < -24 || value.predictedEndTranslation.height < -60 else { return }
                #endif
                openNowPlayingAfterPull()
            }
    }

    private func openNowPlayingAfterPull() {
        #if os(iOS)
        if #available(iOS 26.0, *), !presentation.drawsBackground {
            guard let track = player.currentTrack else { return }
            let id = track.id
            let provider = track.provider
            let localPath = track.localRelativePath
            // The native accessory's gesture reset and the zoom source layout
            // are committed after onEnded. Request the cover on a separate update,
            // so it never relies on a later playback-button action to re-render.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.032) { [weak player] in
                guard let player, !player.showNowPlaying,
                      UIApplication.shared.applicationState == .active,
                      let current = player.currentTrack, current.id == id,
                      current.provider == provider, current.localRelativePath == localPath else { return }
                player.showNowPlaying = true
            }
            return
        }
        #endif
        showNowPlaying()
    }

    private func showNowPlaying() {
        // The bar stays visible while idle; there is no player page to open yet.
        guard player.hasCurrentTrack else { return }
        #if os(iOS)
        if #available(iOS 18.0, *) {
            player.showNowPlaying = true
        } else {
            withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = true
            }
        }
        #else
        withAnimation(AppAnimation.smooth) { player.showNowPlaying = true }
        #endif
    }
}

/// A playback-intent change invalidates just this button, not the cover,
/// text, outer Liquid Glass and previous/next views.
private struct MiniPlayerPlayPauseControl:View {
    let cue:MiniTransportMotionCue?
    let phoneTransportMotion:Bool
    let previewingUpwardDrag:Bool
    let controlSize:CGFloat
    let controlIconSize:CGFloat
    let action:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var display=MiniPlayerPlayPauseDisplay.shared
    @State private var transportLoadingReady=false

    var body:some View {
        let loading=display.snapshot.loading
        let playing=display.snapshot.playing
        let showLoadingIndicator=loading && transportLoadingReady
        let tint=PlayerControlAppearance.barTint
        Button(action:action) {
            ZStack {
                miniPlayPauseGlyph(playing:playing,tint:tint,cue:cue)
                    .frame(width:controlSize,height:controlSize)
                    .opacity(showLoadingIndicator ? 0:1)
                if showLoadingIndicator {ProgressView().tint(tint).transition(.identity)}
            }
            .frame(width:controlSize,height:controlSize)
            .contentShape(Rectangle())
            .foregroundStyle(tint)
        }
        .buttonStyle(MiniPlayerTransportPressStyle())
        .accessibilityLabel(showLoadingIndicator ? "正在加载" : (playing ? "暂停" : "播放"))
        .task(id:loading) {
            transportLoadingReady=false
            guard loading else{return}
            do {try await Task.sleep(for:.milliseconds(150))} catch {return}
            guard !Task.isCancelled else{return}
            transportLoadingReady=true
        }
        .onDisappear {transportLoadingReady=false}
    }

    @ViewBuilder private func miniPlayPauseGlyph(
        playing: Bool, tint: Color, cue: MiniTransportMotionCue?
    ) -> some View {
        #if os(iOS)
        if phoneTransportMotion && !reduceMotion {
            MiniTransportAnimatedGlyph(kind: .toggle, tint: tint, size: controlIconSize,
                                       cue: cue, playing: playing, suspendsMotion: previewingUpwardDrag)
        } else {
            nativeMiniPlaybackGlyph(playing)
        }
        #else
        nativeMiniPlaybackGlyph(playing)
        #endif
    }

    private func nativeMiniPlaybackGlyph(_ playing: Bool) -> some View {
        ZStack {
            Image(systemName: "play.fill").opacity(playing ? 0 : 1)
            Image(systemName: "pause.fill").opacity(playing ? 1 : 0)
        }
        .font(.system(size: controlIconSize, weight: .semibold))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: playing)
    }

}

private struct MiniSummaryArtwork:View,Equatable {
    let url:URL?
    let size:CGFloat
    let corner:CGFloat
    let empty: Bool
    var body:some View {
        Group {
            if empty { Image("HapticEngineEmptyArtwork").resizable().scaledToFill() }
            else { CachedAsyncImage(url:url) }
        }
            .frame(width:size,height:size)
            .clipShape(RoundedRectangle(cornerRadius:corner,style:.continuous))
            .shadow(color:.black.opacity(0.15),radius:4,y:1)
    }
}

/// Where the round buttons beside the mini player lead.
enum LandscapeShortcut: Hashable {
    case tab(IOSTab)
    case library(Destination)

    static let leading: [LandscapeShortcut] = [.tab(.home), .tab(.search), .tab(.library)]
    static let trailing: [LandscapeShortcut] = [.library(.downloaded)]

    var icon: String {
        switch self {
        case .tab(.home): return "house"
        case .tab(.search): return "doc.text.fill"
        case .tab(.library): return "gearshape.fill"
        case .library(.cloud): return "icloud"
        case .library(.recents): return "clock"
        case .library(.downloaded): return "arrow.down"
        default: return "star"
        }
    }

    var title: String {
        switch self {
        case .tab(.home): return HapticL10n.string( "推荐")
        case .tab(.search): return HapticL10n.string( "协议")
        case .tab(.library): return HapticL10n.string( "设置")
        case .library(.cloud): return HapticL10n.string( "云盘")
        case .library(.recents): return HapticL10n.string( "最近")
        case .library(.downloaded): return HapticL10n.string( "本地歌曲")
        default: return HapticL10n.string( "收藏")
        }
    }
}


/// The iPhone's landscape chrome: round shortcuts on both sides of the mini player,
/// in place of the tab bar. Laid out against the whole screen, so it sits the same
/// over Cover Flow and over ordinary pages.
struct LandscapeChromeBar: View {
    static let height: CGFloat = 52
    static let shortcutSide: CGFloat = 44
    static let bottomInset: CGFloat = 12
    /// Clears the notch and the rounded corners on either side.
    static let sideInset: CGFloat = 52
    /// What pages keep clear above the screen's bottom edge.
    static let clearance: CGFloat = height + bottomInset

    var current: LandscapeShortcut?
    var transitionNamespace: Namespace.ID? = nil
    var externalSongPulse: Date? = nil
    var onTransportControlTap: ((Date) -> Void)? = nil
    let onSelect: (LandscapeShortcut) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stripMotion: Date?
    private var activeStripMotion: Date? {
        [stripMotion, externalSongPulse].compactMap { $0 }.max()
    }

    var body: some View {
        HStack(spacing: 10) {
            shortcuts(LandscapeShortcut.leading)
            IOSMiniPlayerBar(presentation: .landscapeOverlay, tabMotion: activeStripMotion,
                             onTransportControlTap: { tap in
                                 if let onTransportControlTap { onTransportControlTap(tap) }
                                 else if !reduceMotion { stripMotion = tap }
                             }, onSummaryControlTap: pulseStrip)
                .frame(maxWidth: 440)
                .modifier(TransitionSource(namespace: transitionNamespace))
            shortcuts(LandscapeShortcut.trailing)
        }
        .frame(height: Self.height)
        .padding(.horizontal, Self.sideInset)
        .padding(.bottom, Self.bottomInset)
    }

    private func shortcuts(_ items: [LandscapeShortcut]) -> some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.self) { item in
                let isCurrent = item == current
                Button {
                    pulseStrip()
                    onSelect(item)
                } label: {
                    shortcutGlyph(item, isCurrent: isCurrent)
                        .foregroundStyle(isCurrent ? Theme.accent : .primary)
                        .frame(width: Self.shortcutSide, height: Self.shortcutSide)
                        .compatGlass(interactive: true, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
    }

    private func pulseStrip() {
        // A visual cue only; the caller still performs exactly one real action.
        guard !reduceMotion else { return }
        stripMotion = Date()
    }

    @ViewBuilder
    private func shortcutGlyph(_ item: LandscapeShortcut, isCurrent: Bool) -> some View {
        #if os(iOS)
        if let kind = trailingGlyph(item) {
            LibraryShortcutAnimatedGlyph(kind: kind, pulse: activeStripMotion, strokeWeight: 1.22,synchronized:true)
                .scaleEffect(landscapeScale(for: kind))
                .frame(width: 19, height: 19)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *), let index = LandscapeShortcut.leading.firstIndex(of: item) {
                let extent: CGFloat = index == 0 ? 24 : (index == 1 ? 21 : 26)
                LandscapeTabMotionArtwork(index: index, pulse: activeStripMotion,
                                          tint: isCurrent ? UIColor(Theme.accent) : .label, reduceMotion: reduceMotion)
                    .frame(width: extent, height: extent)
            } else {
                originalShortcutGlyph(item)
            }
            #else
            originalShortcutGlyph(item)
            #endif
        }
        #else
        originalShortcutGlyph(item)
        #endif
    }

    private func originalShortcutGlyph(_ item: LandscapeShortcut) -> some View {
        NavigationIcon(name: item.icon)
            .frame(width: 19, height: 19)
            .font(.system(size: 19, weight: .semibold))
    }

    #if os(iOS)
    // Match the visible ink, not the already equal 44-point glass circles.
    private func landscapeScale(for kind: LibraryShortcutAnimatedGlyph.Kind) -> CGFloat {
        switch kind {
        case .icloud: return 0.97
        case .clock: return 1.11
        case .download: return 1.20
        case .star: return 1.18
        case .more: return 1
        }
    }

    private func trailingGlyph(_ item: LandscapeShortcut) -> LibraryShortcutAnimatedGlyph.Kind? {
        switch item {
        case .library(.cloud): return .icloud
        case .library(.recents): return .clock
        case .library(.downloaded): return .download
        case .library(.collections): return .star
        default: return nil
        }
    }
    #endif

    private struct TransitionSource: ViewModifier {
        let namespace: Namespace.ID?
        func body(content: Content) -> some View {
            #if os(iOS)
            if let namespace { content.nowPlayingTransitionSource(in: namespace) } else { content }
            #else
            content
            #endif
        }
    }
}

private struct MiniPlayerTransportScale: ViewModifier {
    let isPressed: Bool
    let reduceMotion: Bool

    private var scale: CGFloat { isPressed && !reduceMotion ? 0.98 : 1 }
    private var spring: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.91, blendDuration: 0.18)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            // Scope the spring to this transform. A new press retargets the
            // same spring instead of restarting playback/subview transitions.
            content.animation(spring) { view in
                view.scaleEffect(scale)
            }
        } else {
            content.scaleEffect(scale).animation(spring, value: scale)
        }
    }
}

private struct MiniPlayerTransportPressKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct MiniPlayerTransportPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .preference(key: MiniPlayerTransportPressKey.self, value: configuration.isPressed)
    }
}
