import SwiftUI
#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif

/// One signed-in platform's account as the library header shows it.
struct LibraryAccountEntry: Identifiable, Equatable {
    let provider: MusicProvider
    let nickname: String
    let avatarURL: String?
    var id: MusicProvider { provider }
}

extension LibraryAccountEntry {
    /// Every signed-in, enabled account, in the user's platform order.
    @MainActor static var enabled: [LibraryAccountEntry] {
        let mode = AggregateMode.shared, account = AccountStore.shared
        return mode.providers.compactMap { provider in
            if provider == account.provider, let profile = account.profile {
                return LibraryAccountEntry(provider: provider, nickname: profile.nickname, avatarURL: profile.avatarUrl)
            }
            guard let item = mode.account(of: provider) else { return nil }
            return LibraryAccountEntry(provider: provider, nickname: item.nickname, avatarURL: item.avatarURL)
        }
    }
}

/// The signed-in platforms and accounts at the top of the library: the avatars on
/// the left, the shown platform's mark and user name on the right, then four
/// round shortcuts.
struct LibraryAccountHeader<More: View>: View {
    typealias Entry = LibraryAccountEntry

    let entries: [Entry]
    /// The platform offered for sign-in when no account is in use.
    let loginProvider: MusicProvider
    let hasCloud: Bool
    let onLogin: () -> Void
    let onCloud: () -> Void
    let onRecents: () -> Void
    let onDownloads: () -> Void
    var animatesShortcuts = false
    var shortcutGroupPulse: Date?
    @ViewBuilder var more: () -> More

    @State private var shortcutPulses: [String: Date] = [:]
    @State private var selection: MusicProvider?

    /// The avatar's side, which is also the right column's height: the platform
    /// line sits on the avatar's top edge and the shortcuts on its bottom edge.
    static var height: CGFloat { 100 }

