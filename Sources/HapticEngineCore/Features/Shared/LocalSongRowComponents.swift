import SwiftUI
import Combine

// MARK: - Playing indicator

/// The four bars beside the row that's playing.
///
/// Deliberately not a SwiftUI animation. Driving these from `TimelineView` —
/// as this did for a long time — makes SwiftUI re-evaluate and re-lay-out the
/// enclosing tree on every tick, and with the now-playing page presented as an
/// overlay that tree is the entire window. Profiling put the cost at roughly
/// 30% of a core, for four 14pt bars.
///
/// Scaling plain `CALayer`s instead is a compositing change: no `draw`, no
/// layout invalidation, nothing above it in the tree ever learns a frame
/// happened.
struct PlayingIndicator: View {
    var animating: Bool
    @Environment(\.appThemePalette) private var appThemePalette
    var color: Color? = nil

    var body: some View {
        let color = self.color ?? appThemePalette.accent
        if #available(iOS 17,*) {
            VisiblePlayingIndicator(animating:animating,color:color)
        } else {
            SpectrumBars(animating:animating,color:color)
                .frame(width:SpectrumBarsView.width,height:SpectrumBarsView.maxHeight)
        }
    }
}

/// A retained or offscreen song row must not run its own display link merely
/// to discover on every frame that it is invisible. Only UI presentation is
/// gated; the original spectrum renderer, sample values and playback remain.
@available(iOS 17,*)
private struct VisiblePlayingIndicator:View {
    let animating:Bool
    let color:Color
    @State private var inLayout=true
    @State private var appeared=true

    var body:some View {
        let viewport=AppPageElementCue.captureViewport()
        SpectrumBars(animating:animating && inLayout && appeared,color:color)
            .frame(width:SpectrumBarsView.width,height:SpectrumBarsView.maxHeight)
            .onGeometryChange(for:Bool.self) { proxy in
                let frame=proxy.frame(in:.global)
                guard viewport.intersects(frame),!frame.isEmpty else{return false}
                let local=CGRect(origin:.zero,size:proxy.size)
                return proxy.bounds(of:.scrollView).map{local.intersects($0)} ?? true
            } action:{inLayout=$0}
            .onAppear{appeared=true}
            .onDisappear{appeared=false}
    }
}

private struct SpectrumBars: UIViewRepresentable {
    var animating: Bool
    let color: Color
    func makeUIView(context: Context) -> SpectrumBarsView { SpectrumBarsView(color: color) }
    func updateUIView(_ view: SpectrumBarsView, context: Context) {
        view.setColor(color)
        view.animating = animating
    }
    static func dismantleUIView(_ view: SpectrumBarsView, coordinator: ()) {
        view.animating = false
    }
}

final class SpectrumBarsView: PlatformView {
    static let minHeight: CGFloat = 3
    static let maxHeight: CGFloat = 14
    static let barWidth: CGFloat = 2.5
    static let spacing: CGFloat = 2
    static let width =
        CGFloat(AudioSpectrum.bandCount) * barWidth
        + CGFloat(AudioSpectrum.bandCount - 1) * spacing

    private var bars: [CALayer] = []
    @MainActor
    private final class FrameTarget: NSObject {
        weak var owner: SpectrumBarsView?
        init(_ owner: SpectrumBarsView) { self.owner = owner }
        @objc func step(_ link: CADisplayLink) { owner?.tick() }
    }
    private var displayLink: CADisplayLink?
    private var startedAt = CACurrentMediaTime()
    private let spectrumInterest = VisibleSpectrumInterest()
    private var inactiveAt: CFTimeInterval?
    private var resumeSeed: [CGFloat]?
    private var resumeRequestedAt: CFTimeInterval?
    private var blendStartedAt: CFTimeInterval?

    var animating = false {
        didSet {
            guard animating != oldValue else { return }
            reconcileSampling()
        }
    }

