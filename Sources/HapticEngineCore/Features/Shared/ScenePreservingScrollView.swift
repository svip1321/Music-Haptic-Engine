import SwiftUI

/// Keep the position with the SwiftUI page, rather than with a UIKit scroll
/// view that navigation can replace when the scene returns to the foreground.
struct ScenePreservingScrollView<Content: View>: View {
    var axes: Axis.Set = .vertical
    var showsIndicators = true
    var isPrimaryContent = true
    @ViewBuilder var content: () -> Content
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    @StateObject private var position: SceneScrollPosition
    @Environment(\.sceneScrollStore) private var scrollStore
    @Environment(\.sceneScrollPage) private var scrollPage
    @Environment(\.iPadChrome) private var iPadChrome
    @Environment(\.mainColumnGeometry) private var mainColumnGeometry

    private var allowsChromeOverflow: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && !compactWindowLayout && iPadChrome == .legacy && mainColumnGeometry != nil
    }

    /// iOS 16 drops a finger tap inside a nested horizontal scroll view when
    /// the touch's contact radius (about 30pt on iPad) reaches past the scroll
    /// view's top or bottom edge; a Pencil tap has no radius and still works.
    /// Transparent room inside the scroll view, cancelled by the same negative
    /// padding outside, keeps the layout while every finger contact on the
    /// content fits within the scroll view.
    ///
    /// The clearance makes the scroll view's frame reach 44pt past its laid
    /// out edges, over whatever sits next to it: the section header above a
    /// shelf ("推荐歌单 >"), a search field above keyword chips. The scroll
    /// view is drawn later, so it wins every tap in that band and the
    /// header's Button never fires (iOS 16 only). Whatever sits directly
    /// above a horizontal scroller must use `aboveHorizontalScroller()`.
    /// Restricting the scroll view with `contentShape` is not a fix: on
    /// iOS 16 it makes the scroll view swallow its own rows' taps.
    private var fingerTouchClearance: CGFloat {
        guard axes == .horizontal else { return 0 }
        if #available(iOS 17.0, *) { return 0 }
        return 44
    }

    init(_ axes: Axis.Set = .vertical, showsIndicators: Bool = true, isPrimaryContent: Bool = true,
         file: StaticString = #fileID, line: UInt = #line,
         @ViewBuilder content: @escaping () -> Content) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.isPrimaryContent = isPrimaryContent
        self.content = content
        _position = StateObject(wrappedValue: SceneScrollPosition(label: "\(file):\(line)", vertical: axes == .vertical))
    }

    var body: some View {
        ScrollView(axes, showsIndicators: showsIndicators) {
            content()
                .background(SceneScrollProbe(position: position,
                    store: axes.contains(.vertical) ? scrollStore : nil, page: scrollPage,
                    isPrimaryContent: isPrimaryContent && axes == .vertical,
                    allowsChromeOverflow: allowsChromeOverflow))
                .padding(.vertical, fingerTouchClearance)
        }
        .padding(.vertical, -fingerTouchClearance)
        .modifier(IPadScrollOverflow(enabled: allowsChromeOverflow))
    }
}


private struct IPadScrollOverflow: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *), enabled {
            content.scrollClipDisabled()
        } else {
            content
        }
    }
}

extension View {
    /// Draws this view above a following horizontal `ScenePreservingScrollView`
    /// sibling. On iOS 16 that scroll view's frame reaches 44pt above its
    /// layout (`fingerTouchClearance`) and takes every tap there, so a section
    /// header or field right above a shelf cannot be tapped. Apply it to the
    /// stack child above the shelf (or inside the header's own body); the
    /// z-order trait must reach the stack that holds both.
    func aboveHorizontalScroller() -> some View {
        zIndex(1)
    }
}

/// Register Form/List pages with the same native bottom-bar behavior as scroll pages.
extension View {
    @ViewBuilder
    func nativeTabBarScrolling() -> some View {
        background(SceneScrollProbe(position: nil, store: nil, page: nil,
                                    isPrimaryContent: true, searchesDescendants: true))
    }
}

/// Owned above NavigationSplitView. iPadOS 16 can replace the entire detail
/// subtree during app-switcher adaptation, including its SwiftUI StateObjects.
final class SceneScrollPositionStore: ObservableObject {
    struct Page: Hashable {
        var section: SidebarItem
        var path: [Destination]
    }

    struct Key: Hashable {
        var page: Page
        var location: String
    }

