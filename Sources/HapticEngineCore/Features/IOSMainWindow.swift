import SwiftUI

#if os(iOS)
enum IPadChrome {
    case native
    case legacy
}

private struct IPadChromeKey: EnvironmentKey {
    static let defaultValue: IPadChrome = .legacy
}

private struct LegacyIPadSystemInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

private struct LegacyIPadKeyboardOverlapKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct NowPlayingTransitionNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var legacyIPadKeyboardOverlap: CGFloat {
        get { self[LegacyIPadKeyboardOverlapKey.self] }
        set { self[LegacyIPadKeyboardOverlapKey.self] = newValue }
    }

    var legacyIPadSystemInsets: EdgeInsets {
        get { self[LegacyIPadSystemInsetsKey.self] }
        set { self[LegacyIPadSystemInsetsKey.self] = newValue }
    }

    var nowPlayingTransitionNamespace: Namespace.ID? {
        get { self[NowPlayingTransitionNamespaceKey.self] }
        set { self[NowPlayingTransitionNamespaceKey.self] = newValue }
    }

    var iPadChrome: IPadChrome {
        get { self[IPadChromeKey.self] }
        set { self[IPadChromeKey.self] = newValue }
    }
}

@MainActor
private protocol LegacyKeyboardSafeAreaHosting {
    func configureLegacySafeArea(ownsContainerInsets: Bool, preservesContainerInsets: Bool)
}

extension UIHostingController: LegacyKeyboardSafeAreaHosting {
    fileprivate func configureLegacySafeArea(ownsContainerInsets: Bool, preservesContainerInsets: Bool) {
        if #available(iOS 16.4, *) {
            let excluded: SafeAreaRegions = ownsContainerInsets ? .all : .keyboard
            // The wide canvas owns its insets. Compact navigation restores
            // container regions so UIKit can reserve the real bar and indicators.
            let next = preservesContainerInsets
                ? safeAreaRegions.union(.container).subtracting(.keyboard)
                : safeAreaRegions.subtracting(excluded)
            if safeAreaRegions != next { safeAreaRegions = next }
        }
    }
}

@MainActor
private func configureLegacyHostingSafeAreas(_ controller: UIViewController,
                                            insideNavigation: Bool = false,
                                            preservesContainerInsets: Bool? = nil) {
    let preservesContainerInsets = preservesContainerInsets
        ?? ((controller.viewIfLoaded?.window?.bounds.width ?? .infinity) < WindowLayout.compactWidth)
    let ownsContainerInsets = insideNavigation || controller is UINavigationController
    (controller as? LegacyKeyboardSafeAreaHosting)?
        .configureLegacySafeArea(ownsContainerInsets: ownsContainerInsets,
                                  preservesContainerInsets: preservesContainerInsets)
    for child in controller.children {
        configureLegacyHostingSafeAreas(child, insideNavigation: ownsContainerInsets,
                                        preservesContainerInsets: preservesContainerInsets)
    }
}

/// A pushed destination can get a new hosting controller without resizing the
/// window. Configure that controller before it accepts text input as well.
struct LegacyIPadHostingSafeAreaProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.scheduleConfiguration() }

    final class Probe: UIView {
        private var pending = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleConfiguration()
        }
        func scheduleConfiguration() {
            guard window != nil, !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                if let root = self.window?.rootViewController { configureLegacyHostingSafeAreas(root) }
            }
        }
    }
}

/// Observe the keyboard in this window's coordinates, independently of
/// SwiftUI's keyboard-safe-area propagation through NavigationStack on iOS 16.
private struct LegacyIPadKeyboardObserver: UIViewRepresentable {
    @Binding var occlusion: CGFloat

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.onChange = { height, duration in
            guard occlusion != height else { return }
            withAnimation(.easeOut(duration: duration)) { occlusion = height }
        }
    }

    static func dismantleUIView(_ view: Probe, coordinator: Void) {
        view.onChange = nil
    }

    final class Probe: UIView {
        var onChange: ((CGFloat, TimeInterval) -> Void)?
        private var keyboardFrame: CGRect?
        private var updatePending = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            for name in [UIResponder.keyboardWillChangeFrameNotification,
                         UIResponder.keyboardWillHideNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                                       name: name, object: nil)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        deinit { NotificationCenter.default.removeObserver(self) }

        @objc private func keyboardChanged(_ notification: Notification) {
            if let root = window?.rootViewController { configureLegacyHostingSafeAreas(root) }
            if notification.name == UIResponder.keyboardWillHideNotification {
                keyboardFrame = nil
            } else {
                keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            }
            publish(duration: notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey]
                    as? TimeInterval ?? 0.25)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !updatePending else { return }
            updatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updatePending = false
                if let root = self.window?.rootViewController {
                    configureLegacyHostingSafeAreas(root)
                }
                self.publish(duration: 0)
            }
        }

        private func publish(duration: TimeInterval) {
            guard let window else { return }
            guard let keyboardFrame else { onChange?(0, duration); return }
            let frame = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
            let covered = window.bounds.intersection(frame)
            // Floating/split keyboards must not collapse the whole page.
            let docked = !covered.isNull && covered.width >= window.bounds.width * 0.95
                && covered.maxY >= window.bounds.maxY - 1
            onChange?(docked ? covered.height : 0, duration)
        }
    }
}

struct IPadSplitStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationSplitViewStyle(.balanced)
    }
}

/// Before iOS 18 the player is presented by UIKit rather than `fullScreenCover`.
/// A full-screen cover takes the page underneath out of the window once it is
/// up, so dragging the player down showed a black window, and the page was put
/// back with a flash on dismissal. An over-full-screen presentation keeps the
/// page in place underneath for the whole time the player is shown.
///
/// UIKit only mounts the player here (no system animation). Opening, closing
/// and the handle drag all run through `CoverZoomMotion`, which grows the
/// player out of the mini player and shrinks it back, like the iOS 18 zoom.
private struct OverFullScreenCover<CoverContent: View>: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    @Binding var lyricsTouchLocked: Bool
    var onDismiss: () -> Void
    @ViewBuilder var content: () -> CoverContent

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        anchor.view.isAccessibilityElement = false
        return anchor
    }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.anchor = anchor
        coordinator.onDismiss = onDismiss
        coordinator.wantsPresented = { isPresented }
        let binding = $isPresented
        let lock = $lyricsTouchLocked
        coordinator.allowsInteractiveDismiss = { !lock.wrappedValue }
        coordinator.requestDismiss = {
            guard !lock.wrappedValue else { return }
            binding.wrappedValue = false
        }
        coordinator.makeContent = { AnyView(content()) }
        if let hosting = coordinator.hosting { hosting.rootView = AnyView(content()) }
        coordinator.sync()
    }

    static func dismantleUIViewController(_ anchor: UIViewController, coordinator: Coordinator) {
        coordinator.wantsPresented = { false }
        coordinator.sync()
    }

    @MainActor
    final class Coordinator {
        weak var anchor: UIViewController?
        var hosting: UIHostingController<AnyView>?
        var onDismiss: () -> Void = {}
        var wantsPresented: () -> Bool = { false }
        var requestDismiss: () -> Void = {}
        var allowsInteractiveDismiss: () -> Bool = { true }
        var makeContent: () -> AnyView = { AnyView(EmptyView()) }
        private var motion: CoverZoomMotion?
        private var isTransitioning = false
        private var syncScheduled = false

        /// Brings UIKit in line with the binding. Runs after the current
        /// SwiftUI update and never starts a transition while one is running.
        func sync() {
            guard !syncScheduled else { return }
            syncScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syncScheduled = false
                guard !self.isTransitioning else { return }
                if self.wantsPresented() { self.present() } else { self.dismiss() }
            }
        }

        private func present() {
            guard hosting == nil, let anchor, let window = anchor.view.window,
                  var top = window.rootViewController else { return }
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            let hosting = UIHostingController(rootView: makeContent())
            hosting.modalPresentationStyle = .overFullScreen
            hosting.modalPresentationCapturesStatusBarAppearance = true
            hosting.view.backgroundColor = .clear
            // Hidden until the motion takes over, so the first mounted frame
            // never shows the player at full size.
            hosting.view.alpha = 0
            self.hosting = hosting
            let motion = CoverZoomMotion(surface: hosting.view) { [weak self] in
                self?.requestDismiss()
            }
            motion.allowsInteractiveDismiss = { [weak self] in self?.allowsInteractiveDismiss() == true }
            self.motion = motion
            isTransitioning = true
            top.present(hosting, animated: false) { [weak self] in
                motion.open { [weak self] in
                    self?.isTransitioning = false
                    self?.sync()
                }
            }
        }

        private func dismiss() {
            guard let hosting else { return }
            guard let presenter = hosting.presentingViewController else {
                finishDismissal()
                return
            }
            isTransitioning = true
            let unmount = { [weak self] in
                presenter.dismiss(animated: false) { [weak self] in
                    self?.finishDismissal()
                }
            }
            if let motion { motion.close(completion: unmount) } else { unmount() }
        }

        private func finishDismissal() {
            motion?.invalidate()
            motion = nil
            hosting = nil
            isTransitioning = false
            onDismiss()
            sync()
        }
    }
}

/// Drives the pre-iOS 18 player surface: grows it out of the mini player,
/// follows a downward drag from the handle, and shrinks it back into the mini
/// player with the release velocity. The surface keeps its full-size layout
/// throughout; only its transform and a rounded mask change, so the lyrics
/// and the Metal background are never laid out at in-between sizes.
///
/// The drag is a UIKit recognizer measured in window coordinates: the surface
/// itself moves under the finger, so its own coordinates cannot be used.
@MainActor
private final class CoverZoomMotion: NSObject, UIGestureRecognizerDelegate {
    private weak var surface: UIView?
    private let requestDismiss: () -> Void
    private let mask = UIView()
    private var animator: UIViewPropertyAnimator?
    private var fadeAnimator: UIViewPropertyAnimator?
    private var pan: UIPanGestureRecognizer?
    /// Normalized release velocity for the next close, set by a dismissing drag.
    private var pendingCloseVelocity: CGFloat = 0
    private var dragStart: CGFloat = 0
    private var dragOrigin: Geometry?
    private var dragAlpha: CGFloat = 1