    init(color: Color = Theme.accent) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.maxHeight))
        NotificationCenter.default.addObserver(self, selector: #selector(pauseSampling),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reconcileSampling),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        buildBars(color: color)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        displayLink?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    /// `NSView.layer` is optional; `UIView.layer` is not.
    private var hostLayer: CALayer? { layer }

    func setColor(_ color: Color) {
        let target = PlatformColor(color).cgColor
        guard bars.first?.backgroundColor != target else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = target }
        CATransaction.commit()
    }

    private func buildBars(color: Color) {
        guard let host = hostLayer else { return }
        let color = PlatformColor(color).cgColor
        for _ in 0..<AudioSpectrum.bandCount {
            let bar = CALayer()
            bar.backgroundColor = color
            bar.cornerRadius = 1
            // Centered anchor so a scale grows the bar symmetrically.
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.maxHeight)
            host.addSublayer(bar)
            bars.append(bar)
        }
        apply(scaleForAll: Self.minHeight / Self.maxHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        positionBars()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reconcileSampling()
    }

    @objc private func reconcileSampling() {
        if !animating {
            spectrumInterest.setEnabled(false)
            stop()
        } else if UIApplication.shared.applicationState != .active {
            pauseSampling()
        } else if window != nil {
            start()
        } else {
            spectrumInterest.setEnabled(false)
            stop()
        }
    }

    @objc private func pauseSampling() {
        spectrumInterest.setEnabled(false)
        guard animating, inactiveAt == nil, displayLink != nil else { return }
        inactiveAt = CACurrentMediaTime()
        resumeSeed = bars.map { $0.transform.m22 }
        resumeRequestedAt = nil
        blendStartedAt = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    private var showsSpectrumOnScreen: Bool {
        guard let window, window.windowScene?.activationState == .foregroundActive,
              !bounds.isEmpty else { return false }
        let frame = convert(bounds, to: window)
        guard window.bounds.intersects(frame) else { return false }
        var ancestor: UIView? = self
        while let view = ancestor, view !== window {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if view.clipsToBounds, !view.convert(view.bounds, to: window).intersects(frame) { return false }
            ancestor = view.superview
        }
        return true
    }

    private func positionBars() {
        for (i, bar) in bars.enumerated() {
            bar.position = CGPoint(
                x: CGFloat(i) * (Self.barWidth + Self.spacing) + Self.barWidth / 2,
                y: bounds.midY)
        }
    }

    private func start() {
        let now = CACurrentMediaTime()
        guard displayLink == nil else { return }
        if let inactiveAt {
            startedAt += max(0, now - inactiveAt)
            resumeRequestedAt = now
            self.inactiveAt = nil
        } else {
            startedAt = now
        }
        let link = CADisplayLink(target: FrameTarget(self), selector: #selector(FrameTarget.step(_:)))
        link.preferredFrameRateRange = AppDisplayMotion.range(maximumFPS: window?.windowScene?.screen.maximumFramesPerSecond)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
        inactiveAt = nil
        resumeSeed = nil
        resumeRequestedAt = nil
        blendStartedAt = nil
        apply(scaleForAll: Self.minHeight / Self.maxHeight)
    }

    @MainActor
    private func tick() {
        guard UIApplication.shared.applicationState == .active else { pauseSampling(); return }
        let visible = showsSpectrumOnScreen
        spectrumInterest.setEnabled(visible)
        guard visible else { return }
        let spectrum = AudioSpectrum.shared
        let live: Bool
        let hasMotion: Bool
        switch spectrum.tapState {
        case .tapped:
            // Samples may still be a few hundred milliseconds out while the
            // source buffers. Hold still through that rather than animating,
            // which reads as a glitch right as a song starts.
            live = spectrum.isLive
            hasMotion = live
        case .untappable:
            live = false
            hasMotion = true
        case .idle, .preparing:
            // Not yet known whether this source can be tapped.
            live = false
            hasMotion = false
        }

        let now = CACurrentMediaTime()
        let elapsed = now - startedAt
        let seed = resumeSeed
        var blendWeight: CGFloat = 1
        if seed != nil {
            // A returning tap may need a moment to deliver its first band values.
            if !hasMotion, blendStartedAt == nil,
               let resumed = resumeRequestedAt, now - resumed < 0.25 { return }
            if blendStartedAt == nil { blendStartedAt = now }
            blendWeight = CGFloat(MusicRowResumeBlend.weight(elapsed: now - (blendStartedAt ?? now)))
            if blendWeight == 1 {
                resumeSeed = nil
                blendStartedAt = nil
                resumeRequestedAt = nil
            }
        }
        let span = Self.maxHeight - Self.minHeight

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            // Real band levels when the tap is feeding us; otherwise the old
            // decorative sine, so untappable sources still look alive.
            let level = live
                ? CGFloat(spectrum.level(at: i))
                : (hasMotion ? CGFloat(abs(sin(elapsed * 2.4 + Double(i) * 0.9))) : 0)
            let height = Self.minHeight + span * level
            let target = height / Self.maxHeight
            let scale = seed.map { $0[i] + (target - $0[i]) * blendWeight } ?? target
            if bar.transform.m22 != scale { bar.transform = CATransform3DMakeScale(1, scale, 1) }
        }
        CATransaction.commit()
    }

    private func apply(scaleForAll scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars {
            if bar.transform.m22 != scale { bar.transform = CATransform3DMakeScale(1, scale, 1) }
        }
        CATransaction.commit()
    }
}