    var offsets: [Key: CGPoint] = [:]
}

private struct SceneScrollStoreKey: EnvironmentKey {
    static let defaultValue: SceneScrollPositionStore? = nil
}

private struct SceneScrollPageKey: EnvironmentKey {
    static let defaultValue: SceneScrollPositionStore.Page? = nil
}

extension EnvironmentValues {
    var sceneScrollStore: SceneScrollPositionStore? {
        get { self[SceneScrollStoreKey.self] }
        set { self[SceneScrollStoreKey.self] = newValue }
    }

    var sceneScrollPage: SceneScrollPositionStore.Page? {
        get { self[SceneScrollPageKey.self] }
        set { self[SceneScrollPageKey.self] = newValue }
    }
}

private struct SceneScrollProbe: UIViewRepresentable {
    let position: SceneScrollPosition?
    let store: SceneScrollPositionStore?
    let page: SceneScrollPositionStore.Page?
    let isPrimaryContent: Bool
    var searchesDescendants = false
    var allowsChromeOverflow = false

    func makeUIView(context: Context) -> Probe {
        position?.configure(store: store, page: page)
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.position = position
        probe.isPrimaryContent = isPrimaryContent
        probe.searchesDescendants = searchesDescendants
        probe.allowsChromeOverflow = allowsChromeOverflow
        return probe
    }

    func updateUIView(_ view: Probe, context: Context) {
        position?.configure(store: store, page: page)
        view.isPrimaryContent = isPrimaryContent
        view.searchesDescendants = searchesDescendants
        view.allowsChromeOverflow = allowsChromeOverflow
        view.connect()
        view.scheduleRegistration()
    }

    static func dismantleUIView(_ view: Probe, coordinator: Void) {
        view.unregisterPrimaryScrollView()
        view.restoreClipping()
    }

    final class Probe: UIView {
        var position: SceneScrollPosition?
        var isPrimaryContent = false
        var searchesDescendants = false
        var allowsChromeOverflow = false
        private weak var overflowScrollView: UIScrollView?
        private var originalClipping = true

        func restoreClipping() {
            overflowScrollView?.clipsToBounds = originalClipping
            overflowScrollView = nil
        }