    private var current: Entry? {
        entries.first { $0.provider == selection } ?? entries.first
    }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.component) {
            LibraryAvatarFlow(entries: entries, current: current?.provider, side: Self.height) { selection = $0 }
                .appPageElementMotion(.detail)
            VStack(alignment: .leading, spacing: 0) {
                platformLine
                    .appPageElementMotion(.detail)
                Spacer(minLength: 2)
                nameLine
                    .appPageElementMotion(.section)
                Spacer(minLength: 2)
                shortcuts
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: Self.height)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: current?.provider)
    }

    private var platformLine: some View {
        let provider = current?.provider ?? loginProvider
        return HStack(spacing: 6) {
            PlatformMark(provider: provider, size: 16)
            Text(provider.name)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
        }
        .frame(height: 16)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var nameLine: some View {
        if let current {
            Text(current.nickname)
                .font(.system(size: 22, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.tail)
                .id(current.provider)
                .transition(.opacity)
        } else {
            Button(action: onLogin) {
                Text("登录\(loginProvider.name)")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .buttonStyle(.plain).appPageControlMotion()
        }
    }

    private var shortcuts: some View {
        // Equal gaps between the circles, so the row fills the column's width.
        HStack(spacing: 0) {
            // These push a page: static glass with a press scale, since interactive
            // glass keeps animating its touch response under the push on iOS 26.
            Button { markShortcut("icloud"); onCloud() } label: { shortcut("icloud") }
                .buttonStyle(.pressable)
                .disabled(!hasCloud)
                .opacity(hasCloud ? 1 : 0.4)
                .accessibilityLabel("云盘")
                .accessibilityIdentifier("profileCloud")
            Spacer(minLength: 8)
            Button { markShortcut("clock"); onRecents() } label: { shortcut("clock") }
                .buttonStyle(.pressable)
                .accessibilityLabel("最近")
            Spacer(minLength: 8)
            Button { markShortcut("arrow.down"); onDownloads() } label: { shortcut("arrow.down") }
                .buttonStyle(.pressable)
                .accessibilityLabel("下载")
            Spacer(minLength: 8)
            moreShortcut
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    @ViewBuilder private var moreShortcut: some View {
        #if os(iOS)
        if animatesShortcuts {
            // SwiftUI's native Menu may snapshot its label for its UIKit
            // interaction. Keep the animated glass and vector glyph mounted
            // as a live sibling, exactly like the other three shortcuts.
            ZStack {
                shortcut("ellipsis")
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Menu { more() } label: {
                    Color.clear
                        .frame(width:48,height:48)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多操作")
            }
            .frame(width:48,height:48)
            .background {
                LibraryMenuPulseWitness(enabled:animatesShortcuts) {
                    markShortcut("ellipsis")
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        } else {
            Menu { more() } label: { shortcut("ellipsis",interactive:true) }
                .accessibilityLabel("更多操作")
        }
        #else
        Menu { more() } label: { shortcut("ellipsis",interactive:true) }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("更多操作")
        #endif
    }

    private func markShortcut(_ icon: String) {
        if animatesShortcuts { shortcutPulses[icon] = Date() }
    }

    private func shortcut(_ icon: String, interactive: Bool = false) -> some View {
        let pulse = [shortcutGroupPulse, shortcutPulses[icon]].compactMap { $0 }.max()
        return LibraryShortcutCircle(icon: icon, interactive: interactive,
                                     animates: animatesShortcuts, pulse: pulse,
                                     synchronized: pulse != nil && pulse == shortcutGroupPulse)
    }
}

#if os(iOS)
/// A passive touch-down witness for the system menu. It deliberately never
/// recognizes a gesture, cancels touches, or performs a menu action. The
/// real Menu remains the sole owner of opening and item selection.
struct LibraryMenuPulseWitness: UIViewRepresentable {
    let enabled:Bool
    let onPulse:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    func makeUIView(context:Context)->LibraryMenuPulseAnchor { .init() }
    func updateUIView(_ view:LibraryMenuPulseAnchor,context:Context) {
        view.enabled=enabled && !reduceMotion && scenePhase == .active
        view.onPulse=onPulse
    }
    static func dismantleUIView(_ view:LibraryMenuPulseAnchor,coordinator:()) { view.detach() }
}

@MainActor
final class LibraryMenuPulseAnchor:UIView,UIGestureRecognizerDelegate {
    var enabled=false
    var onPulse:(()->Void)?
    private weak var installedWindow:UIWindow?
    private lazy var witness:LibraryMenuPassivePress = {
        let g=LibraryMenuPassivePress(target:nil,action:nil)
        g.cancelsTouchesInView=false
        g.delaysTouchesBegan=false;g.delaysTouchesEnded=false
        g.delegate=self
        g.onPress={ [weak self] in
            guard let self,self.enabled else {return}
            self.onPulse?()
        }
        return g
    }()
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
    }
    required init?(coder:NSCoder) {nil}
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if installedWindow !== window {
            detach()
            if let window {
                installedWindow=window
                window.addGestureRecognizer(witness)
            }
        }
    }
    func detach() {
        installedWindow?.removeGestureRecognizer(witness)
        installedWindow=nil
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch)->Bool {
        guard enabled,let window,window === installedWindow,
              touch.type == .direct || touch.type == .indirectPointer,
              bounds.width>0,bounds.height>0,bounds.contains(touch.location(in:self)) else {return false}
        // Ignore retained hidden tab views or hidden/covered presentation surfaces.
        var ancestor:UIView?=self
        while let view=ancestor {
            if view.isHidden || view.alpha<0.01 {return false}
            if view === window {break}
            ancestor=view.superview
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer)->Bool { true }
}

@MainActor
private final class LibraryMenuPassivePress:UIGestureRecognizer {
    var onPress:(()->Void)?
    private var reported=false
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard !reported else {return}
        reported=true
        onPress?()
        // No .began/.recognized state: this observer never claims touch.
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) { state = .failed }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) { state = .failed }
    override func reset() { reported=false;super.reset() }
}

/// Render-only glass base bounce. The button's original fixed layout and
/// hit target remain outside this transform. No TimelineView or display link.
@available(iOS 17, *)
struct LibraryGlassBasePulse: ViewModifier {
    let pulse: Date?
    let duration: Double
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var run: AppPageRenderRun?
    private var active: Bool { enabled && !reduceMotion && phase == .active }

    // Every glass base uses identical normalized scale stops. Reuse one
    // curve for the gear and four shortcuts rather than rebuilding a
    // generic native keyframe timeline independently on every button cue.
    private static let normalizedTrajectory:AppPageRenderRun.Trajectory = {
        let timeline=KeyframeTimeline(initialValue:AppPageElementPose()) {
            KeyframeTrack(\.scale) {
                CubicKeyframe(0.92,duration:0.20,endVelocity:0)
                CubicKeyframe(1.055,duration:0.27,startVelocity:0,endVelocity:0)
                CubicKeyframe(0.99,duration:0.24,startVelocity:0,endVelocity:0)
                CubicKeyframe(1.0,duration:0.29,startVelocity:0,endVelocity:0)
            }
        }
        return .compiled(duration:1,breakpoints:[0,0.20,0.47,0.71,1],
                         sample:{timeline.value(progress:$0)})
    }()

    func body(content: Content) -> some View {
        content.modifier(AppPageAffineEffect(progress:run?.target ?? 0,run:run,
                         leading:false,rotates:false,enabled:active).ignoredByLayout())
            .onAppear { start(pulse) }
            .onChange(of:pulse) { start($0) }
            .onChange(of:active) { if !$0 { run=nil } }
    }
    private func start(_ date:Date?) {
        guard active,let date,run.map({ date > $0.date }) ?? true,
              Date().timeIntervalSince(date)<0.32 else {return}
        let now=ProcessInfo.processInfo.systemUptime
        let remaining=duration == AppTabMotionTiming.duration
            ? max(0.001,duration-max(0,Date().timeIntervalSince(date))) : duration
        let next=AppPageRenderRun.next(date:date,previous:run,now:now) { _ in
            .init(duration:remaining,value:Self.normalizedTrajectory.value)
        }
        withAnimation(.linear(duration:next.duration)) {run=next}
    }
}

extension View {
    @ViewBuilder func libraryGlassBasePulse(_ pulse:Date?,duration:Double,enabled:Bool=true)->some View {
        if #available(iOS 17,*) { modifier(LibraryGlassBasePulse(pulse:pulse,duration:duration,enabled:enabled)) }
        else { self }
    }
}
#endif

/// One round icon-only shortcut.
private struct LibraryShortcutCircle: View {
    let icon: String
    /// Only the menu keeps the glass's own touch response; it opens in place.
    var interactive = false
    var animates = false
    var pulse: Date?
    var synchronized = false
    private let side: CGFloat = 48

    @ViewBuilder private var glyph: some View {
        #if os(iOS)
        if animates, let kind = NativeLibraryGlyphKind(rawValue: icon) {
            LibraryNativeShortcutGlyph(kind: kind, pulse: pulse, strokeWeight: 1.22,synchronized:synchronized)
                .frame(width: 36, height: 36).accessibilityHidden(true)
        } else {
            Image(systemName: icon).font(.system(size: 20, weight: .semibold))
        }
        #else
        Image(systemName: icon).font(.system(size: 20, weight: .semibold))
        #endif
    }

    @ViewBuilder var body: some View {
        #if os(iOS)
        if animates {
            ZStack {
                Color.clear.frame(width:side,height:side)
                    .compatGlass(interactive:interactive,in:Circle())
                    .libraryGlassBasePulse(pulse,duration:synchronized ? AppTabMotionTiming.duration : LibraryShortcutMotion.duration)
                glyph
            }
            .frame(width:side,height:side)
            .contentShape(Circle())
        } else {
            glyph.frame(width:side,height:side)
                .compatGlass(interactive:interactive,in:Circle()).contentShape(Circle())
        }
        #else
        glyph.frame(width:side,height:side)
            .compatGlass(in:Circle()).contentShape(Rectangle())
        #endif
    }
}

/// The signed-in accounts' avatars as an overlapping stack. The shown account sits in
/// front; a tap or a horizontal swipe brings the next one forward.
private struct LibraryAvatarFlow: View {
    typealias Entry = LibraryAccountEntry

    let entries: [Entry]
    let current: MusicProvider?
    let side: CGFloat
    let select: (MusicProvider) -> Void

    private let step: CGFloat = 14
    private let maxBehind = 2

    private var index: Int { entries.firstIndex { $0.provider == current } ?? 0 }

    var body: some View {
        let behind = min(entries.count - 1, maxBehind)
        ZStack(alignment: .leading) {
            if entries.isEmpty {
                placeholder
                    .frame(width: side, height: side)
                    .clipShape(Circle())
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                let depth = (offset - index + entries.count) % entries.count
                if depth <= behind {
                    avatar(entry)
                        .frame(width: side, height: side)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(.background, lineWidth: depth == 0 ? 0 : 2))
                        .scaleEffect(1 - CGFloat(depth) * 0.12, anchor: .trailing)
                        .offset(x: CGFloat(depth) * step)
                        .opacity(depth == 0 ? 1 : 0.75 - Double(depth) * 0.15)
                        .zIndex(Double(entries.count - depth))
                }
            }
        }
        .frame(width: side + CGFloat(max(behind, 0)) * step, height: side, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { advance(by: 1) }
        .gesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    advance(by: value.translation.width < 0 ? 1 : -1)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entries.isEmpty ? HapticL10n.string( "未登录") : entries[index].nickname)
        .accessibilityValue(entries.isEmpty ? "" : entries[index].provider.name)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: advance(by: 1)
            case .decrement: advance(by: -1)
            @unknown default: break
            }
        }
    }

    private func advance(by delta: Int) {
        guard entries.count > 1 else { return }
        select(entries[(index + delta + entries.count) % entries.count].provider)
    }

    @ViewBuilder
    private func avatar(_ entry: Entry) -> some View {
        CachedAsyncImage(url: entry.avatarURL.flatMap(URL.init(string:)), animated: false) { placeholder }
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Image(systemName: "person.fill")
                .font(.system(size: side * 0.4))
                .foregroundStyle(.secondary)
        }
    }
}