    private static let dragCornerRadius: CGFloat = 36
    private static let dragMinimumScale: CGFloat = 0.86

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    var allowsInteractiveDismiss: () -> Bool = { true }

    init(surface: UIView, requestDismiss: @escaping () -> Void) {
        self.surface = surface
        self.requestDismiss = requestDismiss
        super.init()
        mask.backgroundColor = .black
        mask.layer.cornerCurve = .continuous
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        surface.addGestureRecognizer(pan)
        self.pan = pan
    }

    func invalidate() {
        animator?.stopAnimation(true)
        animator = nil
        fadeAnimator?.stopAnimation(true)
        fadeAnimator = nil
        if let pan { pan.view?.removeGestureRecognizer(pan) }
        pan = nil
    }

    // MARK: Open / close

    func open(completion: @escaping () -> Void) {
        guard let surface else { completion(); return }
        surface.layoutIfNeeded()
        // The player takes the handle drag and the close from its first frame:
        // both interrupt the open, so the transition ends for the presenter now
        // rather than when the spring finally settles.
        defer {
            pan?.isEnabled = true
            completion()
        }
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeInOut) { surface.alpha = 1 }) { position in
                if position == .end { self.settleOpen() }
            }
            return
        }
        apply(collapsedGeometry(of: surface), to: surface)
        surface.alpha = 0
        // The player covers the mini player within the first few frames, so
        // the grow reads as one surface rather than a fade over a scale.
        let fade = UIViewPropertyAnimator(duration: 0.2, curve: .easeOut) { surface.alpha = 1 }
        fadeAnimator = fade
        fade.addCompletion { [weak self, weak fade] _ in
            if self?.fadeAnimator === fade { self?.fadeAnimator = nil }
        }
        fade.startAnimation()
        // Response-based like the iOS 18 zoom: a soft start, no hard stop.
        let animator = UIViewPropertyAnimator(
            duration: 0,
            timingParameters: Self.spring(response: 0.5, dampingFraction: 0.94)
        )
        animator.addAnimations { self.apply(.expanded(surface.bounds), to: surface) }
        run(animator) { position in
            if position == .end { self.settleOpen() }
        }
    }

    func close(completion: @escaping () -> Void) {
        guard let surface else { completion(); return }
        pan?.isEnabled = false
        let velocity = pendingCloseVelocity
        pendingCloseVelocity = 0
        freezePresentation(of: surface)
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeInOut) { surface.alpha = 0 }) { _ in
                completion()
            }
            return
        }
        if surface.mask == nil { installMask(on: surface, geometry: .expanded(surface.bounds)) }
        let target = collapsedGeometry(of: surface)
        let animator = UIViewPropertyAnimator(
            duration: 0,
            timingParameters: Self.spring(response: 0.42, dampingFraction: 1, velocity: velocity)
        )
        animator.addAnimations { self.apply(target, to: surface) }
        guard target.fades else {
            run(animator) { _ in completion() }
            return
        }
        // Cross-fade into the mini player as the shrink lands. The fade, not
        // the spring's long settling tail, ends the transition.
        var finished = false
        let finish = { [weak self] in
            guard !finished else { return }
            finished = true
            self?.animator?.stopAnimation(true)
            self?.animator = nil
            self?.fadeAnimator = nil
            completion()
        }
        let fade = UIViewPropertyAnimator(duration: 0.2, controlPoint1: CGPoint(x: 0.42, y: 0),
                                          controlPoint2: CGPoint(x: 1, y: 1)) { surface.alpha = 0 }
        fade.addCompletion { _ in finish() }
        fadeAnimator = fade
        run(animator) { _ in finish() }
        fade.startAnimation(afterDelay: velocity > 1 ? 0.1 : 0.16)
    }

    /// A spring described like SwiftUI's `.spring(response:dampingFraction:)`.
    /// UIKit derives the duration from it, so the motion never stops abruptly.
    private static func spring(response: CGFloat, dampingFraction: CGFloat,
                               velocity: CGFloat = 0) -> UISpringTimingParameters {
        let stiffness = pow(2 * .pi / response, 2)
        let damping = 4 * .pi * dampingFraction / response
        return UISpringTimingParameters(mass: 1, stiffness: stiffness, damping: damping,
                                        initialVelocity: CGVector(dx: velocity, dy: velocity))
    }

    private func settleOpen() {
        guard let surface else { return }
        surface.transform = .identity
        surface.alpha = 1
        surface.mask = nil
        pan?.isEnabled = true
    }

    private func run(_ animator: UIViewPropertyAnimator,
                     completion: @escaping (UIViewAnimatingPosition) -> Void) {
        self.animator = animator
        animator.addCompletion { [weak self] position in
            if self?.animator === animator { self?.animator = nil }
            completion(position)
        }
        animator.startAnimation()
    }

    // MARK: Geometry

    private struct Geometry {
        var transform: CGAffineTransform
        /// Visible part of the surface, in its own (untransformed) bounds.
        var maskFrame: CGRect
        var cornerRadius: CGFloat
        var fades = false

        static func expanded(_ bounds: CGRect) -> Geometry {
            Geometry(transform: .identity, maskFrame: bounds, cornerRadius: 0)
        }
    }

    /// The surface scaled to the mini player's width, centered on it, and
    /// masked to a strip of the mini player's height. Without a visible mini
    /// player it slides off the bottom edge instead.
    private func collapsedGeometry(of surface: UIView) -> Geometry {
        let bounds = surface.bounds
        guard let window = surface.window,
              let zoomSource = NowPlayingZoomSource.source(within: window.bounds),
              bounds.width > 0 else {
            return Geometry(
                transform: CGAffineTransform(translationX: 0, y: bounds.height),
                maskFrame: bounds,
                cornerRadius: 0
            )
        }
        // The surface fills the window, so window and surface centers agree.
        let source = zoomSource.frame
        let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let scale = max(0.05, source.width / bounds.width)
        let height = min(bounds.height, source.height / scale)
        let radius = zoomSource.cornerRadius / scale
        return Geometry(
            transform: CGAffineTransform(translationX: source.midX - center.x, y: source.midY - center.y)
                .scaledBy(x: scale, y: scale),
            maskFrame: CGRect(x: 0, y: bounds.midY - height / 2, width: bounds.width, height: height),
            cornerRadius: radius,
            fades: true
        )
    }

    private func freezePresentation(of surface: UIView) {
        let layer = surface.layer.presentation()
        let transform = layer?.affineTransform() ?? surface.transform
        let alpha = layer.map { CGFloat($0.opacity) } ?? surface.alpha
        let maskGeometry = (surface.mask === mask) ? (mask.layer.presentation() ?? mask.layer) : nil
        let frame = maskGeometry?.frame
        let radius = maskGeometry?.cornerRadius ?? 0
        animator?.stopAnimation(true)
        animator = nil
        fadeAnimator?.stopAnimation(true)
        fadeAnimator = nil
        UIView.performWithoutAnimation {
            surface.transform = transform
            surface.alpha = alpha
            if let frame {
                mask.frame = frame
                mask.layer.cornerRadius = radius
            }
        }
    }

    private func dragGeometry(of surface: UIView, translation: CGFloat) -> Geometry {
        let bounds = surface.bounds
        let origin = dragOrigin ?? .expanded(bounds)
        let progress = min(1, max(0, translation) / max(1, bounds.height))
        let scale = 1 - (1 - Self.dragMinimumScale) * progress
        let radius = Self.dragCornerRadius * min(1, translation / 40) / scale
        var transform = origin.transform.scaledBy(x: scale, y: scale)
        transform.ty = origin.transform.ty + translation
        return Geometry(transform: transform, maskFrame: origin.maskFrame,
                        cornerRadius: max(origin.cornerRadius, radius))
    }

    private func installMask(on surface: UIView, geometry: Geometry) {
        mask.frame = geometry.maskFrame
        mask.layer.cornerRadius = geometry.cornerRadius
        surface.mask = mask
    }

    private func apply(_ geometry: Geometry, to surface: UIView) {
        if surface.mask == nil { surface.mask = mask }
        surface.transform = geometry.transform
        mask.frame = geometry.maskFrame
        mask.layer.cornerRadius = geometry.cornerRadius
    }

    // MARK: Drag

    /// Only drags that start on the handle row and head downward close the
    /// player; elsewhere drags stay with lyrics and controls.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard allowsInteractiveDismiss(),
              let pan = recognizer as? UIPanGestureRecognizer, let surface else { return false }
        let velocity = pan.velocity(in: surface.window)
        guard velocity.y > abs(velocity.x) else { return false }
        let inset = surface.safeAreaInsets
        let height = surface.bounds.height - inset.top - inset.bottom
        let handleInset = UIDevice.current.userInterfaceIdiom == .pad
            ? NowPlayingSplitGeometry.verticalInset(height: height)
            : NowPlayingPresentationMetrics.indicatorTopSpacing
        return pan.location(in: surface).y <= inset.top + handleInset + 44
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let surface else { return }
        // Window coordinates do not move with the surface under the finger.
        let translation = pan.translation(in: surface.window).y
        switch pan.state {
        case .began:
            // Interrupt using the last composited geometry rather than the
            // animator's already-expanded model values.
            freezePresentation(of: surface)
            dragStart = translation
            dragAlpha = surface.alpha
            let hadMask = surface.mask === mask
            dragOrigin = Geometry(transform: surface.transform,
                                  maskFrame: hadMask ? mask.frame : surface.bounds,
                                  cornerRadius: hadMask ? mask.layer.cornerRadius : 0)
            if !reduceMotion, let dragOrigin { installMask(on: surface, geometry: dragOrigin) }
        case .changed:
            let distance = max(0, translation - dragStart)
            if reduceMotion {
                surface.alpha = dragAlpha * (1 - min(1, distance / max(1, surface.bounds.height)))
            } else {
                apply(dragGeometry(of: surface, translation: distance), to: surface)
            }
        case .ended, .cancelled, .failed:
            let distance = max(0, translation - dragStart)
            let velocity = pan.state == .ended ? pan.velocity(in: surface.window).y : 0
            if pan.state == .ended, NowPlayingPresentationMetrics.shouldDismiss(
                translation: distance,
                predictedTranslation: distance + velocity * 0.25
            ) {
                pendingCloseVelocity = closeVelocity(of: surface, velocity: velocity)
                requestDismiss()
            } else {
                springBack(surface, velocity: velocity)
            }
        default:
            break
        }
    }

    /// UIKit springs take velocity relative to the distance left to travel.
    private func closeVelocity(of surface: UIView, velocity: CGFloat) -> CGFloat {
        guard velocity > 0 else { return 0 }
        let current = surface.transform.ty
        let target = collapsedGeometry(of: surface).transform.ty
        let remaining = target - current
        guard abs(remaining) > 1 else { return 0 }
        return min(8, max(0, velocity / remaining))
    }

    private func springBack(_ surface: UIView, velocity: CGFloat) {
        if reduceMotion {
            run(UIViewPropertyAnimator(duration: 0.2, curve: .easeOut) { surface.alpha = 1 }) { _ in
                self.settleOpen()
            }
            return
        }
        let remaining = surface.transform.ty
        let relative = remaining > 1 ? min(8, max(0, -velocity / remaining)) : 0
        let animator = UIViewPropertyAnimator(
            duration: 0,
            timingParameters: Self.spring(response: 0.38, dampingFraction: 0.86, velocity: relative)
        )
        animator.addAnimations {
            self.apply(.expanded(surface.bounds), to: surface)
            surface.alpha = 1
        }
        run(animator) { position in
            if position == .end { self.settleOpen() }
        }
    }
}