        private func updateClipping() {
            guard allowsChromeOverflow else {
                restoreClipping()
                return
            }
            // Every shelf and enclosing vertical viewport has its own probe.
            // Change only our scroll view so nested probes never fight over
            // restoring an ancestor's clipping, or retain their own hierarchy.
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    if overflowScrollView !== scroll {
                        restoreClipping()
                        originalClipping = scroll.clipsToBounds
                        overflowScrollView = scroll
                    }
                    scroll.clipsToBounds = false
                    return
                }
                ancestor = view.superview
            }
        }

        private struct Registration {
            weak var controller: UIViewController?
            weak var previousScrollView: UIScrollView?
        }
        private var registrations: [Registration] = []
        private weak var registeredScrollView: UIScrollView?
        private var registrationScheduled = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                unregisterPrimaryScrollView()
                restoreClipping()
            }
            connect()
            scheduleRegistration()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            connect()
        }

        func connect() {
            guard window != nil else { return }
            updateClipping()
            if !isPrimaryContent { unregisterPrimaryScrollView() }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    position?.attach(scroll)
                    registerPrimaryScrollView(scroll)
                    return
                }
                if searchesDescendants {
                    if let scroll = verticalScrollView(in: view) {
                        registerPrimaryScrollView(scroll)
                        return
                    }
                    // Stay inside this page's hosting controller; never attach
                    // a Form probe to another tab or a presented sheet.
                    if view.next is UIViewController { return }
                }
                ancestor = view.superview
            }
        }

        private func verticalScrollView(in view: UIView) -> UIScrollView? {
            guard !view.isHidden, view.alpha > 0 else { return nil }
            if let scroll = view as? UIScrollView,
               !(scroll is UITextView), scroll.isScrollEnabled,
               scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height {
                return scroll
            }
            for child in view.subviews {
                if let scroll = verticalScrollView(in: child) { return scroll }
            }
            return nil
        }

        func scheduleRegistration() {
            guard isPrimaryContent, window != nil, !registrationScheduled else { return }
            registrationScheduled = true
            // SwiftUI attaches its navigation/tab containers after the probe.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.registrationScheduled = false
                self.connect()
            }
        }

        @objc private func scrollGestureChanged(_ gesture: UIPanGestureRecognizer) {
            // Reconnect before UIKit processes a new scrolling interaction.
            if gesture.state == .began { connect() }
        }

        private func registerPrimaryScrollView(_ scroll: UIScrollView) {
            guard #available(iOS 26.0, *), isPrimaryContent,
                  UIDevice.current.userInterfaceIdiom == .phone else { return }
            var responder: UIResponder? = self
            var contentController: UIViewController?
            while let current = responder {
                if let controller = current as? UIViewController {
                    contentController = controller
                    break
                }
                responder = current.next
            }
            guard let contentController else { return }

            // The tab bar observes its direct child. Registering only the
            // navigation stack's top screen leaves SwiftUI's intervening
            // hosting controllers free to select a horizontal shelf instead.
            var owners: [UIViewController] = []
            var ancestor: UIViewController? = contentController
            while let controller = ancestor, !(controller is UITabBarController) {
                guard let view = controller.viewIfLoaded, scroll.isDescendant(of: view) else { break }
                if let navigation = controller as? UINavigationController,
                   let visible = navigation.topViewController,
                   let visibleView = visible.viewIfLoaded,
                   !scroll.isDescendant(of: visibleView) { return }
                owners.append(controller)
                ancestor = controller.parent
            }
            guard let tabController = ancestor as? UITabBarController,
                  let selected = tabController.selectedViewController,
                  owners.contains(where: { $0 === selected }) else { return }

            let sameOwners = registrations.count == owners.count
                && zip(registrations, owners).allSatisfy { $0.controller === $1 }
            if registeredScrollView !== scroll || !sameOwners {
                unregisterPrimaryScrollView()
                registeredScrollView = scroll
                registrations = owners.map { owner in
                    let previous = owner.contentScrollView(for: .bottom)
                    return Registration(controller: owner, previousScrollView: previous === scroll ? nil : previous)
                }
                scroll.panGestureRecognizer.addTarget(self, action: #selector(scrollGestureChanged(_:)))
                for owner in owners { owner.setContentScrollView(scroll, for: .bottom) }
            } else {
                for owner in owners where owner.contentScrollView(for: .bottom) !== scroll {
                    owner.setContentScrollView(scroll, for: .bottom)
                }
            }
        }

        func unregisterPrimaryScrollView() {
            guard let scroll = registeredScrollView else {
                registrations.removeAll()
                return
            }
            scroll.panGestureRecognizer.removeTarget(self, action: #selector(scrollGestureChanged(_:)))
            for registration in registrations.reversed() {
                if let controller = registration.controller,
                   controller.contentScrollView(for: .bottom) === scroll {
                    controller.setContentScrollView(registration.previousScrollView, for: .bottom)
                }
            }
            registrations.removeAll()
            registeredScrollView = nil
        }
    }
}

/// A saved bounce is not a scroll position: restoring it can expose the
/// native refresh control at the top even though no new pull occurred.
private enum SceneScrollRestoreEdge {
    static func offset(_ saved: CGPoint, adjustedTop: CGFloat, hasVerticalRefresh: Bool,
                       isRefreshing: Bool, isTracking: Bool) -> CGPoint? {
        guard hasVerticalRefresh else { return saved }
        guard !isRefreshing, !isTracking else { return nil }
        return CGPoint(x: saved.x, y: max(saved.y, -adjustedTop))
    }
}

/// A transient shade keeps native scroll ownership. A true background
/// transition may change even a retained UIScrollView on modern iOS.
enum SceneScrollResumePolicy {
    static func requiresRestore(replaced:Bool,backgrounded:Bool,positionDiffers:Bool)->Bool {
        replaced || (backgrounded && positionDiffers)
    }
}

private final class SceneScrollPosition: NSObject, ObservableObject {
    private let label: String
    private let vertical: Bool
    private weak var scrollView: UIScrollView?
    private var observations: [NSKeyValueObservation] = []
    private var store: SceneScrollPositionStore?
    private var storageKey: SceneScrollPositionStore.Key?
    /// `x` is measured from the leading content edge, not the raw content
    /// offset: the left safe-area inset changes with rotation (and with the
    /// snapshot layout of a backgrounded scene), and a raw landscape offset
    /// restored in portrait leaves that inset as blank space before the content.
    private var offset: CGPoint? {
        didSet {
            if let storageKey, let offset { store?.offsets[storageKey] = offset }
        }
    }
    private var leadingInset: CGFloat?
    private var startsAtTop = false
    private var suspended = false
    private var replacedWhileSuspended=false
    private var actuallyBackgrounded=false
    private var restoring = false
    private var restoringRetained=false
    private var applying = false
    private var restoreScheduled = false
    private var settleWork: DispatchWorkItem?