/// A native preview may remain visible while SwiftUI asks a different
/// live row in the same panel for a menu. Keep that menu's actions attached
/// to the row whose preview mounted, not to the latest live row.
@MainActor
final class TrackSongMenuSession {
    private struct Pin {
        var tokens: Set<UUID>
        let owner: MusicAlignmentTrackKey
        let items: AnyView
    }

    private var pin: Pin?
    private var ending: (owner: MusicAlignmentTrackKey, before: TimeInterval)?

    var pinnedItems: AnyView? { pin?.items }

    func open(_ token: UUID, owner: MusicAlignmentTrackKey, items: AnyView) {
        if let existing = pin {
            // No later preview can replace the first visible owner's menu.
            if existing.owner == owner { pin?.tokens.insert(token) }
            return
        }
        ending = nil
        pin = Pin(tokens: [token], owner: owner, items: items)
    }

    func close(_ token: UUID) {
        guard var current = pin, current.tokens.remove(token) != nil else { return }
        if !current.tokens.isEmpty { pin = current; return }
        // UIKit may dismiss the preview immediately before invoking a selected action.
        ending = (current.owner, ProcessInfo.processInfo.systemUptime + 0.75)
        pin = nil
    }

    func permits(_ owner: MusicAlignmentTrackKey) -> Bool {
        if let pin { return pin.owner == owner }
        if let ending, ProcessInfo.processInfo.systemUptime < ending.before { return ending.owner == owner }
        return true
    }
}

private struct TrackSongMenuSessionKey: EnvironmentKey {
    static let defaultValue: TrackSongMenuSession? = nil
}

private extension EnvironmentValues {
    var songMenuSession: TrackSongMenuSession? {
        get { self[TrackSongMenuSessionKey.self] }
        set { self[TrackSongMenuSessionKey.self] = newValue }
    }
}

private struct TrackSongMenuPreviewLease: ViewModifier {
    let owner: MusicAlignmentTrackKey?
    let session: TrackSongMenuSession?
    let items: () -> AnyView
    @State private var token: UUID?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard token == nil, let owner, let session else { return }
                let id = UUID()
                token = id
                session.open(id, owner: owner, items: items())
            }
            .onDisappear {
                if let token { session?.close(token) }
                token = nil
            }
    }
}

struct TrackContextPreview<Items: View>: ViewModifier {
    @State private var previewWidth: CGFloat = 0
    let useNativeLift: Bool
    var previewHeight: CGFloat = 50
    var preview: () -> AnyView = { AnyView(EmptyView()) }
    var keepsLiftBackdrop = false
    var sourceCornerRadius:CGFloat = 15
    var showsPreviewBackdrop = true
    var songOwner: MusicAlignmentTrackKey? = nil
    var songMenuSession: TrackSongMenuSession? = nil
    @ViewBuilder var items: () -> Items

    @ViewBuilder private func visibleItems() -> some View {
        if let pinned = songMenuSession?.pinnedItems { pinned }
        else { items() }
    }

    private func previewWithIdentity() -> some View {
        preview().modifier(TrackSongMenuPreviewLease(owner: songOwner, session: songMenuSession,
                                                     items: { AnyView(items()) }))
    }