/// Before iOS 18 SwiftUI inherits UIKit's rotation animation and interpolates
/// the whole player's layout from the old size to the new one, so lyrics and
/// controls are drawn at in-between sizes and clipped while the screen turns.
/// While this flag is set the cover drops that inherited animation: the player
/// takes its final layout at once and turns with the window, like UIKit views.
@MainActor
enum CoverRotation {
    static let didEnd = Notification.Name("CoverRotationDidEnd")
    /// Counted, so a turn that starts before the previous one finishes keeps
    /// the flag set until both have ended.
    private static var active = 0
    static var isActive: Bool { active > 0 }

    static func begin() { active += 1 }

    static func end() {
        guard active > 0 else { return }
        active -= 1
        if active == 0 { NotificationCenter.default.post(name: didEnd, object: nil) }
    }
}

/// Before iOS 18 the cover's window bounds turn through in-between sizes while
/// its content already has the final layout, and the transparent cover would
/// show the page underneath at the corners. This embedded controller receives
/// the system's rotation callbacks and, for the length of the rotation only,
/// puts a snapshot of the player's own background behind the cover, scaled to
/// fill a square on the screen's long side. UIKit keeps it centered, so it
/// covers both orientations without being resized or rendered a second time.
private struct CoverRotationBackdrop: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private var backdrop: UIView?
        private var coverSurface: UIView? {
            var root: UIViewController = self
            while let parent = root.parent { root = parent }
            return root.view
        }

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        override func viewWillTransition(to size: CGSize,
                                         with coordinator: UIViewControllerTransitionCoordinator) {
            // Set before super: UIKit resizes the cover right after this call.
            CoverRotation.begin()
            showBackdrop()
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: { [weak self] _ in
                // The cover already has its final layout, but UIKit also gives
                // the cover and the native views inside it (such as the Metal
                // background) frame animations from the old size. Drop them:
                // the content keeps its final size and only the cover's center
                // follows the turning window, so everything stays centered.
                guard let surface = self?.coverSurface else { return }
                Self.settle(surface)
                DispatchQueue.main.async { Self.settle(surface) }
            }) { [weak self] _ in
                CoverRotation.end()
                self?.hideBackdrop()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            backdrop?.removeFromSuperview()
            backdrop = nil
        }

        private func showBackdrop() {
            guard let surface = coverSurface, let container = surface.superview,
                  let background = Self.firstView(of: FluidBackgroundNativeView.self, in: surface),
                  background.bounds.width > 0, background.bounds.height > 0,
                  let snapshot = background.snapshotView(afterScreenUpdates: false) else { return }
            backdrop?.removeFromSuperview()
            let screen = container.window?.screen.bounds.size ?? UIScreen.main.bounds.size
            let side = max(screen.width, screen.height)
            let square = UIView(frame: CGRect(x: 0, y: 0, width: side, height: side))
            square.center = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
            square.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin,
                                       .flexibleTopMargin, .flexibleBottomMargin]
            square.backgroundColor = .black
            square.isUserInteractionEnabled = false
            square.accessibilityElementsHidden = true
            // Aspect-fill the square with the current background.
            let scale = side / min(background.bounds.width, background.bounds.height)
            snapshot.center = CGPoint(x: side / 2, y: side / 2)
            snapshot.transform = CGAffineTransform(scaleX: scale, y: scale)
            square.addSubview(snapshot)
            container.insertSubview(square, belowSubview: surface)
            backdrop = square
        }

        private func hideBackdrop() {
            guard let square = backdrop else { return }
            backdrop = nil
            UIView.animate(withDuration: 0.15, animations: { square.alpha = 0 }) { _ in
                square.removeFromSuperview()
            }
        }

        private static func settle(_ surface: UIView) {
            surface.layer.removeAnimation(forKey: "bounds.size")
            surface.layer.removeAnimation(forKey: "bounds.origin")
            func settleDescendants(of layer: CALayer) {
                for child in layer.sublayers ?? [] {
                    for key in ["position", "bounds.size", "bounds.origin", "anchorPoint"] {
                        child.removeAnimation(forKey: key)
                    }
                    settleDescendants(of: child)
                }
            }
            settleDescendants(of: surface.layer)
        }

        private static func firstView<T: UIView>(of type: T.Type, in root: UIView) -> T? {
            if let match = root as? T { return match }
            for child in root.subviews {
                if let match = firstView(of: type, in: child) { return match }
            }
            return nil
        }
    }
}

/// One source of truth for the iOS appearance. In .auto the window has
/// no app override, so UIKit propagates the current OS style to all presenters.
private struct IOSWindowThemeBinder: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.style = style
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.style = style
        view.applyOnNextRunLoop()
    }

    final class Probe: UIView {
        var style: UIUserInterfaceStyle = .unspecified

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyOnNextRunLoop()
        }

        func applyOnNextRunLoop() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window,
                      window.overrideUserInterfaceStyle != self.style else { return }
                window.overrideUserInterfaceStyle = self.style
            }
        }
    }
}

/// A track ID or loaded cover must not repaint the root when ambient
/// artwork is disabled; the optional tint alone observes its store.
@MainActor
private final class IOSArtworkStoreOwner: ObservableObject {
    let store = NowPlayingArtworkStore()
}

private struct IOSAmbientArtworkSurface: View {
    @ObservedObject var store: NowPlayingArtworkStore
    let intensity: Double
    var body: some View {
        MainWindowAmbientBackground(colors: store.colors, intensity: intensity)
    }
}

