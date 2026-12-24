import SwiftUI
#if os(iOS)
import UIKit
import QuartzCore
#endif

/// The active page supplies the same color to its system bar and window safe areas.
struct AppPageBackgroundKey: PreferenceKey {
    static var defaultValue: Color?
    static func reduce(value: inout Color?, nextValue: () -> Color?) {
        value = nextValue() ?? value
    }
}

private struct AppMainTitleBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct AppMainTitleHiddenKey: PreferenceKey {
    static var defaultValue: Bool?
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        value = nextValue() ?? value
    }
}

private struct AppMainTitleHiddenEnvironmentKey: EnvironmentKey {
    static let defaultValue = false
}

/// A tab root's in-page title. Its page lays out below the navigation bar,
/// so the bar's bottom edge is the page's own top edge.
private struct AppTabRootTitleBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct AppTabRootTitleKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct AppRootTitleEntryDateKey: EnvironmentKey {
    static let defaultValue: Date? = nil
}

private struct PhoneLandscapeChromeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// A turned iPhone: pages drop their navigation bar for `LandscapeChromeBar`.
    var phoneLandscapeChrome: Bool {
        get { self[PhoneLandscapeChromeKey.self] }
        set { self[PhoneLandscapeChromeKey.self] = newValue }
    }

    var appMainTitleHidden: Bool {
        get { self[AppMainTitleHiddenEnvironmentKey.self] }
        set { self[AppMainTitleHiddenEnvironmentKey.self] = newValue }
    }

    var appRootTitleEntryDate: Date? {
        get { self[AppRootTitleEntryDateKey.self] }
        set { self[AppRootTitleEntryDateKey.self] = newValue }
    }

    /// Set on a phone tab root; `AppTabRootTitleHeader` draws it.
    var appTabRootTitle: String? {
        get { self[AppTabRootTitleKey.self] }
        set { self[AppTabRootTitleKey.self] = newValue }
    }
}

/// The large title of a phone tab root, placed first in its scrolling content.
/// UIKit's large title always sits below a full empty bar row; this one
/// starts inside that row so the gap under the status bar is smaller, and
/// the bar shows the inline title once it scrolls away, as UIKit's does.
/// Renders nothing where the system large title is used.
/// The stack holding it lifts itself with `appTabRootTitleLift`; the header
/// can't, since a view's laid-out height can't go below zero.
struct AppTabRootTitleHeader: View {
    /// Space the page already puts between the title and the next row.
    var pageGapBelow: CGFloat = 0
    @Environment(\.appTabRootTitle) private var title
    private var phoneLayout = PhonePageLayout()

    init(pageGapBelow: CGFloat = 0) {
        self.pageGapBelow = pageGapBelow
    }

    /// How far the title reaches up into the 44pt bar row.
    static let barOverlap: CGFloat = 36
    /// Every tab keeps the same gap under its title.
    static let gapBelow: CGFloat = 12

    var body: some View {
        if let title {
            AppPageTitleText(title:title,style:.root,onOwnEntry:false)
                .anchorPreference(key: AppTabRootTitleBoundsKey.self, value: .bounds) { $0 }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, phoneLayout.contentInset)
                .padding(.bottom, Self.gapBelow - pageGapBelow)
                .allowsHitTesting(false)
        }
    }
}

/// Lifts the stack whose first row is `AppTabRootTitleHeader` so the title
/// starts inside the navigation bar row.
private struct AppTabRootTitleLift: ViewModifier {
    let pageTopPadding: CGFloat
    @Environment(\.appTabRootTitle) private var title

    func body(content: Content) -> some View {
        content.padding(.top, title == nil ? 0 : -(AppTabRootTitleHeader.barOverlap + pageTopPadding))
    }
}

extension View {
    /// Apply outside the stack's own top padding, passed as `pageTopPadding`.
    func appTabRootTitleLift(pageTopPadding: CGFloat = 0) -> some View {
        modifier(AppTabRootTitleLift(pageTopPadding: pageTopPadding))
    }
}

extension View {
    /// Every main tab shares title sizing and the same native toolbar host.
    func appRootNavigationTitle(_ title: String) -> some View {
        modifier(AppRootNavigationTitle(title: title, tabRoot: false))
    }

