import SwiftUI

#if os(iOS)
/// Shared geometry and interaction constants for the iPhone Now Playing
/// presentation. Keeping these values together makes the relationship between
/// the drag indicator and the track header explicit and regression-testable.
enum NowPlayingPresentationMetrics {
    static let indicatorTopSpacing: CGFloat = 8
    static let indicatorWidth: CGFloat = 60
    static let indicatorHeight: CGFloat = 5
    static let indicatorHitWidth: CGFloat = 180
    static let indicatorHitHeight: CGFloat = 82

    static let dismissDistance: CGFloat = 110
    static let dismissPrediction: CGFloat = 190
    static let miniPlayerExpandDistance: CGFloat = 28
    static let miniPlayerExpandPrediction: CGFloat = 72
    // A full-height spring overshoots above its final position and briefly
    // exposes the browsing page below the player's bottom edge. Keep the
    // entrance monotonic so the backdrop always covers that edge as it settles.
    static let presentationAnimation = Animation.timingCurve(
        0.16, 1, 0.3, 1,
        duration: 0.52
    )

    static func shouldDismiss(
        translation: CGFloat,
        predictedTranslation: CGFloat
    ) -> Bool {
        translation > dismissDistance || predictedTranslation > dismissPrediction
    }

    static func shouldExpandFromMiniPlayer(
        translation: CGFloat,
        predictedTranslation: CGFloat
    ) -> Bool {
        translation < -miniPlayerExpandDistance
            || predictedTranslation < -miniPlayerExpandPrediction
    }

    /// The system can briefly report no accessory placement while it reparents
    /// the view between the expanded and inline tab-bar containers. Prefer the
    /// compact layout during that undefined interval so a full-width player
    /// cannot be laid out inside the inline container for a transient frame.
    static func shouldUseInlineMiniPlayerLayout(
        placementIsInline: Bool?
    ) -> Bool {
        placementIsInline ?? true
    }
}

/// One local clock for the lock glyph, its slot and the top pill.
private struct NowPlayingLockPose {
    var openness: CGFloat = 1
    var collapse: CGFloat = 0
    var width: CGFloat = 1
    var height: CGFloat = 1
    var rise: CGFloat = 0
    var alpha: Double = 1

    static func rest(locked: Bool) -> Self {
        locked ? Self(openness: 0, collapse: 1, width: 0.18, height: 0.47, rise: 31.0 / 134, alpha: 0) : Self()
    }

    func mixed(to other: Self, by progress: CGFloat) -> Self {
        func lerp(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
        return Self(openness: lerp(openness, other.openness), collapse: lerp(collapse, other.collapse),
                    width: lerp(width, other.width), height: lerp(height, other.height),
                    rise: lerp(rise, other.rise), alpha: alpha + (other.alpha - alpha) * Double(progress))
    }
}

private struct NowPlayingLockMotion {
    let started: Date
    let locking: Bool
    let from: NowPlayingLockPose
    var duration: TimeInterval { locking ? 0.34 : 0.38 }

    func pose(at date: Date) -> NowPlayingLockPose {
        let t = CGFloat(min(1, max(0, date.timeIntervalSince(started) / duration)))
        let target = NowPlayingLockPose.rest(locked: locking)
        guard t > 0, t < 1 else { return t == 0 ? from : target }
        let ease = t*t*(3 - 2*t)
        var result = from.mixed(to: target, by: ease)
        if locking {
            // A small immediate breath, not a separate wait before closing.
            let pulse = sin(.pi * t) * (1 - t) * (1 - t) * CGFloat(from.alpha)
            result.width += 0.27 * pulse
            result.height += 0.36 * pulse
        } else {
            // A soft vertical overshoot confined to the same transition window.
            let tail = 1 - t
            let spring = sin(2 * .pi * t) * t * tail * tail
            result.rise += 0.33 * spring * max(0.15, 1 - CGFloat(from.alpha))
        }
        return result
    }
}

private struct NowPlayingLockMotionKey: EnvironmentKey {
    static var defaultValue: NowPlayingLockMotion? { nil }
}

private extension EnvironmentValues {
    var nowPlayingLockMotion: NowPlayingLockMotion? {
        get { self[NowPlayingLockMotionKey.self] }
        set { self[NowPlayingLockMotionKey.self] = newValue }
    }
}

private struct NowPlayingLyricsTouchLockKey: EnvironmentKey {
    static var defaultValue: Binding<Bool>? { nil }
}

private struct NowPlayingFluidPresentedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct DismissNowPlayingActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

struct NowPlayingDismissThenAction {
    let perform: (@escaping () -> Void) -> Void
}

private struct NowPlayingDismissThenActionKey: EnvironmentKey {
    static let defaultValue: NowPlayingDismissThenAction? = nil
}

extension EnvironmentValues {
    var nowPlayingFluidPresented: Bool {
        get { self[NowPlayingFluidPresentedKey.self] }
        set { self[NowPlayingFluidPresentedKey.self] = newValue }
    }