public struct IOSMainWindow: View {
    @Environment(\.scenePhase) private var scenePhase
    private let player = PlayerService.shared
    @ObservedObject private var playerChrome = PlayerChromeState.shared
    @StateObject private var account = AccountStore.shared
    @StateObject private var settings = SettingsManager.shared
    @StateObject private var toasts = ToastCenter.shared
    @StateObject private var artworkOwner = IOSArtworkStoreOwner()
    private var artworkStore: NowPlayingArtworkStore { artworkOwner.store }
    @State private var pendingPlayerDestination: (() -> Void)?
    @State private var lyricsTouchLocked = false
    @Namespace private var nowPlayingTransition
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// A turned iPhone swaps the tab bar for `LandscapeChromeBar`.
    private var isPhoneLandscape: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && verticalSizeClass == .compact
    }

    /// The app's intended scheme, read on this ancestor so the search-active
    /// tab environment can't invert it (#31).
    private var resolvedColorScheme: ColorScheme {
        settings.appearance.colorScheme ?? systemColorScheme
    }

    @State private var selectedTab: IOSTab = .home
    /// The tab the iOS 16–25 tab stack is moved to. Only the push animates; the pages
    /// themselves change at once, so nothing inside them drifts.
    @State private var pagerTab: IOSTab = .home
    /// The tab being pushed out while the next is pushed in (iOS 16–25 tab stack).
    @State private var leavingTab: IOSTab?
    @State private var slideCount = 0
    /// The iOS 26 TabView's own selection. A plain `@State` binding, like the one 0.1.4
    /// gave it: with the computed `tabSelection` the Now Playing zoom lost the mini
    /// player as its source (see `iOS26TabInterface`).
    @State private var nativeTab: IOSTab = .home
    @State private var compactSearchFocusRequested = false
    @State private var compactDockIsInline = false
    #if compiler(>=6.2)
    @State private var compactPlaybackCue = NativeCompactPlaybackCue()
    #endif
    @State private var libraryShortcutChannel=AppChromePulseChannel()
    @State private var miniTabMotionChannel=AppChromePulseChannel()
    @State private var songRowMotion: AppPageElementCue?
    @State private var nowPlayingSongMotion: AppPageElementCue?
    @State private var homeSongMotionChannel = AppPageSongMotionChannel()
    @State private var searchSongMotionChannel = AppPageSongMotionChannel()
    @State private var librarySongMotionChannel = AppPageSongMotionChannel()
    @State private var playerSongMotionChannel = AppPageSongMotionChannel()

    private func songMotionChannel(for tab: IOSTab) -> AppPageSongMotionChannel {
        switch tab {
        case .home: homeSongMotionChannel
        case .search: searchSongMotionChannel
        case .library: librarySongMotionChannel
        }
    }
    @State private var rootTitleEntryDate: Date?
    @State private var rootTitleEntryTab: IOSTab?
    @State private var rootElementsTab: IOSTab?
    @State private var rootElementsCue: AppPageElementCue?
    @State private var pendingRootMotionTab: IOSTab?
    @State private var didShowInitialRootTitle = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var homePath: [Destination] = []
    @State private var searchPath: [Destination] = []
    @State private var libraryPath: [Destination] = []
    @State private var iPadPath: [Destination] = []

    public init() {}

    private static func nativeWindowStyle(_ appearance: AppAppearance) -> UIUserInterfaceStyle {
        switch appearance {
        case .auto: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    private static func applyWindowStyle(_ appearance: AppAppearance) {
        let style = nativeWindowStyle(appearance)
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    public var body: some View {
        presentationRoot
            .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)

            .environmentObject(player)
            .environmentObject(account)
        .onChange(of: account.sessionRevision) { _ in
            homePath = []; searchPath = []; libraryPath = []; iPadPath = []
        }
            .environmentObject(settings)
            .environmentObject(toasts)
            .environment(\.locale,settings.appLanguage.locale)
            .environmentObject(artworkStore)
            .tint(Theme.accent)
            // Do not set a SwiftUI presentation preference here. Even a
            // sampled theme can be the previous forced scheme on iOS 27.
            .background { IOSWindowThemeBinder(style: Self.nativeWindowStyle(settings.appearance)) }
            .onAppear {
                Self.applyWindowStyle(settings.appearance)
                startInitialRootMotion()
            }
            .onChange(of: scenePhase) { _ in
                startInitialRootMotion()
            }
            .onChange(of: selectedTab) { tab in
                // Real tab taps share their single timestamp with the existing
                // bottom bar. Preserve the older custom pager's non-tap path.
                expectRootMotion(for: tab)
                if #available(iOS 26.0, *) { return }
                if rootTitleEntryTab != tab { cueRootTitle(for: tab) }
            }
            .onChange(of: homePath) { _ in navigationPathChanged(for: .home) }
            .onChange(of: searchPath) { _ in navigationPathChanged(for: .search) }
            .onChange(of: libraryPath) { _ in navigationPathChanged(for: .library) }
            .onChange(of: settings.appearance) { Self.applyWindowStyle($0) }
            .environment(\.openLogin, {})
            .environment(\.openDestination, openDestination)
            .environment(\.appSongRowTap, pulseForSongRowTap)
            .modifier(PlaybackLifecycle())
            .modifier(ScreenAwake(enabled: settings.keepNowPlayingAwake && playerChrome.showNowPlaying))
            .task {
                // Prepare independently of authentication/download setup and page transitions.
                _ = await ArtworkFlowRenderer.prepared()
            }
            .task(id:scenePhase) {
                guard scenePhase == .active else{return}
                // No synchronous directory/migration I/O during notification
                // shade dismissal or the foreground animation.
                await Task.detached(priority:.utility) {
                    try? HapticEngineUserFolders.prepare()
                }.value
                guard !Task.isCancelled else{return}
                // Files can finish committing a provider copy just after the
                // foreground transition. Two bounded scans, no polling loop
                // while scrolling; existing tags are reused.
                await LocalMusicLibrary.shared.refresh(afterChange:true)
                do { try await Task.sleep(for:.milliseconds(650)) } catch { return }
                await LocalMusicLibrary.shared.refresh(afterChange:true)
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                await LocalMusicLibrary.shared.refresh(afterChange:true)
            }
            .task(id: needsSharedArtwork) {
                artworkStore.setArtworkNeeded(needsSharedArtwork)
            }
            .modifier(FirstLaunchOnboarding())
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if !playerChrome.showNowPlaying, let toast = toasts.current {
                        ToastView(toast: toast)
                            .frame(maxWidth: 460)
                            .padding(.horizontal, 16)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                }
                .padding(.top, 8)
            }
            .animation(.spring(duration: 0.3), value: toasts.current)
            .animation(.spring(duration: 0.35), value: playerChrome.hasCurrentTrack)
    }

    private func startInitialRootMotion() {
        guard !didShowInitialRootTitle, scenePhase == .active else { return }
        didShowInitialRootTitle = true
        let now = Date()
        cueRootTitle(for: selectedTab, at: now)
        cueRootElements(for: selectedTab, at: now, entering: true)
    }

    private func cueRootTitle(for tab: IOSTab, at date: Date = Date()) {
        guard UIDevice.current.userInterfaceIdiom == .phone, !isPhoneLandscape,
              !reduceMotion else { return }
        rootTitleEntryTab = tab
        rootTitleEntryDate = date
    }

    private func navigationPathChanged(for tab: IOSTab) {
        guard tab == selectedTab, UIDevice.current.userInterfaceIdiom == .phone,
              !isPhoneLandscape, !reduceMotion, !player.showNowPlaying else { return }
        let now = Date()
        if binding(for: tab).wrappedValue.isEmpty,
           rootElementsTab == tab, let pulse = rootElementsCue, pulse.scope == .root,
           now.timeIntervalSince(pulse.date) < 0.10 {
            // A tab reselect can pop several destinations. Preserve the tap's
            // cue so the returning page shares the bar's finish.
            if !pulse.entering { rootElementsCue = .init(date: pulse.date, entering: true, songTap: pulse.songTap, viewport: pulse.viewport, scope: pulse.scope) }
            cueRootTitle(for: tab, at: pulse.date)
            return
        }
        // If the native pop commits before its tab-tap witness, that
        // witness should reuse this root cue rather than start a second one.
        pendingRootMotionTab = binding(for: tab).wrappedValue.isEmpty ? tab : nil
        cueRootTitle(for: tab, at: now)
        cueRootElements(for: tab, at: now, entering: true)
        if tab == .library, let cue = rootElementsCue {
            songMotionChannel(for:tab).send(cue)
        }
    }

    private func expectRootMotion(for tab: IOSTab) {
        guard UIDevice.current.userInterfaceIdiom == .phone, !isPhoneLandscape,
              !reduceMotion, !player.showNowPlaying else { return }
        let now = Date()
        if rootElementsTab == tab, let previous = rootElementsCue,
           previous.scope == motionScope(for: tab),
           abs(now.timeIntervalSince(previous.date)) < 0.12 {
            // Selection that follows the same real tap keeps its timestamp.
            if !previous.entering {
                rootElementsCue = .init(date: previous.date, entering: true, songTap: previous.songTap, viewport: previous.viewport, scope: previous.scope)
            }
            return
        }
        // Start as soon as the selection commits. A subsequent matching
        // native tap witness may share this cue, but no timer gates the page.
        pendingRootMotionTab = tab
        cueRootTitle(for: tab, at: now)
        cueRootElements(for: tab, at: now, entering: true)
    }

    private func motionScope(for tab: IOSTab) -> AppPageElementCue.Scope {
        binding(for: tab).wrappedValue.last.map { .destination($0.hashValue) } ?? .root
    }

    private func cueRootElements(for tab: IOSTab, at date: Date = Date(), entering: Bool,
                                 scope: AppPageElementCue.Scope? = nil) {
        guard UIDevice.current.userInterfaceIdiom == .phone, !isPhoneLandscape,
              !reduceMotion, !player.showNowPlaying else { return }
        rootElementsTab = tab
        rootElementsCue = .init(date: date, entering: entering, viewport: AppPageElementCue.captureViewport(),
                                scope: scope ?? motionScope(for: tab))
    }

    /// The player loads its own artwork; the shared copy serves the ambient background.
    private var needsSharedArtwork: Bool {
        settings.showMainWindowAmbientBackground
    }

    @ViewBuilder
    private var presentationRoot: some View {
        if #available(iOS 18.0, *) {
            zoomNowPlayingRoot
        } else {
            coverNowPlayingRoot
        }
    }

    @available(iOS 18.0, *)
    private var zoomNowPlayingRoot: some View {
        appContent
            .fullScreenCover(isPresented: $playerChrome.nowPlayingPresentation, onDismiss: finishPlayerDismissal) {
                // The native zoom must snapshot an opaque player surface.
                // A clear presentation backing can reveal the underlying
                // menu during the last compositing frame, even when the
                // Metal artwork itself is opaque. Keep the backing inside
                // the presented hierarchy so it leaves with the zoom,
                // never as a second full-screen overlay on the menu.
                nowPlayingPresentation()
                    .background(Color.black.ignoresSafeArea())
                    .presentationBackground(Color.black)
                    .interactiveDismissDisabled(lyricsTouchLocked)
                    .navigationTransition(
                        .zoom(
                            sourceID: NowPlayingTransitionID.surface,
                            in: nowPlayingTransition
                        )
                    )
            }
    }

    @ViewBuilder
    private var systemNowPlayingPresentation: some View {
        if #available(iOS 16.4, *) {
            nowPlayingPresentation()
                .presentationBackground(.clear)
        } else {
            nowPlayingPresentation()
        }
    }

    /// iOS 16–17 present the player over the full screen through UIKit, so the
    /// system owns sizing, safe areas and rotation while the page stays in
    /// place underneath. The system zoom transition is iOS 18+, so the cover
    /// zooms out of the mini player and closes by handle drag on its own.
    private var coverNowPlayingRoot: some View {
        appContent
            .background(
                OverFullScreenCover(isPresented: $playerChrome.nowPlayingPresentation, lyricsTouchLocked: $lyricsTouchLocked,
                                    onDismiss: finishPlayerDismissal) {
                    systemNowPlayingPresentation
                        .transaction { transaction in
                            guard CoverRotation.isActive else { return }
                            transaction.animation = nil
                            transaction.disablesAnimations = true
                        }
                        .background(CoverRotationBackdrop())
                        // A UIKit presentation does not inherit this tree's environment.
                        .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
                        .environmentObject(player)
                        .environmentObject(account)
                        .environmentObject(settings)
                        .environmentObject(toasts)
                        .environmentObject(artworkStore)
                        .tint(Theme.accent)
                        .environment(\.openLogin, {})
                        .environment(\.openDestination, openDestination)
                        // iPadOS 16 does not keep scenePhase current inside a
                        // UIKit-presented host; pass the window's own phase.
                        .environment(\.scenePhase, scenePhase)
                }
            )
    }

    private func openPlayerDestination(_ destination: Destination) {
        guard player.showNowPlaying else {
            openDestination(destination)
            return
        }
        pendingPlayerDestination = { openDestination(destination) }
        player.showNowPlaying = false
    }

    private func finishPlayerDismissal() {
        lyricsTouchLocked = false
        let destination = pendingPlayerDestination
        pendingPlayerDestination = nil
        destination?()
    }

    @ViewBuilder
    private var appContent: some View {
        Group {
            tabInterface
                .overlay {
                    let path = binding(for: selectedTab)
                    Group {
                        if let page = PhoneCoverFlow.Page(tab: selectedTab, path: path.wrappedValue) {
                            PhoneCoverFlow(page: page,
                                           previous: path.wrappedValue.isEmpty ? nil
                                               : PhoneCoverFlow.Page(tab: selectedTab, path: path.wrappedValue.dropLast()),
                                           onBack: path.wrappedValue.isEmpty ? nil : { slide(forward: false, changesTab: false) { _ = path.wrappedValue.popLast() } },
                                           current: coverFlowShortcut(path: path.wrappedValue),
                                           onShortcut: applyShortcut,
                                           onLeaveShortcut: openShortcut,
                                           pageAfter: coverFlowPage(after:))
                                .environment(\.appPageElementCue, songRowMotion)
                                .transition(coverFlowTransition)
                        }
                    }
                    // Cover Flow is pushed over ordinary pages as it comes and goes, as the pages below are.
                    .animation(reduceMotion ? AppAnimation.standard : AppAnimation.PageSlide.animation,
                               value: PhoneCoverFlow.Page(tab: selectedTab, path: path.wrappedValue) != nil)
                }
                .overlay {
                    if isPhoneLandscape {
                        // Above Cover Flow, so the bar and the back button stay put while it is
                        // pushed in and out; while a row is up they act through it.
                        ZStack {
                            Color.clear
                            LandscapeChromeBar(current: coverFlowShortcut(path: binding(for: selectedTab).wrappedValue),
                                               transitionNamespace: nowPlayingTransition,
                                               externalSongPulse: songRowMotion?.date,
                                               onTransportControlTap: pulseForMiniTransportPage,
                                               onSelect: selectLandscapeShortcut)
                                .frame(maxHeight: .infinity, alignment: .bottom)
                            landscapeBackButton
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        .ignoresSafeArea()
                    }
                }
                .overlay {
                    if settings.showMainWindowAmbientBackground {
                        IOSAmbientArtworkSurface(
                            store: artworkStore,
                            intensity: settings.mainWindowAmbientBackgroundIntensity
                        )
                        .ignoresSafeArea()
                    }
                }
        }
    }

    private func nowPlayingPresentation(
        showsDismissIndicator: Bool = true
    ) -> some View {
        IOSNowPlayingPresentation(
            isPresented: $playerChrome.nowPlayingPresentation,
            lyricsTouchLocked: $lyricsTouchLocked,
            showsDismissIndicator: showsDismissIndicator,
            deferDismissCompletion: { pendingPlayerDestination = $0 }
        ) {
            NowPlayingView(onOpenDestination: openPlayerDestination, backgroundColorScheme: resolvedColorScheme)
                .environment(\.appSongRowTap, pulseForSongRowTap)
                .environment(\.appPageElementCue, nowPlayingSongMotion)
                .environment(\.appPageSongMotionChannel, playerSongMotionChannel)
                .environmentObject(player)
                .environmentObject(account)
                .environmentObject(settings)
        }

        // The cover sits above the root overlay, so it shows toasts itself.
        .modifier(ToastOverlay())

        .environment(\.appPageNewControlMotionEnabled,false)
    }

    @ViewBuilder
    private var tabInterface: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            iOS26TabInterface
        } else {
            customTabInterface
        }
        #else
        customTabInterface
        #endif
    }

    #if compiler(>=6.2)
    private var usesCollapsingPhoneTabBar: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !isPhoneLandscape
    }

    @available(iOS 26.0, *)
    private var iOS26TabInterface: some View {
        iOS26TabView
            .tabBarMinimizeBehavior(usesCollapsingPhoneTabBar ? .onScrollDown : .never)
            // Turned, the tab bar gives way to `LandscapeChromeBar`. Neither is done with
            // modifiers on the tabs themselves (`.toolbar(_:for: .tabBar)`,
            // `.safeAreaInset`): with those in place the bar's bottom accessory stopped
            // being found as the Now Playing zoom source, so the player grew out of, and
            // shrank back into, the middle of the screen.
            .contentMargins(.bottom, isPhoneLandscape ? LandscapeChromeBar.height : 0)
            .background(NativeTabBarVisibility(
                hidesBar: isPhoneLandscape, handlesCompactReselect: usesCollapsingPhoneTabBar,
                isInline: compactDockIsInline,
                compactPlaybackCue: compactPlaybackCue,
                onTabTap: { index, date in
                    guard IOSTab.barItems.indices.contains(index) else { return date }
                    return pulseForTabTap(IOSTab.barItems[index].tab, at:date)
                },
                afterScrollToTop: {
                    guard nativeTab == .search, selectedTab == .search, searchPath.isEmpty else { return }
                    compactSearchFocusRequested = true
                }))
            .modifier(MiniPlayerAccessoryModifier(
                transitionNamespace: nowPlayingTransition,
                isEnabled: !isPhoneLandscape,
                tabMotionChannel: miniTabMotionChannel,
                onTransportControlTap: { tap in
                    pulseForMiniTransportPage(tap)
                    compactPlaybackCue.send(tap)
                },
                onPlacement: { compactDockIsInline = $0 }
            ))
    }

    @available(iOS 26.0, *)
    private var iOS26TabView: some View {
        TabView(selection: $nativeTab) {
            Tab("推荐", systemImage: "house", value: .home) {
                tabStack(.home) { MusicHapticPreviewHome() }
            }
            // A regular tab: the search field lives in the page, not the bar,
            // and the 精选 playlist shelves sit under it.
            Tab("协议", systemImage: "doc.text.fill", value: .search) {
                tabStack(.search) { MusicTechnologyCreditsPage(originalOnly: true) }
            }
            // Use the native image-name entry, just as the other tabs use a
            // native symbol entry. The asset is the unchanged Library glyph.
            Tab("设置", systemImage: "gearshape.fill", value: .library) {
                tabStack(.library) { MusicHapticPreviewSettingsRoot() }
            }
        }
        .onChange(of: nativeTab) { tab in
            guard tab != selectedTab else { return }
            if usesCollapsingPhoneTabBar {
                // TabView already selected the native page. Mirror the selection
                // without adding a second animation on its content container.
                selectedTab = tab
                expectRootMotion(for: tab)
            } else {
                tabSelection.wrappedValue = tab
            }
        }
        .onChange(of: selectedTab) { tab in
            if nativeTab != tab { nativeTab = tab }
        }
    }
    #endif

    private var customTabInterface: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                // Far enough that a page pushed aside shows nothing, safe areas included.
                let width = proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
                ZStack {
                    page(.home, width: width) { tabStack(.home) { MusicHapticPreviewHome() } }
                    page(.search, width: width) { tabStack(.search) { MusicTechnologyCreditsPage(originalOnly: true) } }
                    page(.library, width: width) { tabStack(.library) { MusicHapticPreviewSettingsRoot() } }
                }
            }
            // Changes made under Cover Flow's own row push follow at once.
            .onChange(of: selectedTab) { pagerTab = $0 }

            if !isPhoneLandscape {
                legacyBottomBar
                    .padding(.bottom, 6)
            }
        }
    }

    /// The mini player sits above a tab bar that always stays expanded.
    private var legacyBottomBar: some View {
        VStack(spacing: Theme.Layout.FloatingChrome.barSpacing) {
            IOSMiniPlayerBar(presentation: .legacyOverlay, tabMotionChannel: miniTabMotionChannel,
                             onTransportControlTap: pulseForMiniTransportPage)
                .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
                .nowPlayingTransitionSource(in: nowPlayingTransition)

            GlassTabBar(items: IOSTab.barItems, selection: tabSelection,
                        onReselect: popToRoot, onTapItem: { _ = pulseForTabTap($0) })
                .environment(\.appPageElementCue, songRowMotion)
                .frame(height: Theme.Layout.FloatingChrome.tabBarHeight)
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
    }

    /// With the title bar hidden in landscape, pages below the root still need a way back.
    @ViewBuilder
    private var landscapeBackButton: some View {
        let path = binding(for: selectedTab)
        if !path.wrappedValue.isEmpty {
            Button {
                if isCoverFlowUp, let back = CoverFlowControls.shared.back { return back() }
                slide(forward: false, changesTab: false) { _ = path.wrappedValue.popLast() }
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            .padding(.leading, LandscapeChromeBar.sideInset)
            .padding(.top, 6).appPageControlMotion()
        }
    }

    private func coverFlowShortcut(path: [Destination]) -> LandscapeShortcut? {
        guard let last = path.last else { return .tab(selectedTab) }
        guard selectedTab == .library, path.count == 1 else { return nil }
        let shortcut = LandscapeShortcut.library(last)
        return LandscapeShortcut.trailing.contains(shortcut) ? shortcut : nil
    }

    /// A Cover Flow row is up: it handles the bar's buttons itself.
    private var isCoverFlowUp: Bool {
        isPhoneLandscape && PhoneCoverFlow.Page(tab: selectedTab, path: binding(for: selectedTab).wrappedValue) != nil
    }

    private func selectLandscapeShortcut(_ shortcut: LandscapeShortcut) {
        if case let .tab(tab) = shortcut { pulseForTabTap(tab) }
        if isCoverFlowUp, let select = CoverFlowControls.shared.select { return select(shortcut) }
        openShortcut(shortcut)
    }

    /// The landscape bar's round buttons, pushing the next page in from the side the
    /// buttons' order points to. Between two Cover Flow rows the row pushes itself
    /// (`PhoneCoverFlow.select`).
    private func openShortcut(_ shortcut: LandscapeShortcut) {
        let order = LandscapeShortcut.leading + LandscapeShortcut.trailing
        let from = coverFlowShortcut(path: binding(for: selectedTab).wrappedValue).flatMap { order.firstIndex(of: $0) } ?? 0
        // Same-stack pushes and pops already have NavigationStack/CoverFlow
        // transitions. Do not synchronously capture the entire old page
        // only to remove that unused snapshot immediately.
        let targetTab: IOSTab
        switch shortcut {
        case .tab(let tab): targetTab = tab
        case .library: targetTab = .library
        }
        slide(forward: (order.firstIndex(of: shortcut) ?? 0) >= from,
              changesTab: targetTab != selectedTab) { applyShortcut(shortcut) }
    }

    /// The Cover Flow row a shortcut would lead to, as `applyShortcut` leaves the paths.
    private func coverFlowPage(after shortcut: LandscapeShortcut) -> PhoneCoverFlow.Page? {
        switch shortcut {
        case .tab(let tab):
            let poppedToRoot = tab == .library || tab == selectedTab
            return PhoneCoverFlow.Page(tab: tab, path: poppedToRoot ? [] : binding(for: tab).wrappedValue)
        case .library(let destination):
            return PhoneCoverFlow.Page(tab: .library, path: [destination])
        }
    }

    // MARK: - Pushing pages

    /// The mini strip's three real button actions each call this once.
    /// Route only a visual event to the visible stack, not a synthetic song
    /// selection or another playback request. The transport keeps its own
    /// cue, and the native compact tab keeps its existing linked glyph.
    private func pulseForMiniTransportPage(_ now:Date) {
        guard !reduceMotion,scenePhase == .active,
              UIDevice.current.userInterfaceIdiom == .phone,!player.showNowPlaying else { return }
        let cue=AppPageElementCue(date:now,entering:false,songTap:true,viewport:AppPageElementCue.captureViewport())
        var scoped=cue
        scoped.scope=motionScope(for:selectedTab)
        if isPhoneLandscape {
            songRowMotion=cue
            pendingRootMotionTab=nil
            // CoverFlow owns the visible page while its overlay is up.
            // The retained ordinary stack must not launch hidden animations.
            rootElementsTab=isCoverFlowUp ? nil : selectedTab
            rootElementsCue=isCoverFlowUp ? nil : scoped
        } else {
            songMotionChannel(for:selectedTab).send(scoped)
            if #available(iOS 26.0, *) {} else { songRowMotion=cue }
        }
        if !isCoverFlowUp && selectedTab == .library && scoped.scope == .root { libraryShortcutChannel.send(now) }
    }

    private func pulseForSongRowTap() {
        guard !reduceMotion, scenePhase == .active, UIDevice.current.userInterfaceIdiom == .phone else { return }
        let now = Date()
        let cue = AppPageElementCue(date: now, entering: false, songTap: true, viewport: AppPageElementCue.captureViewport())
        // A full-screen queue has no visible mini player or tab bar. Give
        // its visible lyrics/queue shell the cue without expanding hidden bars.
        if player.showNowPlaying {
            if isPhoneLandscape { nowPlayingSongMotion = cue }
            else { playerSongMotionChannel.send(cue) }
            return
        }
        miniTabMotionChannel.send(now)
        var scoped = cue
        scoped.scope = motionScope(for: selectedTab)
        if isPhoneLandscape {
            // The Cover Flow and legacy horizontal strip retain their original
            // routing and transitions.
            songRowMotion = cue
            pendingRootMotionTab = nil
            rootElementsTab = selectedTab
            rootElementsCue = scoped
        } else {
            // Deliver to the currently visible navigation stack only; no
            // repeated whole-stack environment/title updates on song selection.
            songMotionChannel(for: selectedTab).send(scoped)
            if #available(iOS 26.0, *) {} else { songRowMotion = cue }
        }
        if selectedTab == .library && scoped.scope == .root { libraryShortcutChannel.send(now) }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !isPhoneLandscape {
            compactPlaybackCue.send(now)
        }
        #endif
    }

    @discardableResult
    private func pulseForTabTap(_ tab: IOSTab, at tap:Date = Date()) -> Date {
        guard !reduceMotion, scenePhase == .active, UIDevice.current.userInterfaceIdiom == .phone else { return tap }
        var sharedDate=tap
        // Sending this timestamp only paints the currently mounted transport
        // glyphs. It never changes the collapsed layout or playback state.
        if !player.showNowPlaying {
            let selectionCue = rootElementsTab == tab && pendingRootMotionTab == tab
                ? rootElementsCue : nil
            let sharesSelection = selectionCue.map {
                let age = tap.timeIntervalSince($0.date)
                return abs(age) < 0.08
            } ?? false
            // On same-tab reselect from a detail, UIKit is returning to
            // its root. Never make the outgoing detail and root spring at
            // the same time. The committed pop coalesces with this cue.
            let poppingToRoot = tab == selectedTab && !binding(for: tab).wrappedValue.isEmpty
            let entering = poppingToRoot || pendingRootMotionTab == tab || tab != selectedTab
            let scope: AppPageElementCue.Scope = poppingToRoot ? .root : motionScope(for: tab)
            pendingRootMotionTab = nil
            // The first matching witness after a selection must not restart
            // the spring. Later independent reselects always get a fresh cue.
            let date = sharesSelection ? (selectionCue?.date ?? tap) : tap
            sharedDate=date
            miniTabMotionChannel.send(date)
            if entering {
                // Entry/pop still carries the environment cue for leaves
                // which have not mounted yet.
                cueRootTitle(for:tab,at:date)
                cueRootElements(for:tab,at:date,entering:true,scope:scope)
            } else if !isPhoneLandscape {
                // Already mounted root: use the same scoped batch as song
                // and transport presses, rather than invalidating the stack.
                songMotionChannel(for:tab).send(.init(date:date,entering:false,
                    viewport:AppPageElementCue.captureViewport(),scope:scope))
            }
        }
        if tab == .library { libraryShortcutChannel.send(sharedDate) }
        return sharedDate
    }

    /// The tab bars select through here, so every switch pushes left or right.
    private var tabSelection: Binding<IOSTab> {
        Binding(get: { selectedTab }, set: { tab in
            guard tab != selectedTab else { return }
            // Native tab taps have already swapped the pages by now; the push still runs.
            slide(forward: Self.order(of: tab) > Self.order(of: selectedTab), tapped: true) { selectedTab = tab }
        })
    }

    private static func order(of tab: IOSTab) -> Int {
        IOSTab.barItems.firstIndex { $0.tab == tab } ?? 0
    }

    /// Landscape Cover Flow comes in from the side the next page does, and leaves towards
    /// the other. The bar above it stays put.
    private var coverFlowTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        // Coming in, and going back to an ordinary page, Cover Flow pushes its own picture
        // with Core Animation (`PhoneCoverFlow.enter`, `PhoneCoverFlow.exit`).
        return .asymmetric(
            insertion: .identity,
            removal: .modifier(active: CoverFlowPush(phase: 1, leaving: true), identity: CoverFlowPush(phase: 0, leaving: true)))
    }

    /// Makes a change of page as a push from one side: tabs, landscape shortcuts and
    /// Cover Flow coming or going all move the same way, with the same timing.
    /// `tapped`: the native tab bar chose the tab itself, before this runs.
    private func slide(forward: Bool, tapped: Bool = false, changesTab: Bool = true, _ change: @escaping () -> Void) {
        PageSlideDirection.forward = forward
        PageSlideDirection.leavingForward = forward
        let from = selectedTab
        leavingTab = from
        // A tab chosen from code (the landscape bar): the native tab view would fade the
        // pages over each other, so the shown page is covered with its own picture first.
        var prepared: NativeTabPush.Prepared?
        if #available(iOS 26.0, *), !reduceMotion, !tapped, changesTab { prepared = NativeTabPush.prepare() }
        let coverFlowBefore = isCoverFlowUp
        change()
        guard selectedTab != from else {
            prepared?.cancel()
            leavingTab = nil
            return settle()
        }
        if #available(iOS 26.0, *), !reduceMotion {
            let tabForward = Self.order(of: selectedTab) > Self.order(of: from)
            // A page under Cover Flow is never shown in landscape: not the one it covered,
            // nor the one it is coming in over, which the tab view swaps in some frames
            // before Cover Flow's own push catches up.
            if let prepared {
                prepared.run(forward: tabForward, tab: Self.order(of: selectedTab),
                             hidesOld: coverFlowBefore, hidesNew: isCoverFlowUp)
            } else { NativeTabPush.push(forward: tabForward) }
        }
        withAnimation(reduceMotion ? nil : AppAnimation.PageSlide.animation) { pagerTab = selectedTab }
        settle()

        func settle() {
            slideCount += 1
            let count = slideCount
            // Well after the push has ended, so nothing still moving reads the reset.
            DispatchQueue.main.asyncAfter(deadline: .now() + AppAnimation.PageSlide.duration + 0.3) {
                guard count == slideCount else { return }
                leavingTab = nil
                PageSlideDirection.forward = true
            }
        }
    }

    private func applyShortcut(_ shortcut: LandscapeShortcut) {
        switch shortcut {
        case .tab(let tab):
            if tab == .library || selectedTab == tab { popToRoot(tab) }
            selectedTab = tab
        case .library(let destination):
            guard destination == .downloaded else { return }
            selectedTab = .library
            libraryPath = [destination]
        }
    }

    private func popToRoot(_ tab: IOSTab) {
        switch tab {
        case .home: homePath = []
        case .search: searchPath = []
        case .library: libraryPath = []
        }
    }

    private func openDestination(_ destination: Destination) {
        guard destination == .downloaded else { return }
        player.showNowPlaying = false

        let path = binding(for: selectedTab)
        var destinations = path.wrappedValue
        destinations.appendIfNotCurrent(destination)
        path.wrappedValue = destinations
    }

    @ViewBuilder
    private func tabStack<Content: View>(
        _ tab: IOSTab,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        NavigationStack(path: binding(for: tab)) {
            content()
                .navigationDestination(for: Destination.self) { destination in
                    switch destination {
                    case .downloaded:
                        MusicHapticPreviewLocalMusicPage()
                            .environment(\.pushedDestination, destination)
                    case .hapticSettings(let route):
                        route.page
                            .environment(\.pushedDestination, destination)
                            .environment(\.sceneScrollPage, .init(section: .settings, path: [destination]))
                            .appNavigationBarBackground()
                    default:
                        EmptyView()
                    }
                }
        }
        // The title bar goes too; `landscapeBackButton` stands in for its back button.
        .environment(\.phoneLandscapeChrome, isPhoneLandscape)
        .environment(\.appPageRootOwnsCue, true)
        .environment(\.appPageSongMotionChannel, songMotionChannel(for: tab))
        .environment(\.appRootTitleEntryDate,
                     !isPhoneLandscape && selectedTab == tab && rootTitleEntryTab == tab && binding(for: tab).wrappedValue.isEmpty
                        ? rootTitleEntryDate : nil)
        .environment(\.appPageElementCue,
                     (!isPhoneLandscape || rootElementsCue?.songTap == true) &&
                     selectedTab == tab && rootElementsTab == tab ? rootElementsCue : nil)
    }

    /// Every tab stays mounted. The shown one sits in place and the others wait off to
    /// the side their bar item lies on, so a switch pushes one out as the next comes in.
    @ViewBuilder
    private func page<Content: View>(
        _ tab: IOSTab,
        width: CGFloat,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        let isShown = pagerTab == tab
        let side: CGFloat = Self.order(of: tab) < Self.order(of: pagerTab) ? -1 : 1
        content()
            // Pages keep their last rows clear of the landscape bar.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isPhoneLandscape { Color.clear.frame(height: LandscapeChromeBar.height) }
            }
            .offset(x: isShown ? 0 : side * width)
            // A tab passing behind the two in motion stays out of sight.
            .opacity(isShown || leavingTab == tab ? 1 : 0)
            .allowsHitTesting(selectedTab == tab)
            .zIndex(isShown ? 1 : 0)
    }

    private func binding(for tab: IOSTab) -> Binding<[Destination]> {
        switch tab {
        case .home: return $homePath
        case .search: return $searchPath
        case .library: return $libraryPath
        }
    }
}