    /// A tab's first page. On the phone its large title is drawn by
    /// `AppTabRootTitleHeader`, which the page puts first in its content.
    func appTabRootNavigationTitle(_ title: String) -> some View {
        modifier(AppRootNavigationTitle(title: title, tabRoot: true))
    }

    func appMainTitleBounds() -> some View {
        anchorPreference(key: AppMainTitleBoundsKey.self, value: .bounds) { $0 }
    }

    /// Mark the title itself, rather than the cover or the entire header, so
    /// wrapping, Dynamic Type and different header layouts share one boundary.
    func appMainTitle() -> some View {
        appPageTitleMotion(onOwnEntry: true)
            .anchorPreference(key: AppMainTitleBoundsKey.self, value: .bounds) { $0 }
    }

    @ViewBuilder
    func appNavigationBarBackground() -> some View {
        modifier(AppNavigationBarBackground())
    }
}

extension View {
    /// Change only the rendered text; the title bounds, scroll edge and toolbar stay put.
    @ViewBuilder
    func appPageTitleMotion(line: Int = 0, onOwnEntry: Bool = false,
                                nativeDetailTitle:String?=nil,nativeDetailCentered:Bool=false,nativeCaptionStyle:AppPageCardInkStyle?=nil) -> some View {
        #if os(iOS)
        if #available(iOS 17, *) { modifier(AppPageTitleMotion(line:line,onOwnEntry:onOwnEntry,nativeDetailTitle:nativeDetailTitle,nativeDetailCentered:nativeDetailCentered,nativeCaptionStyle:nativeCaptionStyle)) }
        else { self }
        #else
        self
        #endif
    }
}

enum AppPageTitleStyle:Equatable {
    case root,featured,centeredDetail,providerDetail,leadingDetail
    var font:Font {
        switch self {
        case .root: return Theme.Typography.pageTitle
        case .featured: return Theme.Typography.sectionTitle.bold()
        default: return Theme.Typography.detailTitle
        }
    }
    var lineLimit:Int? {
        switch self {
        case .root,.providerDetail:return 1
        case .centeredDetail,.leadingDetail:return 2
        case .featured:return nil
        }
    }
    var minimumScale:CGFloat {
        switch self { case .root:return 0.6;case .leadingDetail:return 0.75;default:return 1 }
    }
    var textAlignment:TextAlignment { self == .centeredDetail ? .center : .leading }
    var frameAlignment:Alignment { self == .centeredDetail ? .center : .leading }
    var isHeader:Bool { self != .providerDetail }

    func text(_ value:String)->some View {
        Text(value).font(font).lineLimit(lineLimit)
            .multilineTextAlignment(textAlignment).minimumScaleFactor(minimumScale)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }
}

/// A single real Text supplies layout, accessibility and rendered content.
/// Use the same proven view transform for every ordinary page title,
/// not a second hosted SwiftUI tree over an invisible original title.
struct AppPageTitleText:View {
    let title:String
    let style:AppPageTitleStyle
    var line:Int=0
    var onOwnEntry=true
    var body:some View {
        AppPageTitleLeaf(title:title,style:style,line:line,onOwnEntry:onOwnEntry)
            .equatable()
    }
}

// Keep the native title content independent of parent-only changes
// (album shelf paging, button state, account refresh). The leaf's own
// animation state and environment/visual channel still propagate normally.
private struct AppPageTitleLeaf:View,Equatable {
    let title:String
    let style:AppPageTitleStyle
    let line:Int
    let onOwnEntry:Bool
    var body:some View {
        style.text(title).appPageTitleMotion(line:line,onOwnEntry:onOwnEntry,
            nativeDetailTitle:style == .featured ? nil:title,
            nativeDetailCentered:style == .centeredDetail,
            nativeCaptionStyle:style == .root ? .rootTitle:(style == .providerDetail ? .providerTitle:nil))
    }
}

#if os(iOS)
@available(iOS 17.0, macOS 14.0, *)
private struct NativePageTitlePose {
    var scale: Double = 1
    var y: Double = 0