    @ViewBuilder func body(content: Content) -> some View {
        if keepsLiftBackdrop && !useNativeLift {
            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { previewWidth = $0 }
                .contentShape(.contextMenuPreview, shape)
                .contextMenu(menuItems: visibleItems) {
                    // Preview only. Leave the source view, native lift/tap,
                    // haptics and the original items/gesture wiring alone.
                    if previewWidth > 0 {
                        previewWithIdentity()
                            .frame(width: previewWidth, height: previewHeight)
                            .fixedSize()
                            .background(Color(uiColor: .secondarySystemBackground), in: shape)
                            .clipShape(shape)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else if useNativeLift {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { previewWidth = $0 }
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius:sourceCornerRadius,style:.continuous))
                .contextMenu(menuItems: visibleItems) {
                    if previewWidth > 0 {
                        previewWithIdentity()
                            .frame(width: previewWidth, height: min(92, max(44, previewHeight)))
                            .background(showsPreviewBackdrop ? Color(uiColor:.secondarySystemBackground):Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius:sourceCornerRadius,style:.continuous))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            // A transparent miniature preview still becomes a glass snapshot
            // on iOS. Let the system lift the real row instead.
            content
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 15, style: .continuous))
                .contextMenu { visibleItems() }
        }
    }
}

/// A render-only projection of the shared model display. Alignment workers
/// still publish their original truth; unrelated rows no longer rebuild.
private struct AlignmentBadgeSnapshot: Equatable {
    let key:MusicAlignmentTrackKey
    let state: MusicModelAlignmentDisplay.State
    let stem: MusicStemDisplayProgress?
    let cacheRevision: UInt
}

private struct AlignmentMenuSnapshot: Equatable {
    let state: MusicModelAlignmentDisplay.State
    let hasStem: Bool
    let stemPausing: Bool
    let stemPaused: Bool
    let manuallyPaused: Bool
    let continuation: Bool

    func stemAction(canGenerate:Bool)->MusicStemMenuAction {
        .resolve(active:hasStem,pausing:stemPausing,paused:stemPaused,canGenerate:canGenerate)
    }
}

@MainActor
private extension MusicModelAlignmentDisplay {
    func badgeSnapshot(_ key: MusicAlignmentTrackKey) -> AlignmentBadgeSnapshot {
        .init(key:key,state: badgeState(for: key), stem: stemStages[key], cacheRevision: singingCacheRevision)
    }
    func badgePublisher(_ key: MusicAlignmentTrackKey) -> AnyPublisher<AlignmentBadgeSnapshot, Never> {
        Publishers.CombineLatest4($states, $stemStages, $singingCacheRevision, $authoredCoverage)
            .map { .init(key:key,state: Self.badgeState(model: $0.0[key] ?? .hidden, authored: $0.3[key] ?? .checking), stem: $0.1[key], cacheRevision: $0.2) }
            .removeDuplicates().eraseToAnyPublisher()
    }
    func menuSnapshot(_ key: MusicAlignmentTrackKey) -> AlignmentMenuSnapshot {
        .init(state: state(for: key), hasStem: stemStages[key] != nil,
              stemPausing:pausingStemKeys.contains(key),stemPaused:pausedStemStages[key] != nil,
              manuallyPaused: manuallyPausedKeys.contains(key), continuation: hasContinuation(for: key))
    }
    func menuPublisher(_ key: MusicAlignmentTrackKey) -> AnyPublisher<AlignmentMenuSnapshot, Never> {
        Publishers.CombineLatest3(Publishers.CombineLatest4($states, $stemStages, $manuallyPausedKeys, $continuationKeys),
                                  $pausingStemKeys,$pausedStemStages)
            .map { values, stemPausing, stemPaused in
                let (states,stems,paused,continued) = values
                let state = states[key] ?? .hidden
                return .init(state: state, hasStem: stems[key] != nil,
                             stemPausing:stemPausing.contains(key),stemPaused:stemPaused[key] != nil,
                             manuallyPaused: paused.contains(key),
                             continuation: continued.contains(key) || state.hasVerifiedResult || state == .interrupted)
            }
            .removeDuplicates().eraseToAnyPublisher()
    }
}

struct MusicStemProgressMenuStatus: View {
    let track: Track
    @ObservedObject private var display = MusicAlignmentJobs.shared.display

    var body: some View {
        let key = MusicAlignmentTrackKey(track)
        if let phase = display.stemStages[key] ?? display.pausedStemStages[key] {
            let paused = display.pausedStemStages[key] != nil
            let pausing = display.pausingStemKeys.contains(key)
            let caption = paused ? "双轨生成已暂停" : (pausing ? "正在暂停生成音轨" : phase.title)
            let title = [HapticL10n.raw(caption), phase.countText].compactMap { $0 }.joined(separator: " · ")
            Button(title, systemImage: paused || pausing ? "pause.circle" : "waveform") {}
                .disabled(true)
        }
    }
}