/// Which way pages are being pushed. It rests at forward, as for a page pushed by a tap.
enum PageSlideDirection {
    /// For what comes in. Rests at forward once a push is over.
    nonisolated(unsafe) static var forward = true
    /// For what goes out: the last push's direction, never reset, since a view on its
    /// way out may still be moving when the next update comes.
    nonisolated(unsafe) static var leavingForward = true
}

/// Pushes landscape Cover Flow in or out as one piece. The side is read on every frame,
/// not baked into the transition: a view on its way out keeps the transition it had
/// before the change, which would send it the way the previous push went.
struct CoverFlowPush: GeometryEffect {
    /// Cover Flow pushes its own picture away with Core Animation (`PhoneCoverFlow.exit`):
    /// the view on its way out then only stays in place until the push is over.
    /// The Cover Flow doing so, while it does.
    nonisolated(unsafe) static var drawnByLayer: UUID?

    /// 0 in place, 1 a full width aside.
    var phase: CGFloat
    let leaving: Bool

    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard Self.drawnByLayer == nil else { return ProjectionTransform() }
        // Going forward it comes in from the right and leaves to the left; back, the reverse.
        let forward = leaving ? PageSlideDirection.leavingForward : PageSlideDirection.forward
        let side: CGFloat = forward == leaving ? -1 : 1
        return ProjectionTransform(CGAffineTransform(translationX: side * phase * size.width, y: 0))
    }
}