    init(label: String, vertical: Bool) {
        self.label = label
        self.vertical = vertical
        super.init()
        suspended = UIApplication.shared.applicationState != .active
        // UIApplication resigns before the scene's snapshot layout starts.
        NotificationCenter.default.addObserver(self, selector: #selector(suspend),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(markBackgrounded),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(prepareForeground),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resume),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    deinit {
        settleWork?.cancel()
    }

    func configure(store: SceneScrollPositionStore?, page: SceneScrollPositionStore.Page?) {
        guard let store, let page else { return }
        let key = SceneScrollPositionStore.Key(page: page, location: label)
        guard self.store !== store || storageKey != key else { return }
        self.store = store
        storageKey = key
        offset = store.offsets[key]
        startsAtTop = offset == nil
        if scrollView != nil, !suspended { beginRestoring() }
    }

    func attach(_ scroll: UIScrollView) {
        guard scrollView !== scroll else { return }
        scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(userDidScroll))
        observations.removeAll()
        scrollView = scroll
        if suspended { replacedWhileSuspended=true }
        scroll.panGestureRecognizer.addTarget(self, action: #selector(userDidScroll))
        if offset == nil { startsAtTop = true }
        leadingInset = scroll.adjustedContentInset.left
        observations = [
            scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                guard let self, !self.suspended, !self.applying, !self.followLeadingInset(of: scroll) else { return }
                if self.restoring { self.scheduleRestore() }
                else if !self.suspended && !self.startsAtTop { self.offset = self.recorded(scroll) }
            },
            scroll.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                if self?.restoring == true { self?.scheduleRestore() }
            },
            scroll.observe(\.bounds, options: [.new]) { [weak self] scroll, _ in
                guard let self, !self.suspended, !self.applying, !self.followLeadingInset(of: scroll) else { return }
                if self.restoring { self.scheduleRestore() }
            }
        ]
        // A replacement scroll view must use the old page position as well.
        if !suspended { beginRestoring() }
    }

    @objc private func suspend() {
        settleWork?.cancel()
        // Offset observations keep the last foreground position; do not read
        // it here, when UIKit may already have performed a snapshot layout.
        suspended = true
        replacedWhileSuspended=false
        actuallyBackgrounded=false
        restoring = false
        restoringRetained=false
    }

    @objc private func markBackgrounded() { actuallyBackgrounded=true }

    @objc private func prepareForeground() {
        // Restore a changed position before the live screen is revealed.
        // Never force a layout pass or restart scrolling during the system
        // animation. The saved checkpoint stays intact until settling.
        guard suspended,actuallyBackgrounded,!replacedWhileSuspended,
              let scroll=scrollView,scroll.window != nil else{return}
        if #available(iOS 17,*) { restoreRetainedOffset(in:scroll) }
    }

    private func restoreRetainedOffset(in scroll:UIScrollView) {
        guard !scroll.isTracking,!scroll.isDragging,!scroll.isDecelerating else{return}
        let refresh=vertical ? scroll.refreshControl:nil
        guard let target=SceneScrollRestoreEdge.offset(targetOffset(in:scroll),
            adjustedTop:scroll.adjustedContentInset.top,hasVerticalRefresh:refresh != nil,
            isRefreshing:refresh?.isRefreshing == true,isTracking:false),
              Self.positionDiffers(scroll.contentOffset,target) else{return}
        applying=true
        UIView.performWithoutAnimation { scroll.setContentOffset(target,animated:false) }
        applying=false
    }

    @objc private func resume() {
        guard suspended else { return }
        suspended = false
        let replaced=replacedWhileSuspended
        let backgrounded=actuallyBackgrounded
        replacedWhileSuspended=false
        actuallyBackgrounded=false
        guard let scroll=scrollView else{return}
        if !replaced && backgrounded, #available(iOS 17,*) {
            // A live scroll view can still have a layout pass queued after
            // willEnterForeground. Protect the saved offset through that
            // native pass, without layoutIfNeeded or repeated no-op writes.
            restoringRetained=true
            restoring=true
            restoreRetainedOffset(in:scroll)
            scheduleRestore()
            return
        }
        if !SceneScrollResumePolicy.requiresRestore(replaced:replaced,backgrounded:backgrounded,
                  positionDiffers:Self.positionDiffers(scroll.contentOffset,targetOffset(in:scroll))) {
            leadingInset=scroll.adjustedContentInset.left
            startsAtTop=false
            offset=recorded(scroll)
            return
        }
        beginRestoring()
    }

    private static func positionDiffers(_ a:CGPoint,_ b:CGPoint)->Bool {
        abs(a.x-b.x)>0.5 || abs(a.y-b.y)>0.5
    }
    private func targetOffset(in scroll:UIScrollView)->CGPoint {
        startsAtTop ? CGPoint(x:-scroll.adjustedContentInset.left,y:-scroll.adjustedContentInset.top)
            : contentOffset(for:offset ?? recorded(scroll),in:scroll)
    }

    @objc private func userDidScroll() {
        guard let scroll = scrollView,
              scroll.panGestureRecognizer.state == .began || scroll.panGestureRecognizer.state == .changed else { return }
        settleWork?.cancel()
        restoring = false
        restoringRetained=false
        startsAtTop = false
        offset = recorded(scroll)
    }

    private func recorded(_ scroll: UIScrollView) -> CGPoint {
        CGPoint(x: scroll.contentOffset.x + scroll.adjustedContentInset.left, y: scroll.contentOffset.y)
    }

    private func contentOffset(for saved: CGPoint, in scroll: UIScrollView) -> CGPoint {
        let left = scroll.adjustedContentInset.left
        return CGPoint(x: max(saved.x, 0) - left, y: saved.y)
    }

    /// Rotation changes the leading safe-area inset without moving the
    /// content. Keep the leading content edge where it was instead of letting
    /// the old inset become a gap. Returns whether the offset was corrected.
    private func followLeadingInset(of scroll: UIScrollView) -> Bool {
        let inset = scroll.adjustedContentInset.left
        guard let previous = leadingInset, previous != inset else {
            leadingInset = inset
            return false
        }
        leadingInset = inset
        guard !scroll.isTracking, !scroll.isDecelerating else { return false }
        let savedX = startsAtTop ? 0 : (offset?.x ?? scroll.contentOffset.x + previous)
        let target = CGPoint(x: max(savedX, 0) - inset, y: scroll.contentOffset.y)
        guard scroll.contentOffset != target else { return true }
        applying = true
        UIView.performWithoutAnimation { scroll.setContentOffset(target, animated: false) }
        applying = false
        return true
    }

    private func beginRestoring() {
        restoringRetained=false
        restoring = true
        scheduleRestore()
    }

    private func scheduleRestore() {
        guard !restoreScheduled, !suspended else { return }
        restoreScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.restoreScheduled = false
            guard self.restoring, !self.suspended, let scroll = self.scrollView,
                  scroll.window != nil else { return }
            self.applying = true
            // The native push or return may already have the exact position.
            // Only force a layout when there is an actual restoration gap.
            if !self.restoringRetained && Self.positionDiffers(scroll.contentOffset,self.targetOffset(in:scroll)) {
                scroll.layoutIfNeeded()
            }
            self.leadingInset = scroll.adjustedContentInset.left
            let proposed=self.targetOffset(in:scroll)
            let refresh = self.vertical ? scroll.refreshControl : nil
            guard let offset = SceneScrollRestoreEdge.offset(
                proposed, adjustedTop: scroll.adjustedContentInset.top, hasVerticalRefresh: refresh != nil,
                isRefreshing: refresh?.isRefreshing == true, isTracking: scroll.isTracking || scroll.isDragging
            ) else {
                // A real refresh/pull owns the scroll position. Don't force
                // the checkpoint back into place as UIKit retracts the control.
                self.applying = false
                self.settleWork?.cancel()
                self.startsAtTop = false
                self.restoring = false
                return
            }
            if Self.positionDiffers(scroll.contentOffset,offset) {
                UIView.performWithoutAnimation { scroll.setContentOffset(offset, animated: false) }
            }
            self.applying = false
            // A scene can lay out more than once after activation. Continue
            // protecting the saved position until those changes have settled.
            self.settleWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.startsAtTop = false
                self.offset = self.recorded(scroll)
                self.restoring = false
                self.restoringRetained=false
            }
            self.settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
}