/// Only actual animated badge leaves install a visibility probe. The job,
/// its displayed status and the elapsed-phase clock are intentionally
/// independent of scrolling. Retained offscreen rows stop drawing loops.
private struct VisibleAlignmentBadge<Content:View>:View {
    let active:Bool
    let content:(Bool)->Content
    @State private var inLayout=true
    @State private var appeared=true

    @ViewBuilder var body:some View {
        if #available(iOS 17,*) {
            let viewport=AppPageElementCue.captureViewport()
            content(active && inLayout && appeared)
                .onGeometryChange(for:Bool.self) { proxy in
                    let frame=proxy.frame(in:.global)
                    guard !frame.isEmpty,viewport.intersects(frame) else{return false}
                    let local=CGRect(origin:.zero,size:proxy.size)
                    return proxy.bounds(of:.scrollView).map{local.intersects($0)} ?? true
                } action:{inLayout=$0}
                .onAppear{appeared=true}
                .onDisappear{appeared=false}
        } else {
            content(active)
        }
    }
}

/// Homepage only: display the two existing job states side-by-side.
/// The first region never consumes the lyric region; neither mutates a job.
struct IndependentAlignmentProgressSlots: Equatable {
    enum Stem: Equatable { case hidden, generating(MusicStemDisplayProgress), saved }
    let stem: Stem
    let lyrics: MusicModelAlignmentDisplay.State
    init(stemStage:MusicStemDisplayProgress?,singing:Bool,lyrics:MusicModelAlignmentDisplay.State) {
        stem = stemStage.map(Stem.generating) ?? (singing ? .saved:.hidden)
        self.lyrics=lyrics
    }
}

/// Pure presentation mapping shared by every homepage card. No job state
/// is changed or fabricated by this wrapper.
struct HomeAlignmentBadgePresentation:Equatable {
    let kind:NativeAlignmentSlotKind
    var completeGreen=false
    var animates=false
    var label=""
    var value=""
    static func stem(_ state:IndependentAlignmentProgressSlots.Stem)->Self {
        switch state {
        case .hidden:return .init(kind:.hidden)
        case .saved:return .init(kind:.singing,animates:true,label:"支持演唱")
        case .generating(let stage):return .init(kind:.progress,animates:true,label:stage.title,value:stage.countText ?? "")
        }
    }
    static func lyrics(_ state:MusicModelAlignmentDisplay.State)->Self {
        switch state {
        case .hidden,.interrupted,.failed:return .init(kind:.hidden)
        case .queued:return .init(kind:.queued,label:"等待对齐")
        case .running(let done,let total):
            return .init(kind:.progress,animates:true,label:MusicAlignmentRingProgress.accessibilityStage(for:done,total:total),value:"\(done) / \(total)")
        case .paused(let done,let total):
            return .init(kind:.progress,label:"歌词对齐暂停，回到前台自动继续",value:"\(done) / \(total)")
        case .partial(let done,let total):
            return .init(kind:.breathing,animates:true,label:"歌词部分对齐",value:"已对齐 \(done)/\(total) 句，\(total-done) 句使用原时间")
        case .aligned:return .init(kind:.breathing,animates:true,label:"歌词与触感已对齐")
        case .fullyAligned:return .init(kind:.breathing,completeGreen:true,animates:true,label:"歌词全部对齐")
        }
    }
}

@available(iOS 17,*)
@MainActor
private struct HomeAlignmentNativeSlot:View {
    let presentation:HomeAlignmentBadgePresentation
    let color:UIColor
    let progress:MusicAlignmentProgressMotion
    let active:Bool
    let phase:Double
    let offset:Double
    @State private var relay=NativeAlignmentSlotRelay()
    @ViewBuilder var body:some View {
        if presentation.kind == .hidden {
            // No native host, geometry observer or linked cue listener for a
            // status that does not exist; reserve only its fixed layout slot.
            Color.clear.frame(width:20,height:20)
                .allowsHitTesting(false).accessibilityHidden(true)
        } else {
            VisibleAlignmentBadge(active:active && presentation.animates) { visible in
                NativeAlignmentLinkedSlotSurface(kind:presentation.kind,color:color,progress:progress,
                    active:visible,phase:phase,relay:relay)
                    .frame(width:20,height:20)
            }
            .frame(width:20,height:20)
            .appPageLinkedNativeCue { cue,uptime in relay.pulse(cue,uptime:uptime,offset:offset) }
            .allowsHitTesting(false)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(Text(presentation.label))
            .accessibilityValue(Text(presentation.value))
        }
    }
}