    // The first title line has zero delay regardless of remaining time.
    // All of its normalized coefficients are invariant under retiming.
    // Keep one curve, rather than rebuilding a KeyframeTimeline for each
    // long-title pulse, while preserving the approved 17% rebound.
    static let lineZeroTrajectory:AppPageRenderRun.Trajectory = {
        let duration=AppTabMotionTiming.duration
        let timeline=KeyframeTimeline(initialValue:NativePageTitlePose()) {
            tracks(line:0,remaining:duration,age:0)
        }
        return .compiled(duration:duration,
                         breakpoints:normalizedBreakpoints(line:0,remaining:duration),
                         sample:{ progress in
            let pose=timeline.value(progress:progress)
            return .init(scale:pose.scale,y:pose.y)
        })
    }()

    // All title/caption lines use the same shape. Only the first
    // interval length changes for the line's stagger; all other intervals
    // are scaled together. Map elapsed time to the single compiled curve,
    // avoiding a new KeyframeTimeline for every small text on each tap.
    static func retimedTrajectory(line:Int,remaining:Double)->AppPageRenderRun.Trajectory {
        if line == 0 {
            return .init(duration:remaining,value:lineZeroTrajectory.value,nativeCaptionCurve:lineZeroTrajectory.nativeCaptionCurve)
        }
        let duration=AppTabMotionTiming.duration
        let delay=min(remaining*0.14,Double(line)*0.042)
        let speed=(remaining-delay)/duration
        let first=0.22*speed+delay
        let normalized=lineZeroTrajectory.value
        return .compiled(duration:remaining,breakpoints:normalizedBreakpoints(line:line,remaining:remaining),sample:{ progress in
            let elapsed=min(1,max(0,progress))*remaining
            let baseTime=elapsed<=first ? elapsed/first*0.22 : 0.22+(elapsed-first)/speed
            return normalized(min(1,max(0,baseTime/duration)))
        })
    }

    static func normalizedBreakpoints(line:Int,remaining:Double)->[Double] {
        let delay=min(remaining*0.14,Double(line)*0.042)
        let speed=(remaining-delay)/0.77
        return [0,0.22*speed+delay,0.415*speed+delay,0.55*speed+delay,
                0.69*speed+delay,0.70*speed+delay,remaining].map{$0/remaining}
    }