    var nowPlayingLyricsTouchLock: Binding<Bool>? {
        get { self[NowPlayingLyricsTouchLockKey.self] }
        set { self[NowPlayingLyricsTouchLockKey.self] = newValue }
    }

    var dismissNowPlayingAction: (() -> Void)? {
        get { self[DismissNowPlayingActionKey.self] }
        set { self[DismissNowPlayingActionKey.self] = newValue }
    }

    var dismissNowPlayingThenAction: NowPlayingDismissThenAction? {
        get { self[NowPlayingDismissThenActionKey.self] }
        set { self[NowPlayingDismissThenActionKey.self] = newValue }
    }
}

/// The system presentation owns sizing, safe areas and interactive dismissal.
/// Sheets use the native grabber; zoom presentations retain the player handle.
struct IOSNowPlayingPresentation<Content: View>: View {
    @Binding var isPresented: Bool
    @Binding var lyricsTouchLocked: Bool
    var showsDismissIndicator = true
    var deferDismissCompletion: (@escaping () -> Void) -> Void
    @ViewBuilder var content: () -> Content
    @State private var isDismissing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lockMotion: NowPlayingLockMotion?

    var body: some View {
        GeometryReader { proxy in
            let isPad = UIDevice.current.userInterfaceIdiom == .pad
            ZStack(alignment: .top) {
                content()
                    .environment(\.nowPlayingLyricsTouchLock, animatedLyricsLock)
                    .environment(\.nowPlayingLockMotion, lockMotion)
                    .environment(\.nowPlayingFluidPresented, isPresented && !isDismissing)
                    .environment(\.dismissNowPlayingAction) { dismiss() }
                    .environment(\.dismissNowPlayingThenAction, NowPlayingDismissThenAction { completion in
                        dismiss(onDismissed: completion)
                    })

                if showsDismissIndicator {
                    indicator
                        .frame(width: isPad ? proxy.size.width : NowPlayingPresentationMetrics.indicatorHitWidth,
                               height: isPad || proxy.size.height > proxy.size.width ? 44 : NowPlayingPresentationMetrics.indicatorHitHeight,
                               alignment: .top)
                        .contentShape(Rectangle())
                        .padding(.top, isPad ? (proxy.size.height > proxy.size.width ? min(32, max(24, proxy.size.height * 0.04)) : NowPlayingSplitGeometry.verticalInset(height: proxy.size.height)) - 1 : 0)
                        .simultaneousGesture(
                            TapGesture().onEnded { dismiss() },
                            including: handleTapDismisses ? .all : .none
                        )
                        .allowsHitTesting(!lyricsTouchLocked)
                        .accessibilityHidden(lyricsTouchLocked)
                        .accessibilityLabel("下拉关闭播放页")
                        .accessibilityAction(named: Text("关闭播放页")) { dismiss() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The panels with text fields avoid the keyboard themselves. A keyboard
        // inset left behind by a rotation would otherwise lift the whole page.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onChange(of: lyricsTouchLocked) { locking in
            // Cover resets bypass the header binding; do not replay its transition.
            if lockMotion?.locking != locking { beginLockMotion(toward: locking) }
        }
        .onChange(of: reduceMotion) { _ in lockMotion = nil }
        .task(id: lockMotion?.started) {
            guard let motion = lockMotion else { return }
            do { try await Task.sleep(for: .seconds(motion.duration)) } catch { return }
            if lockMotion?.started == motion.started { lockMotion = nil }
        }
    }

    private var animatedLyricsLock: Binding<Bool> {
        Binding(get: { lyricsTouchLocked }, set: { locking in
            guard lyricsTouchLocked != locking else { return }
            // Commit the visual start and the real lock together.
            beginLockMotion(toward: locking)
            lyricsTouchLocked = locking
        })
    }

    private func beginLockMotion(toward locking: Bool) {
        let now = Date()
        let from = lockMotion?.pose(at: now) ?? .rest(locked: !locking)
        lockMotion = reduceMotion ? nil : .init(started: now, locking: locking, from: from)
    }

    /// The zoom presentation (iOS 18+) closes by its own drag; before it the
    /// cover has no system gesture, so a tap on the handle closes it too.
    private var handleTapDismisses: Bool {
        if #available(iOS 18.0, *) { return false }
        return true
    }

    private var indicator: some View {
        NowPlayingLockHandle(locked: lyricsTouchLocked, motion: lockMotion,
                             width: UIDevice.current.userInterfaceIdiom == .pad ? 44 : NowPlayingPresentationMetrics.indicatorWidth,
                             height: NowPlayingPresentationMetrics.indicatorHeight,
                             opacity: UIDevice.current.userInterfaceIdiom == .pad ? 0.38 : 0.52)
            .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 1 : NowPlayingPresentationMetrics.indicatorTopSpacing)
            .accessibilityIdentifier("nowPlayingDismissIndicator")
    }

    private func dismiss(onDismissed completion: (() -> Void)? = nil) {
        guard !lyricsTouchLocked, !isDismissing else { return }
        isDismissing = true
        if let completion { deferDismissCompletion(completion) }
        isPresented = false
    }
}
/// Draw only the pill. Its frame and the presentation's gesture region never move.
private struct NowPlayingLockHandle: View {
    let locked: Bool
    let motion: NowPlayingLockMotion?
    let width: CGFloat
    let height: CGFloat
    let opacity: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: AppDisplayMotion.timelineInterval, paused: motion == nil)) { context in
            let pose = motion?.pose(at: context.date) ?? .rest(locked: locked)
            Capsule().fill(.white.opacity(opacity * pose.alpha))
                .frame(width: width, height: height)
                .scaleEffect(x: pose.width, y: pose.height)
                .offset(y: -pose.rise * width)
        }
        .frame(width: width, height: height)
    }
}
#endif