struct ModelAlignmentRowBadge: View {
    @Environment(\.appThemePalette) private var appThemePalette
    enum Fallback { case none }
    let track: Track
    var fallback: Fallback = .none
    var fixedLocalColumns = false
    var independentProgressColumns = false
    private let status = MusicAlignmentJobs.shared.display
    @State private var badgeSnapshot: AlignmentBadgeSnapshot?
    private var displayedBadgeSnapshot: AlignmentBadgeSnapshot {
        let key=MusicAlignmentTrackKey(track)
        return badgeSnapshot.flatMap{$0.key==key ? $0:nil} ?? status.badgeSnapshot(key)
    }
    init(track: Track, fallback: Fallback = .none,
         fixedLocalColumns: Bool = false, independentProgressColumns: Bool = false) {
        self.track = track
        self.fallback = fallback
        self.fixedLocalColumns = fixedLocalColumns
        self.independentProgressColumns = independentProgressColumns
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var presentation: MusicModelAlignmentDisplay.State?
    @State private var presentationKey:MusicAlignmentTrackKey?
    @State private var motion = MusicAlignmentProgressMotion()
    @State private var stemProgress = MusicStemRowProgress()
    @State private var pulseClock = MusicRowPulseClock()
    @State private var settle: Task<Void, Never>?
    @State private var singingReadyFor: SingingCheck?

    private struct SingingCheck: Equatable {
        let track: MusicAlignmentTrackKey
        let cacheRevision: UInt
    }

    private struct SingingRefresh: Equatable {
        let check: SingingCheck
        let active: Bool
    }

    private var truth: MusicModelAlignmentDisplay.State {
        displayedBadgeSnapshot.state
    }

    private var stemStage: MusicStemDisplayProgress? {
        displayedBadgeSnapshot.stem
    }

    var body: some View {
        let check = SingingCheck(track: MusicAlignmentTrackKey(track),
                                 cacheRevision: displayedBadgeSnapshot.cacheRevision)
        // Inactivity pauses the timeline and refresh, not the visual badge
        // for a still-valid track and cache revision.
        let refresh = SingingRefresh(check: check, active: scenePhase != .background)
        // Completed truth is authoritative. Only a currently scheduled
        // progress-to-completion animation may temporarily render progress.
        let playingCompletion:Bool = {
            guard presentationKey==check.track,settle != nil,scenePhase != .background,
                  let presentation,case .running = presentation else{return false}
            return truth == .aligned || truth == .fullyAligned
        }()
        let visible=playingCompletion ? (presentation ?? truth):truth
        // A verified Kim pair is a separate capability, even without any
        // lyric alignment. Do not reload it on lyric progress changes.
        let singing = singingReadyFor == check
        Group {
            if independentProgressColumns {
                let slots=IndependentAlignmentProgressSlots(stemStage:stemStage,singing:singing,lyrics:visible)
                if #available(iOS 17,*) {
                    let stem=HomeAlignmentBadgePresentation.stem(slots.stem)
                    let lyric=HomeAlignmentBadgePresentation.lyrics(slots.lyrics)
                    let active = !reduceMotion && scenePhase != .background
                    let phase = reduceMotion ? 0:pulseClock.phase(at:Date().timeIntervalSinceReferenceDate)
                    HStack(spacing:7) {
                        HomeAlignmentNativeSlot(presentation:stem,color:UIColor(appThemePalette.accent),
                            progress:stemProgress.motion,active:active,phase:phase,offset:0.18)
                        HomeAlignmentNativeSlot(presentation:lyric,color:UIColor(lyric.completeGreen ? Color.green:appThemePalette.accent),
                            progress:motion,active:active,phase:phase,offset:0.34)
                    }
                    .fixedSize(horizontal:true,vertical:false)
                } else {
                    HStack(spacing:7) {
                        ZStack {
                            Color.clear.accessibilityHidden(true)
                            switch slots.stem {
                            case .hidden:EmptyView()
                            case .generating(let stage):stemBadge(stage)
                            case .saved:singingMark
                            }
                        }.frame(width:20,height:20).allowsHitTesting(false)
                        ZStack {
                            Color.clear.accessibilityHidden(true)
                            alignmentBadge(slots.lyrics)
                        }.frame(width:20,height:20).allowsHitTesting(false)
                    }.fixedSize(horizontal:true,vertical:false)
                }
            } else if fixedLocalColumns {
                HStack(spacing: 9) {
                    ZStack {
                        Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                        if singing { singingMark }
                    }
                    .frame(width: 20, height: 20)
                    .allowsHitTesting(false)
                    ZStack {
                        Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                        badge(visible)
                    }
                    .frame(width: 20, height: 20)
                }
            } else {
                HStack(spacing: 11) {
                    if singing { singingMark }
                    badge(visible)
                }
            }
        }
            .onReceive(status.badgePublisher(MusicAlignmentTrackKey(track))) { next in
                guard next.key==MusicAlignmentTrackKey(track) else{return}
                let old=displayedBadgeSnapshot
                if badgeSnapshot != next {badgeSnapshot=next}
                if scenePhase != .background {
                    if old.state != next.state { sync(next.state, animated: true) }
                    if old.stem != next.stem { syncStem(next.stem, animated: true) }
                }
            }
            .task(id: refresh, priority: .utility) {
                guard refresh.active else { return }
                let ready = await MusicAlignmentBadgeHistory.shared.hasSingingPair(check.track.historyID)
                guard !Task.isCancelled else { return }
                singingReadyFor = ready ? check : nil
            }
            .task(id: refresh) {
                guard refresh.active else{return}
                await MusicAlignmentJobs.shared.recoverAuthoredTiming(for: track)
                await MusicAlignmentJobs.shared.recoverBadge(for: track)
            }
            .onAppear {
                let snapshot=status.badgeSnapshot(MusicAlignmentTrackKey(track))
                badgeSnapshot=snapshot
                pulseClock.setActive(scenePhase != .background, at: Date().timeIntervalSinceReferenceDate)
                sync(snapshot.state, animated:false)
                syncStem(snapshot.stem, animated: false)
            }
            .onChange(of: MusicAlignmentTrackKey(track)) { key in
                let snapshot=status.badgeSnapshot(key)
                badgeSnapshot=snapshot
                sync(snapshot.state,animated:false)
                stemProgress = MusicStemRowProgress()
                syncStem(snapshot.stem, animated: false)
            }
            .onChange(of: scenePhase == .background) { backgrounded in
                pulseClock.setActive(!backgrounded, at: Date().timeIntervalSinceReferenceDate)
                if !backgrounded {
                    sync(truth, animated: true, returning: true)
                    syncStem(stemStage, animated: true, returning: true)
                } else {
                    settle?.cancel()
                    settle = nil
                    let now = Date().timeIntervalSinceReferenceDate
                    motion.freeze(at: now)
                    stemProgress.freeze(at: now)
                }
            }
            .onDisappear {
                pulseClock.setActive(false, at: Date().timeIntervalSinceReferenceDate)
                settle?.cancel()
                settle = nil
            }
    }