    @KeyframesBuilder<NativePageTitlePose>
    static func tracks(line: Int, remaining: Double, age: Double) -> some Keyframes<NativePageTitlePose> {
        let originalDelay = Double(line) * 0.042
        // Keep the approved 42 ms title/subtitle offset even when the
        // first render arrives late. The rebound is what gets retimed.
        let delay = min(remaining * 0.14, originalDelay)
        let speed = (remaining - delay) / 0.77
        let low = MiniTrackSummaryPose(time: 0.22 + originalDelay).text(line)
        let high = MiniTrackSummaryPose(time: 0.415 + originalDelay).text(line)
        let after = MiniTrackSummaryPose(time: 0.55 + originalDelay).text(line)
        let final = MiniTrackSummaryPose(time: 0.69 + originalDelay).text(line)
        KeyframeTrack(\.scale) {
            CubicKeyframe(1 + (low.scale - 1) / 0.58, duration: 0.22 * speed + delay, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(1 + (high.scale - 1) / 0.58, duration: 0.195 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(1 + (after.scale - 1) / 0.58, duration: 0.135 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(1.0, duration: 0.15 * speed, startVelocity: 0, endVelocity: 0)
            LinearKeyframe(1.0, duration: 0.07 * speed)
        }
        KeyframeTrack(\.y) {
            CubicKeyframe(low.y, duration: 0.22 * speed + delay, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(high.y, duration: 0.195 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(after.y, duration: 0.135 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(final.y, duration: 0.14 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(0.0, duration: 0.08 * speed, startVelocity: 0, endVelocity: 0)
        }
    }
}

@available(iOS 17, *)
private struct AppPageTitleMotion: ViewModifier {
    let line: Int
    let onOwnEntry: Bool
    let nativeDetailTitle:String?
    let nativeDetailCentered:Bool
    let nativeCaptionStyle:AppPageCardInkStyle?
    @Environment(\.appRootTitleEntryDate) private var rootEntry
    @Environment(\.appPageElementCue) private var pageEntry
    @Environment(\.appPageSongMotionChannel) private var songChannel
    @Environment(\.pushedDestination) private var destination
    @Environment(\.appPageRootOwnsCue) private var rootOwnsCue
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var titleVisible=true
    @State private var ownEntry: Date?
    @State private var run: AppPageRenderRun?

    @State private var blockedThrough:Date?
    private var renderEnabled: Bool {
        UIDevice.current.userInterfaceIdiom == .phone &&
        (verticalSizeClass != .compact || pageEntry?.songTap == true) &&
        !reduceMotion
    }
    private var enabled: Bool {renderEnabled && scenePhase == .active}
    private var cue: Date? {
        guard enabled else { return nil }
        if onOwnEntry {
            let routed = pageEntry.flatMap { $0.scope.matches(destination?.hashValue) ? $0.date : nil }
            return [ownEntry, routed].compactMap { $0 }.max()
        }
        return rootEntry
    }

    func body(content: Content) -> some View {
        let viewport=AppPageElementCue.captureViewport()
        return rendered(content)
        .onGeometryChange(for:Bool.self) { proxy in
            let frame=proxy.frame(in:.global)
            guard !frame.isEmpty,viewport.intersects(frame) else{return false}
            let local=CGRect(origin:.zero,size:proxy.size)
            return proxy.bounds(of:.scrollView).map{local.intersects($0)} ?? true
        } action:{titleVisible=$0}
        .onAppear {
            if onOwnEntry, enabled, !rootOwnsCue, pageEntry == nil, ownEntry == nil { ownEntry = Date() }
            request(cue)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { blockedThrough=Date() }
        }
        .onChange(of: cue) { request($0) }
        .onChange(of: titleVisible) { visible in
            // A title revealed during the original entry may join that
            // same batch. Scrolling back after a tap never replays it.
            if visible,pageEntry?.entering == true { request(cue) }
        }
        .onReceive(songChannel?.events(for:destination?.hashValue) ?? AppPageSongMotionChannel.empty) { event in
            guard enabled, event.scope.matches(destination?.hashValue) else { return }
            // Root titles hidden behind a detail are not subscribed to its tap.
            if onOwnEntry || event.scope == .root { start(event.date,batchAge:event.batchAge,batchUptime:event.batchUptime) }
        }
    }

    @ViewBuilder private func rendered(_ content:Content)->some View {
        if #available(iOS 18,*),UIDevice.current.userInterfaceIdiom == .phone,
           let nativeDetailTitle {
            content.appPageCompositedDetailTitle(nativeDetailTitle,centered:nativeDetailCentered,run:run,enabled:renderEnabled,captionStyle:nativeCaptionStyle)
        } else {
            content.modifier(AppPageAffineEffect(progress:run?.target ?? 0,run:run,
                                                 leading:true,rotates:false,enabled:renderEnabled).ignoredByLayout())
        }
    }

    private func request(_ date:Date?) {
        guard enabled,titleVisible,let date,blockedThrough.map({date>$0}) ?? true,run.map({date>$0.date}) ?? true,
              Date().timeIntervalSince(date)<0.32 else{return}
        // A hidden root title must not animate on its pushed page's cue.
        if !onOwnEntry,let pageEntry,pageEntry.date==date,
           pageEntry.scope != .root,pageEntry.scope != .all {return}
        if let songChannel,let entry=AppPageTitleEntryRouting.scopedCue(
            date:date,entry:pageEntry,destination:destination?.hashValue,onOwnEntry:onOwnEntry) {
            if songChannel.alreadyDelivered(entry) {start(date)}
            else {songChannel.send(entry)}
        } else { start(date) }
    }

    private func start(_ cue: Date?,batchAge:Double?=nil,batchUptime:Double?=nil) {
        guard enabled,titleVisible,let cue,blockedThrough.map({cue>$0}) ?? true, run.map({ cue > $0.date }) ?? true else { return }
        let age = batchAge ?? max(0, Date().timeIntervalSince(cue))
        guard let timing = AppTabMotionTiming.window(age: age, nominalDelay: 0) else { return }
        let next = AppPageRenderRun.next(date: cue, previous: run,
                                         now: batchUptime ?? ProcessInfo.processInfo.systemUptime) { _ in
            NativePageTitlePose.retimedTrajectory(line:line,remaining:timing.remaining)
        }
        if batchAge != nil {run=next}
        else {withAnimation(.linear(duration:next.duration)){run=next}}
    }
}
#endif

private struct AppRootNavigationTitle: ViewModifier {
    let title: String
    let tabRoot: Bool
    @Environment(\.locale) private var appLocale
    #if os(iOS)
    var phoneLayout = PhonePageLayout()
    @Environment(\.phoneLandscapeChrome) private var phoneLandscapeChrome
    @Environment(\.appMainTitleHidden) private var mainTitleHidden
    private var drawsTitle: Bool { tabRoot && phoneLayout.isEnabled && !phoneLandscapeChrome }

    @ViewBuilder
    private func rootScrollEdge(_ content: Content) -> some View {
        if #available(iOS 26.0, *), drawsTitle, UIDevice.current.userInterfaceIdiom == .phone {
            // Keep the system blur, but use a feathered lower edge rather
            // than the nearly opaque hard style with its straight boundary.
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
    #endif
    #if os(macOS)
    @ObservedObject private var player = PlayerChromeState.shared
    #endif
    @Environment(\.compactWindowLayout) private var compactWindowLayout

    func body(content: Content) -> some View {
        #if os(iOS)
        let _ = appLocale
        let localizedTitle = tabRoot ? HapticL10n.raw(title,locale:appLocale) : title
        return rootScrollEdge(content)
            // Still named for pushed pages' back buttons.
            .navigationTitle(localizedTitle)
            .navigationBarTitleDisplayMode(drawsTitle ? .inline : .large)
            .environment(\.appTabRootTitle, drawsTitle ? localizedTitle : nil)
            .toolbar {
                if drawsTitle {
                    ToolbarItem(placement: .principal) {
                        Text(localizedTitle)
                            .font(.headline)
                            .opacity(mainTitleHidden ? 1 : 0)
                            .animation(.easeInOut(duration: 0.2), value: mainTitleHidden)
                            .accessibilityHidden(!mainTitleHidden)
                    }
                }
            }
            // While the title shows under the bar, the bar draws nothing over
            // it, like UIKit's large-title scroll edge; one API for every release.
            .toolbarBackground(drawsTitle && !mainTitleHidden ? .hidden : .automatic,
                               for: .navigationBar)
        #else
        content
            .navigationTitle(compactWindowLayout ? "" : title)
            .toolbar {
                // AppKit's editor-style title moves leading when actions appear.
                // Use the standard principal item for every compact root tab.
                if compactWindowLayout && !player.showNowPlaying {
                    ToolbarItem(placement: .principal) {
                        Text(title)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            #endif
    }
}

private struct AppNavigationBarBackground: ViewModifier {
    @State private var mainTitleHidden: Bool?
    @State private var pageBackground: Color?
    var phoneLayout = PhonePageLayout()
    @Environment(\.phoneLandscapeChrome) private var phoneLandscapeChrome
    #if os(macOS)
    @ObservedObject private var player = PlayerChromeState.shared
    #endif
    func body(content: Content) -> some View {
        titleTracking(content)
            #if os(iOS)
            .toolbarRole(.navigationStack)
            .toolbar(phoneLayout.isEnabled && !phoneLandscapeChrome ? .visible : .hidden, for: .navigationBar)
            .modifier(PhoneNavigationGlass(backgroundColor: pageBackground))
            #else
            // MainWindowConfigurator controls NSToolbar visibility. Hiding the
            // SwiftUI window toolbar also removes the native window buttons
            // from a hidden-titlebar window on current macOS releases.
            .toolbar {
                if phoneLayout.isEnabled && player.showNowPlaying {
                    ToolbarItem(placement: .principal) {
                        Color.clear
                            .frame(width: 1, height: 1)
                            .accessibilityHidden(true)
                    }
                }
            }
            #endif
            .onPreferenceChange(AppPageBackgroundKey.self) { pageBackground = $0 }
    }

    private func titleTracking(_ content: Content) -> some View {
        content
            .environment(\.appMainTitleHidden, mainTitleHidden ?? false)
            .backgroundPreferenceValue(AppMainTitleBoundsKey.self) { anchor in
                GeometryReader { viewport in
                    Color.clear.preference(key: AppMainTitleHiddenKey.self,
                        value: anchor.map { viewport[$0].maxY <= viewport.safeAreaInsets.top })
                }
            }
            .backgroundPreferenceValue(AppTabRootTitleBoundsKey.self) { anchor in
                GeometryReader { viewport in
                    Color.clear.preference(key: AppMainTitleHiddenKey.self,
                        value: anchor.map { viewport[$0].maxY <= 0 })
                }
            }
            .onPreferenceChange(AppMainTitleHiddenKey.self) { mainTitleHidden = $0 }
            // A retained parent page must not consume a pushed page's title.
            .transformPreference(AppMainTitleBoundsKey.self) { $0 = nil }
            .transformPreference(AppTabRootTitleBoundsKey.self) { $0 = nil }
            .transformPreference(AppMainTitleHiddenKey.self) { $0 = nil }
    }
}

#if os(iOS)
/// Decorate the system bar on older releases; UIKit still owns layout,
/// titles, buttons, scroll-edge transitions and the back gesture.
private struct PhoneNavigationGlass: ViewModifier {
    let backgroundColor: Color?
    var phoneLayout = PhonePageLayout()
    @ViewBuilder
    func body(content: Content) -> some View {
        if phoneLayout.isEnabled {
            if #available(iOS 26.0, *) { content }
            else { content.background(LegacyPhoneNavigationGlass(backgroundColor: backgroundColor)) }
        } else { content }
    }
}

/// Style the existing navigation bar, including its status-bar extension, so
/// large titles and pushed pages keep UIKit's sizing and back gestures.
private struct LegacyPhoneNavigationGlass: UIViewControllerRepresentable {
    let backgroundColor: Color?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeUIViewController(context: Context) -> NavigationGlassController {
        NavigationGlassController()
    }

    func updateUIViewController(_ controller: NavigationGlassController, context: Context) {
        controller.pageBackground = backgroundColor.map { UIColor($0) }
        controller.dark = colorScheme == .dark
        controller.reduceTransparency = reduceTransparency
        controller.applyAppearance()
    }
}

private final class NavigationGlassController: UIViewController {
    var pageBackground: UIColor?
    var dark = false
    var reduceTransparency = false

    override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyAppearance()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyAppearance()
    }

    func applyAppearance() {
        // Updates can arrive while a retained tab is off screen. Its next
        // appearance will apply its own environment without recoloring another tab.
        guard isViewLoaded, view.window != nil,
              let bar = navigationController?.navigationBar else { return }
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        if reduceTransparency {
            appearance.backgroundColor = pageBackground ?? .systemBackground
        } else {
            appearance.backgroundEffect = UIBlurEffect(style: dark
                ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
            appearance.backgroundColor = (dark ? UIColor.black : .white)
                .withAlphaComponent(GlassSurfaceStyle.faceOpacity(dark: dark))
            appearance.backgroundImage = faceHighlight()
            appearance.shadowColor = UIColor.white.withAlphaComponent(
                GlassSurfaceStyle.highlightOpacity(dark: dark) * 0.35)
        }
        bar.standardAppearance = appearance
        // At the scroll edge, match the page without a material tint or seam.
        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithOpaqueBackground()
        scrollEdge.backgroundColor = pageBackground ?? .systemBackground
        scrollEdge.shadowColor = .clear
        bar.scrollEdgeAppearance = scrollEdge
        bar.compactAppearance = appearance
        bar.compactScrollEdgeAppearance = scrollEdge
    }

    private func faceHighlight() -> UIImage {
        let size = CGSize(width: 2, height: 128)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let colors = [UIColor.white.withAlphaComponent(dark ? 0.07 : 0.18).cgColor,
                          UIColor.white.withAlphaComponent(0.01).cgColor,
                          UIColor.black.withAlphaComponent(dark ? 0.06 : 0.02).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors as CFArray, locations: [0, 0.5, 1]) {
                renderer.cgContext.drawLinearGradient(gradient, start: .zero,
                    end: CGPoint(x: 0, y: size.height), options: [])
            }
        }.resizableImage(withCapInsets: .zero, resizingMode: .stretch)
    }
}

#endif