/// The native tab view (iOS 26) swaps its pages with no motion. A system push
/// transition on the view holding the pages slides the next one in over the same
/// time and curve as everything else, while the floating tab bar stays put.
/// Used on iOS 26, where the native tab view holds the pages.
@MainActor
enum NativeTabPush {
    /// A tab tapped in the native bar: the swap is still to be drawn, and a system push
    /// transition on the page container animates it.
    static func push(forward: Bool) {
        guard let container = pageContainer() else { return }
        if pending?.belongs(to: container) == true { pending?.cancel() }
        let transition = CATransition()
        transition.type = .push
        transition.subtype = forward ? .fromRight : .fromLeft
        transition.duration = AppAnimation.PageSlide.duration
        transition.timingFunction = AppAnimation.PageSlide.timing
        container.layer.add(transition, forKey: "coda.tabPush")
    }

    /// A tab chosen from code. The native tab view fades the two pages over each other,
    /// which no push on top can hide, so this one is done by hand: the shown page's
    /// picture covers the swap and moves out, the container brings the next page in,
    /// and the tab view's own fade is dropped.
    private static weak var pending: Prepared?

    @MainActor
    final class Prepared {
        private let controller: UITabBarController
        private let container: UIView
        private let picture: UIView?
        private var cancelled = false