    private func syncStem(_ stage: MusicStemDisplayProgress?, animated: Bool, returning: Bool = false) {
        stemProgress.update(stage, at: Date().timeIntervalSinceReferenceDate,
                            animated: animated && !reduceMotion, returning: returning)
    }

    private func sync(_ value: MusicModelAlignmentDisplay.State, animated: Bool, returning: Bool = false) {
        settle?.cancel()
        settle = nil
        let key=MusicAlignmentTrackKey(track)
        if presentationKey != key {presentation=nil;presentationKey=key}
        let now = Date().timeIntervalSinceReferenceDate
        let shouldAnimate = animated && !reduceMotion
        switch value {
        case .running(let done, let total):
            let progress = min(0.975, max(0, Double(done) / Double(max(total, 1))))
            presentation = value
            motion.move(to: progress, at: now, duration: shouldAnimate ? (returning ? 0.48 : 0.23) : 0)
        case .paused(let done, let total):
            let fraction = (presentation == nil
                ? min(0.975, max(0, Double(done) / Double(max(1, total))))
                : motion.value(at: now))
            presentation = .paused(done, total)
            motion.move(to: fraction, at: now, duration: 0)
        case .aligned, .fullyAligned:
            if let previous = presentation, case let .running(_, total) = previous, shouldAnimate {
                let seconds: TimeInterval = returning ? 0.50 : 0.25
                presentation = .running(total, total)
                motion.move(to: 1, at: now, duration: seconds)
                settle = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(seconds + 0.025)) } catch { return }
                    guard !Task.isCancelled,presentationKey==key else{return}
                    settle=nil
                    guard scenePhase == .active,status.badgeState(for:key)==value else{return}
                    withAnimation(.easeOut(duration: 0.19)) { presentation = value }
                }
            } else {
                motion.move(to: 1, at: now, duration: 0)
                presentation = value
            }
        default:
            presentation = value
            motion.move(to: 0, at: now, duration: 0)
        }
    }

    @ViewBuilder
    private func badge(_ value: MusicModelAlignmentDisplay.State) -> some View {
        if let stage = stemStage {
            // A standalone stem job has its own published milestones even if
            // lyric status is hidden, partial, failed or fully aligned.
            stemBadge(stage)
        } else {
            alignmentBadge(value)
        }
    }

    private func stemBadge(_ stage:MusicStemDisplayProgress)->some View {
        VisibleAlignmentBadge(active: !reduceMotion && scenePhase != .background) { active in
            NativeAlignmentProgressRing(color:UIColor(appThemePalette.accent),motion:stemProgress.motion,active:active)
                .frame(width:20,height:20)
        }
        .allowsHitTesting(false)
        .accessibilityLabel(stage.title)
        .accessibilityValue(stage.countText ?? "")
        .transition(.opacity)
    }

    @ViewBuilder
    private func alignmentBadge(_ value: MusicModelAlignmentDisplay.State) -> some View {
        switch value {
        case .hidden:
            fallbackBadge
        case .queued:
            Circle().strokeBorder(appThemePalette.accent.opacity(0.42), style: StrokeStyle(lineWidth: 2, dash: [2, 3]))
                .frame(width: 20, height: 20).accessibilityLabel("等待对齐")
        case .interrupted:
            fallbackBadge.accessibilityHint("上次歌词对齐中断")
        case let .running(done, total), let .paused(done, total):
            let paused: Bool = { if case .paused = value { return true }; return false }()
            VisibleAlignmentBadge(active: !paused && !reduceMotion && scenePhase != .background) { active in
                NativeAlignmentProgressRing(color: UIColor(appThemePalette.accent), motion: motion, active:active)
                    .frame(width: 20, height: 20)
            }
                .allowsHitTesting(false)
            .accessibilityLabel(paused ? "歌词对齐暂停，回到前台自动继续"
                                         : MusicAlignmentRingProgress.accessibilityStage(for: done, total: total))
            .accessibilityValue("\(done) / \(total)")
            .transition(.opacity)
        case let .partial(done, total):
            breathingBadge(color: appThemePalette.accent)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("歌词部分对齐")
                .accessibilityValue("已对齐 \(done)/\(total) 句，\(total - done) 句使用原时间")
        case .failed:
            fallbackBadge.accessibilityHint("歌词对齐未通过，使用原时间")
        case .aligned:
            breathingBadge(color: appThemePalette.accent)
        case .fullyAligned:
            breathingBadge(color: Color.green)
                .accessibilityLabel("歌词全部对齐")
        }
    }

    private var singingMark: some View {
        VisibleAlignmentBadge(active: !reduceMotion && scenePhase != .background) { active in
            NativeAlignmentSingingGlyph(color: UIColor(appThemePalette.accent), active:active,
                                        phase: reduceMotion ? 0 : pulseClock.phase(at:Date().timeIntervalSinceReferenceDate))
                .frame(width: 17, height: 20)
        }
            .accessibilityLabel("支持演唱")
            .allowsHitTesting(false)
    }

    private func breathingBadge(color: Color) -> some View {
        VisibleAlignmentBadge(active: !reduceMotion && scenePhase != .background) { active in
            NativeAlignmentBreathingRings(color: UIColor(color), active:active,
                                         phase: reduceMotion ? 0 : pulseClock.phase(at:Date().timeIntervalSinceReferenceDate))
                .frame(width: 20, height: 20)
        }
            .accessibilityLabel("歌词与触感已对齐")
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    @ViewBuilder
    private var fallbackBadge: some View {
        switch fallback {
        case .none: EmptyView()
        }
    }


}