#if os(iOS)
/// Keep all three slots stable; only the live glyphs translate.
struct LyricsTouchLockActions<Favorite: View, More: View>: View {
    @Binding var isLocked: Bool
    let liked: Bool
    @ViewBuilder var favorite: () -> Favorite
    @ViewBuilder var more: () -> More
    @Environment(\.nowPlayingLockMotion) private var motion

    private let side: CGFloat = 44
    private var step: CGFloat { side + Theme.Spacing.small }

    var body: some View {
        let showsActions = !isLocked && motion == nil
        ZStack(alignment: .trailing) {
            // Keep native Menu and like-button state outside the frame clock.
            more()
                .opacity(showsActions ? 1 : 0)
                .allowsHitTesting(showsActions)
                .accessibilityHidden(!showsActions)
            favorite()
                .offset(x: -step)
                .opacity(showsActions ? 1 : 0)
                .allowsHitTesting(showsActions)
                .accessibilityHidden(!showsActions)

            TimelineView(.animation(minimumInterval: AppDisplayMotion.timelineInterval, paused: motion == nil)) { context in
                let pose = motion?.pose(at: context.date) ?? .rest(locked: isLocked)
                let collapse = pose.collapse
                ZStack(alignment: .trailing) {
                    if motion != nil {
                        LibraryShortcutAnimatedGlyph(kind: .more, pulse: nil)
                            .foregroundStyle(.white)
                            .frame(width: side, height: side)
                            .scaleEffect(1 - 0.32 * collapse)
                            .opacity(1 - collapse)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        PlayerHeartIcon(liked: liked, size: 22, tint: .white)
                            .frame(width: side, height: side)
                            .offset(x: -step * (1 - collapse), y: 2 * collapse)
                            .scaleEffect(1 - 0.27 * collapse, anchor: .trailing)
                            .opacity(1 - collapse)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    Button { isLocked.toggle() } label: {
                        LyricsTouchLockGlyph(openness: pose.openness)
                            .stroke(.white, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                            .frame(width: 24, height: 24)
                            .scaleEffect(1 - 0.02 * pose.openness)
                            .frame(width: side, height: side)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .offset(x: -2 * step * (1 - collapse))
                    .accessibilityLabel(isLocked ? "解锁歌词触摸" : "锁定歌词触摸")
                    .accessibilityValue(isLocked ? "已锁定" : "未锁定")
                    .accessibilityIdentifier("lyricsTouchLock")
                }
                .frame(width: side + 2 * step, height: side, alignment: .trailing)
            }
        }
        .frame(width: side + 2 * step, height: side, alignment: .trailing)
    }
}

private struct LyricsTouchLockGlyph: Shape {
    var openness: CGFloat
    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let t = min(1, max(0, openness))
        // Rotate the short shackle around its fixed vertical leg; the body
        // keeps its proportions and stable endpoints.
        let turn = cos(.pi * t)
        let lift = 2.5 * t
        let bob = -0.85 * sin(.pi * t)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * s, y: (y + bob) * s)
        }
        func shackle(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            point(15 + (x - 15) * turn * (1 - 0.28 * t), y - lift)
        }
        var path = Path(roundedRect: CGRect(x: 4 * s, y: (11.5 + bob) * s,
                                            width: 15 * s, height: 11 * s), cornerRadius: 2.8 * s)
        path.move(to: shackle(15, 11.5))
        path.addLine(to: shackle(15, 7))
        path.addQuadCurve(to: shackle(11, 3.5), control: shackle(15, 3.5))
        path.addQuadCurve(to: shackle(7, 7), control: shackle(7, 3.5))
        path.addLine(to: shackle(7, 11.5 - 1.8 * t))
        return path
    }
}
#endif