        func belongs(to view: UIView) -> Bool { container === view }

        init(controller: UITabBarController, container: UIView, picture: UIView?) {
            self.controller = controller
            self.container = container
            self.picture = picture
        }

        func cancel() {
            cancelled = true
            if NativeTabPush.pending === self { NativeTabPush.pending = nil }
            picture?.removeFromSuperview()
        }

        /// The tab view puts the next page in place only once SwiftUI has built it, some
        /// frames later. The picture keeps the old page up until then; the push starts
        /// with the swap, together with Cover Flow, which comes in the same update.
        func run(forward: Bool, tab index: Int, hidesOld: Bool, hidesNew: Bool) {
            if hidesOld { picture?.isHidden = true }
            var waited = 0
            func check() {
                guard !cancelled, NativeTabPush.pending === self else { cancel(); return }
                let selected = controller.selectedIndex == index
                let shown = selected
                    && controller.selectedViewController?.viewIfLoaded?.isDescendant(of: container) == true
                if shown || waited > 60 {
                    guard selected else { cancel(); return }
                    NativeTabPush.pending = nil
                    return start(forward: forward, hidesNew: hidesNew)
                }
                waited += 1
                DispatchQueue.main.async(execute: check)
            }
            check()
        }

        private func start(forward: Bool, hidesNew: Bool) {
            let width = container.bounds.width
            let side: CGFloat = forward ? 1 : -1
            let duration = AppAnimation.PageSlide.duration
            CATransaction.begin()
            if hidesNew {
                let hide = CABasicAnimation(keyPath: "opacity")
                hide.fromValue = 0
                hide.toValue = 0
                // Until Cover Flow, a little behind, has covered it.
                hide.duration = duration + 0.3
                container.layer.add(hide, forKey: "coda.tabHide")
            }
            CATransaction.setCompletionBlock { [picture] in picture?.removeFromSuperview() }
            let incoming = CABasicAnimation(keyPath: "transform.translation.x")
            incoming.fromValue = side * width
            incoming.toValue = 0
            incoming.isAdditive = true
            incoming.duration = duration
            incoming.timingFunction = AppAnimation.PageSlide.timing
            container.layer.add(incoming, forKey: "coda.tabPush")
            NativeTabPush.dropFades(in: container, depth: 4)
            if let picture {
                let outgoing = CABasicAnimation(keyPath: "transform.translation.x")
                outgoing.fromValue = 0
                outgoing.toValue = -side * width
                outgoing.duration = duration
                outgoing.timingFunction = AppAnimation.PageSlide.timing
                outgoing.fillMode = .forwards
                outgoing.isRemovedOnCompletion = false
                picture.layer.add(outgoing, forKey: "coda.tabPush")
            }
            CATransaction.commit()
            // The tab view starts its fade as SwiftUI hands it the selection, in this pass
            // or the next; drop it in both.
            let container = container
            DispatchQueue.main.async {
                NativeTabPush.dropFades(in: container, depth: 4)
                DispatchQueue.main.async { NativeTabPush.dropFades(in: container, depth: 4) }
            }
        }
    }

    static func prepare() -> Prepared? {
        guard let (controller, container) = pages(), let host = container.superview else { return nil }
        let picture = container.snapshotView(afterScreenUpdates: false)
        if let picture {
            picture.frame = container.frame
            picture.isUserInteractionEnabled = false
            host.insertSubview(picture, aboveSubview: container)
        }
        let prepared = Prepared(controller: controller, container: container, picture: picture)
        if pending?.belongs(to: container) == true { pending?.cancel() }
        pending = prepared
        return prepared
    }

    /// Removes cross-fades only: opacity animations and transitions, not the page's own motion.
    fileprivate static func dropFades(in view: UIView, depth: Int) {
        let layer = view.layer
        for key in layer.animationKeys() ?? [] where !key.hasPrefix("coda.") {
            guard let animation = layer.animation(forKey: key) else { continue }
            if animation is CATransition || (animation as? CAPropertyAnimation)?.keyPath == "opacity" {
                layer.removeAnimation(forKey: key)
            }
        }
        guard depth > 0 else { return }
        for subview in view.subviews { dropFades(in: subview, depth: depth - 1) }
    }

    /// The tab bar controller's child holding the pages (`UITransitionView`), beside the
    /// tab bar's own. Found by layout, not by the shown page: by the time the selection
    /// reaches SwiftUI the next page is chosen but not yet added, and the swap is still
    /// to be drawn, which is what the push animates.
    private static func pageContainer() -> UIView? { pages()?.container }

    private static func pages() -> (controller: UITabBarController, container: UIView)? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter(\.isKeyWindow)
        for window in windows {
            guard let controller = tabBarController(in: window.rootViewController) else { continue }
            let container = controller.view.subviews.first { view in
                !view.isHidden && view.bounds.size == controller.view.bounds.size
                    && !controller.tabBar.isDescendant(of: view)
            }
            return container.map { (controller, $0) }
        }
        return nil
    }

    private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        if let tabs = controller as? UITabBarController { return tabs }
        for child in controller.children {
            if let tabs = tabBarController(in: child) { return tabs }
        }
        return nil
    }
}

/// Holds off auto-lock while `enabled`. Reapplied on activation so nothing
/// that touched the app-wide flag in between can leave it out of step.
private struct ScreenAwake: ViewModifier {
    let enabled: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear { apply(enabled) }
            .onDisappear { apply(false) }
            .onChange(of: enabled) { apply($0) }
            .onChange(of: scenePhase) { phase in
                if phase == .active { apply(enabled) }
            }
    }

    private func apply(_ awake: Bool) {
        UIApplication.shared.isIdleTimerDisabled = awake
    }
}

private enum NowPlayingTransitionID {
    static let surface = "now-playing-surface"
}

/// Login requested from the player must be presented by the player itself:
/// the main window is already presenting its full-screen cover on iOS 18+.
/// Keeping this state here also makes cancellation return to the same player.
// MARK: - Mini player bar for iOS

#if compiler(>=6.2)
/// Shows or hides the system tab bar through its `UITabBarController`, from outside the
/// `TabView`, so the tabs carry no `.toolbar(_:for: .tabBar)` (see `iOS26TabInterface`).
@available(iOS 26.0, *)
private struct NativeTabBarVisibility: UIViewRepresentable {
    let hidesBar: Bool
    let handlesCompactReselect: Bool
    let isInline: Bool
    let compactPlaybackCue: NativeCompactPlaybackCue
    let onTabTap: (Int, Date) -> Date
    let afterScrollToTop: () -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.hidesBar = hidesBar
        probe.handlesCompactReselect = handlesCompactReselect
        probe.reselector.isInline = isInline
        probe.tabPressMotion.isInline = isInline
        probe.reselector.afterScroll = afterScrollToTop
        probe.onTabTap = onTabTap
        compactPlaybackCue.play = { [weak probe] date in probe?.tabPressMotion.playTransportGlyphs(at:date) }
        probe.scheduleApply()
    }

    static func dismantleUIView(_ probe: Probe, coordinator: ()) { probe.detach() }

    final class Probe: UIView {
        var hidesBar = false
        var handlesCompactReselect = false
        let reselector = CompactTabTapObserver()
        let tabPressMotion = NativeTabPressMotion()
        var onTabTap: ((Int, Date) -> Date)?
        private var applyScheduled=false
        func scheduleApply() {
            guard !applyScheduled else{return}
            applyScheduled=true
            DispatchQueue.main.async { [weak self] in
                guard let self else{return}
                self.applyScheduled=false
                self.apply()
            }
        }
        private let cuedTouches = NSMapTable<UITouch,NSDate>(
            keyOptions:[.weakMemory,.objectPointerPersonality],valueOptions:.strongMemory)

        private func deliverTabCue(_ index: Int, for touch: UITouch, at date:Date) -> Date {
            if let prior=cuedTouches.object(forKey:touch) { return prior as Date }
            let shared=onTabTap?(index,date) ?? date
            cuedTouches.setObject(shared as NSDate,forKey:touch)
            return shared
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        func detach() {
            reselector.detach()
            tabPressMotion.detach()
        }

        func apply() {
            guard let window, let root = window.rootViewController,
                  let tabs = Self.tabBarController(in: root) else { detach(); return }
            if tabs.isTabBarHidden != hidesBar { tabs.setTabBarHidden(hidesBar, animated: false) }
            guard handlesCompactReselect else { detach(); return }
            applySelectedTabTint(to: tabs.tabBar)
            reselector.onTabTap = { [weak self] index, touch, date in self?.deliverTabCue(index, for:touch, at:date) ?? date }
            tabPressMotion.onTabTap = { [weak self] index, touch, date in self?.deliverTabCue(index, for:touch, at:date) ?? date }
            reselector.attach(window: window, tabs: tabs)
            tabPressMotion.attach(window: window, tabs: tabs, selectedTint: UIColor(Theme.accent))
        }

        /// Supply the same accent to every selected-state layout. Keep the
        /// system glass, existing item artwork, and unselected states intact.
        private func applySelectedTabTint(to bar: UITabBar) {
            let accent = UIColor(Theme.accent)
            if bar.tintColor != accent { bar.tintColor = accent }
            func updated(_ appearance: UITabBarAppearance) -> UITabBarAppearance? {
                let current = [appearance.stackedLayoutAppearance.selected,
                               appearance.inlineLayoutAppearance.selected,
                               appearance.compactInlineLayoutAppearance.selected]
                guard current.contains(where: {
                    $0.iconColor != accent ||
                    ($0.titleTextAttributes[.foregroundColor] as? UIColor) != accent
                }), let copy = appearance.copy() as? UITabBarAppearance else { return nil }
                for state in [copy.stackedLayoutAppearance.selected,
                              copy.inlineLayoutAppearance.selected,
                              copy.compactInlineLayoutAppearance.selected] {
                    state.iconColor = accent
                    var title = state.titleTextAttributes
                    title[.foregroundColor] = accent
                    state.titleTextAttributes = title
                }
                return copy
            }
            if let styled = updated(bar.standardAppearance) { bar.standardAppearance = styled }
            if let edge = bar.scrollEdgeAppearance, let styled = updated(edge) {
                bar.scrollEdgeAppearance = styled
            }
        }

        private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let tabs = tabBarController(in: child) { return tabs }
            }
            return nil
        }
    }
}

/// A collapsed-tab tap expands the native bar without necessarily selecting a
/// tab. Observe only its leading hit area at touch-down, and leave UIKit's
/// selection delegate and glass animation alone.
@available(iOS 26.0, *)
@MainActor
private final class CompactTabTapObserver: NSObject, UIGestureRecognizerDelegate {
    var isInline = false
    var afterScroll: (() -> Void)?
    var onTabTap: ((Int, UITouch, Date) -> Date)?
    private var admittedTap: NativeTabCueAdmission?
    private weak var tabs: UITabBarController?
    private weak var window: UIWindow?
    private weak var candidate: UIViewController?
    private var scrolling: Task<Void, Never>?
    private lazy var tap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        return tap
    }()

    func attach(window: UIWindow, tabs: UITabBarController) {
        guard self.window !== window || self.tabs !== tabs else { return }
        detach()
        self.window = window
        self.tabs = tabs
        window.addGestureRecognizer(tap)
    }

    func detach() {
        window?.removeGestureRecognizer(tap)
        tabs = nil
        window = nil
        candidate = nil
        admittedTap = nil
        cancel()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        candidate = nil
        admittedTap = nil
        guard let tabs, let window, !tabs.isTabBarHidden,
              let tabsView = tabs.viewIfLoaded, tabsView.window === window,
              let selected = tabs.selectedViewController, let hit = touch.view,
              hit.isDescendant(of: tabsView) || hit.isDescendant(of: tabs.tabBar),
              let accessory = tabs.bottomAccessory?.contentView, accessory.window === window,
              isInline || accessory.traitCollection.tabAccessoryEnvironment == .inline
        else { return false }
        let frame = accessory.convert(accessory.bounds, to: window)
        let point = touch.location(in: window)
        let leftToRight = tabsView.effectiveUserInterfaceLayoutDirection == .leftToRight
        let origin = leftToRight ? window.safeAreaInsets.left : window.safeAreaInsets.right
        let leading = leftToRight ? point.x : window.bounds.width - point.x
        let accessoryLeading = leftToRight ? frame.minX : window.bounds.width - frame.maxX
        guard frame.height >= 24, frame.width > 72,
              leading >= origin, leading <= min(accessoryLeading - 2, origin + 86),
              (frame.minY - 8 ... frame.maxY + 8).contains(point.y)
        else { return false }
        candidate = selected
        let index = tabs.tabBar.selectedItem.flatMap { tabs.tabBar.items?.firstIndex(of: $0) }
        admittedTap = NativeTabCueAdmission(touch: touch, start: point, index: index)
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func didTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let tabs else { return }
        let admitted = admittedTap
        admittedTap = nil
        if let window, let admitted, admitted.remainsTap(in: window) {
            let index = admitted.index ?? tabs.tabBar.selectedItem.flatMap { tabs.tabBar.items?.firstIndex(of: $0) }
            if let index { _ = onTabTap?(index, admitted.touch, Date()) }
        }
        // Keep scroll-to-top restricted to the same selected controller.
        guard let candidate, candidate === tabs.selectedViewController else { return }
        self.candidate = nil
        scrollToTop(tabs)
    }

    func cancel() {
        scrolling?.cancel()
        scrolling = nil
    }

    private func scrollToTop(_ tabs: UITabBarController) {
        guard let controller = tabs.selectedViewController, let pageView = controller.viewIfLoaded,
              let scroll = controller.contentScrollView(for: .bottom),
              scroll.window != nil, scroll.window === pageView.window,
              scroll.isDescendant(of: pageView) else { return }
        cancel()
        scrolling = Task { @MainActor [weak self, weak tabs, weak controller, weak scroll] in
            guard let tabs, let controller, let scroll,
                  !Task.isCancelled, tabs.selectedViewController === controller else { return }
            let target = -scroll.adjustedContentInset.top
            if abs(scroll.contentOffset.y - target) > 0.5 {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target),
                                        animated: !UIAccessibility.isReduceMotionEnabled)
                // Let the native scroll finish before the keyboard changes insets.
                for _ in 0..<40 {
                    if abs(scroll.contentOffset.y + scroll.adjustedContentInset.top) <= 1 { break }
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    guard tabs.selectedViewController === controller, scroll.window != nil else { return }
                }
            }
            guard !Task.isCancelled, tabs.selectedViewController === controller,
                  controller.contentScrollView(for: .bottom) === scroll, scroll.window != nil,
                  abs(scroll.contentOffset.y + scroll.adjustedContentInset.top) <= 2 else { return }
            self?.afterScroll?()
        }
    }
}

@available(iOS 26.0, *)
private struct MiniPlayerAccessoryModifier: ViewModifier {
    let transitionNamespace: Namespace.ID
    /// Off while the phone is turned: `LandscapeChromeBar` carries the mini player.
    let isEnabled: Bool
    let tabMotionChannel:AppChromePulseChannel
    let onTransportControlTap: (Date) -> Void
    let onPlacement: (Bool) -> Void

    /// Always attached so the TabView keeps its identity: adding the
    /// accessory later would rebuild every tab on first playback.
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) { accessory }
        } else {
            content.tabViewBottomAccessory { accessory }
        }
    }

    /// No `colorScheme` override: Liquid Glass switches its content between
    /// light and dark to stay legible over what scrolls beneath it (white over
    /// a dark artist hero, black over a light page). The app's appearance
    /// setting still reaches the accessory through the window's
    /// `overrideUserInterfaceStyle`.
    private var accessory: some View {
        IOSMiniPlayerAccessory(transitionNamespace: transitionNamespace, tabMotionChannel: tabMotionChannel,
                               onTransportControlTap: onTransportControlTap, onPlacement: onPlacement)
    }
}

@available(iOS 26.0, *)
private struct IOSMiniPlayerAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let transitionNamespace: Namespace.ID
    let tabMotionChannel:AppChromePulseChannel
    let onTransportControlTap: (Date) -> Void
    let onPlacement: (Bool) -> Void

    var body: some View {
        IOSMiniPlayerBar(presentation: presentation, tabMotionChannel: tabMotionChannel,
                         onTransportControlTap: onTransportControlTap)
            .nowPlayingTransitionSource(in: transitionNamespace)
            .onChange(of: placement, initial: true) { _, placement in
                if let placement { onPlacement(placement == .inline) }
            }
    }

    private var presentation: IOSMiniPlayerBar.Presentation {
        let placementIsInline = placement.map { $0 == .inline }
        return NowPlayingPresentationMetrics.shouldUseInlineMiniPlayerLayout(
            placementIsInline: placementIsInline
        ) ? .inlineAccessory : .bottomAccessory
    }
}
#endif

extension View {
    @ViewBuilder
    func nowPlayingTransitionSource(in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace {
            matchedTransitionSource(
                id: NowPlayingTransitionID.surface,
                in: namespace
            )
        } else {
            // Pre-18 the cover zooms out of the mini player by hand (see
            // CoverZoomMotion), so it needs the mini player's frame.
            modifier(NowPlayingZoomSourceReporter(cornerRadius: Theme.Layout.iPadChromeCornerRadius))
        }
    }
}

#endif
