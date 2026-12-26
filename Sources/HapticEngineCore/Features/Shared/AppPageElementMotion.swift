import SwiftUI
import Combine

/// One scene-level invalidation timestamp, deliberately not observable.
/// A system overlay/background change must not mutate @State in dozens
/// of retained leaf animations just to reject an old cue.
@MainActor
final class AppPageMotionLifecycleGate {
    static let shared=AppPageMotionLifecycleGate()
    private var blockedThrough:Date?
    func block(at date:Date) {
        if blockedThrough.map({date>$0}) ?? true {blockedThrough=date}
    }
    func accepts(_ date:Date)->Bool {blockedThrough.map{date>$0} ?? true}
}

/// The bottom tab's approved physical curve defines the shared deadline.
/// Convert each element's stagger into a remaining animation rather than
/// adding its full original duration after the delay.
enum AppTabMotionTiming {
    static let duration: Double = 0.77
    struct Window: Equatable {
        let delay: Double
        let remaining: Double
    }
    // Page leaves may arrive in separate lazy-layout passes. Never use
    // the leftover deadline to squeeze their full-amplitude rebound.
    // Allocate stagger out of spare time instead. If a visible leaf
    // arrives unusually late, smoothness takes priority over the deadline.
    static let minimumElementMotion: Double = 0.60

    /// Two text lines start together, reach the dip/rebound at slightly
    /// different phases, and share the same ending. Never squeeze the
    /// second line into a shorter than normal remaining rebound.
    static let rowTextPhaseSpacing: Double = 0.042
    static func textPairWindows(_ primary: Window) -> (Window, Window) {
        // The original curve allocates 0.285 of its 0.575 motion units
        // before its positive peak. Retiming both sides of the peak means
        // a larger lead-in delta is needed to produce a 42 ms peak spacing.
        let secondaryDelay = min(primary.remaining - 0.20,
                                 primary.delay + rowTextPhaseSpacing * 0.575 / (0.575 - 0.285))
        // Both lines begin on the same cue and share its remaining deadline.
        return (primary, .init(delay: secondaryDelay, remaining: primary.remaining))
    }

    static func elementWindow(age: Double, nominalDelay: Double) -> Window? {
        guard age.isFinite, age >= 0, age < 0.32, nominalDelay.isFinite else { return nil }
        let remaining = duration - age
        let spare = max(0, remaining - minimumElementMotion)
        let spread = 0.165 * (1 - exp(-max(0, nominalDelay) / 0.38))
        // Smoothly compact gaps, never clip several leaves to an identical
        // maximum delay. Preserve a small spatial offset on late mounts.
        let gapFactor = max(0.18, min(1, spare / (duration - minimumElementMotion)))
        let lag = 0.004 + spread * gapFactor
        return .init(delay: min(lag, remaining - 0.20), remaining: remaining)
    }

    static func window(age: Double, nominalDelay: Double) -> Window? {
        guard age.isFinite, age >= 0, age < 0.32 else { return nil }
        let remaining = duration - age
        // Compress only the gaps; a late element still has time to rebound.
        let onset = min(0.34, max(0, nominalDelay) * 0.72)
        // Scale the stagger with the remaining window rather than clipping
        // early items to the same zero delay on a briefly busy main thread.
        let lag = onset * remaining / duration
        let titleRemaining = remaining
        return .init(delay: min(titleRemaining - 0.25, max(0.004, lag)), remaining: titleRemaining)
    }
}

enum AppPageElementKind: Sendable {
    case featured, card, row, rowArtwork, rowText, section, detail, button

    var dip: Double {
        switch self {
        case .featured: return 0.965
        case .card: return 0.955
        case .row, .rowText, .rowArtwork: return 0.97
        case .section: return 0.95
        case .detail: return 0.97
        case .button: return 0.96
        }
    }
    var peak: Double {
        switch self {
        case .featured: return 1.026
        case .card: return 1.035
        case .row, .rowText, .rowArtwork: return 1.035
        case .section: return 1.07
        case .detail: return 1.045
        case .button: return 1.04
        }
    }
    var down: Double {
        switch self {
        case .featured: return 5.6
        case .card: return 4.5
        case .row, .rowText: return 3.2
        case .rowArtwork: return 1.5
        case .section, .detail, .button: return 3.6
        }
    }
    var up: Double {
        switch self {
        case .featured: return -3.4
        case .card: return -2.9
        case .row, .rowText: return -2.5
        case .rowArtwork: return -1.1
        case .section, .detail, .button: return -2.8
        }
    }

    /// Screen position is sampled once at the entry cue, never on the animation
    /// frame clock. Columns get their own lag, as do items down a song list.
    func delay(frame: CGRect, viewport: CGRect) -> Double {
        let x = Double(min(1, max(0, (frame.minX - viewport.minX) / max(1, viewport.width))))
        let y = Double(max(0, frame.minY - viewport.minY - 70))
        switch self {
        case .featured: return 0.085 + x * 0.145 + min(0.15, max(0, y - 95) * 0.00030)
        case .card: return 0.06 + min(0.44, y * 0.00062) + x * 0.11
        case .section: return 0.025 + min(0.44, y * 0.00042) + x * 0.04
        case .row: return 0.055 + min(0.48, y * 0.00058) + x * 0.075
        case .rowArtwork: return 0.035 + min(0.40, y * 0.00052) + x * 0.055
        case .rowText: return 0.16 + min(0.40, y * 0.00052) + x * 0.055
        case .detail: return 0.045 + min(0.42, y * 0.00062) + x * 0.065
        case .button: return 0.04 + min(0.42, y * 0.00062) + x * 0.11
        }
    }
}

struct AppPageElementCue: Equatable, Sendable {
    enum Scope: Hashable, Sendable {
        case all, root, destination(Int)
        func matches(_ key: Int?) -> Bool {
            switch self {
            case .all: return true
            case .root: return key == nil
            case .destination(let expected): return key == expected
            }
        }
    }
    let date: Date
    let entering: Bool
    var songTap = false
    var viewport: CGRect = .zero
    var scope: Scope = .all
    // A submitted visual batch has one admission time, not one timestamp
    // and an independent SwiftUI transaction per mounted element.
    var batchAge:Double? = nil
    var batchUptime:Double? = nil
}

// Replays only belong to leaves visible when a new event reaches them.
// A newly mounted/scrolling leaf must not replay the previous tap.
enum AppPageElementAdmission {
    static func accepts(entering: Bool, priorDate: Date?, date: Date,
                        priorVisible: Bool, visible: Bool) -> Bool {
        guard visible else { return false }
        if entering { return true }
        guard priorDate != date else { return false }
        return priorDate == nil || priorVisible
    }
}

/// Titles on a committed navigation scope must join the same batch as
/// covers and controls, instead of starting a separate transaction in
/// their own onAppear/onChange callbacks. Standalone .all sheets retain
/// their isolated local path.
enum AppPageTitleEntryRouting {
    static func scopedCue(date:Date,entry:AppPageElementCue?,destination:Int?,
                          onOwnEntry:Bool)->AppPageElementCue? {
        guard let entry,entry.date == date,entry.scope != .all,
              entry.scope.matches(destination),
              onOwnEntry || entry.scope == .root else {return nil}
        return entry
    }
}

// Visual-only action supplied by the owning window. No notification,
// playback observation or gesture recognizer can replay this action.
private struct AppSongRowTapKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

/// A stable, per-page, visual-only event channel. A song tap does not
/// replace the entire NavigationStack environment or rebuild its root.
final class AppPageSongMotionChannel {
    private typealias Event = AppPageElementCue
    private let all = PassthroughSubject<Event,Never>()
    private final class Route {
        let subject = PassthroughSubject<Event,Never>()
        let events:AnyPublisher<Event,Never>
        init(all:PassthroughSubject<Event,Never>) {
            events=subject.merge(with:all).eraseToAnyPublisher()
        }
    }
    private var routes:[AppPageElementCue.Scope:Route]=[:]
    private var pending:Event?
    private var scheduled=false
    private var lastDeliveredDate:Date?
    private var lastDeliveredScope:AppPageElementCue.Scope?

    func alreadyDelivered(_ cue:AppPageElementCue)->Bool {
        lastDeliveredDate == cue.date && lastDeliveredScope == cue.scope
    }

    // Route first, so retained roots and pushed pages do not wake up to
    // reject each other's taps. No new model or NavigationStack observation.
    func events(for destination:Int?)->AnyPublisher<AppPageElementCue,Never> {
        let scope=destination.map{AppPageElementCue.Scope.destination($0)} ?? .root
        if let route=routes[scope] {return route.events}
        let route=Route(all:all)
        routes[scope]=route
        return route.events
    }

    func send(_ cue:AppPageElementCue) {
        // No sleep, no debounce of real actions. Submit the visual group
        // after the current input handler, before the next render pass.
        // Multiple cues before that pass have one newest visible pose.
        // A retained page can mount after a newer user cue has been
        // committed. Admit same-date entry replays for late visible leaves,
        // but never send an older cue back through the active page.
        guard !alreadyDelivered(cue), lastDeliveredDate.map({cue.date >= $0}) ?? true else{return}
        if pending.map({cue.date >= $0.date}) ?? true {pending=cue}
        guard !scheduled else{return}
        scheduled=true
        DispatchQueue.main.async { [weak self] in self?.deliver() }
    }
    private func deliver() {
        scheduled=false
        guard var cue=pending else{return}
        pending=nil
        let age=max(0,Date().timeIntervalSince(cue.date))
        guard age<0.32,lastDeliveredDate.map({cue.date >= $0}) ?? true else{return}
        guard !alreadyDelivered(cue) else{return}
        lastDeliveredDate=cue.date
        lastDeliveredScope=cue.scope
        cue.batchAge=age
        cue.batchUptime=ProcessInfo.processInfo.systemUptime
        // SwiftUI's own animation transaction owns the whole visible
        // group. The original authored transforms and deadline remain.
        withAnimation(.linear(duration:AppTabMotionTiming.duration-age)) {
            if cue.scope == .all {all.send(cue)}
            else {routes[cue.scope]?.subject.send(cue)}
        }
    }
    static let empty = Empty<AppPageElementCue, Never>().eraseToAnyPublisher()
}

/// A visual-only signal owned by the chrome leaf. CurrentValueSubject
/// keeps the last stamp for a native accessory that briefly remounts.
/// The owning window does not observe it or rebuild its NavigationStacks.
final class AppChromePulseChannel {
    private let subject=CurrentValueSubject<Date?,Never>(nil)
    let events:AnyPublisher<Date?,Never>
    init(){events=subject.eraseToAnyPublisher()}
    func send(_ date:Date) {
        guard subject.value.map({date>$0}) ?? true else{return}
        subject.send(date)
    }
    static let empty=Empty<Date?,Never>().eraseToAnyPublisher()
}

private struct AppPageSongMotionChannelKey: EnvironmentKey {
    static let defaultValue: AppPageSongMotionChannel? = nil
}

private struct AppPageElementCueKey: EnvironmentKey {
    static let defaultValue: AppPageElementCue? = nil
}

private struct AppPageNewControlMotionKey: EnvironmentKey {
    static let defaultValue = true
}

private struct AppPageSettingsRowsStaticKey:EnvironmentKey {
    static let defaultValue=false
}

private struct AppPageRootOwnsCueKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var appSongRowTap: () -> Void {
        get { self[AppSongRowTapKey.self] }
        set { self[AppSongRowTapKey.self] = newValue }
    }
    var appPageSongMotionChannel: AppPageSongMotionChannel? {
        get { self[AppPageSongMotionChannelKey.self] }
        set { self[AppPageSongMotionChannelKey.self] = newValue }
    }
    var appPageElementCue: AppPageElementCue? {
        get { self[AppPageElementCueKey.self] }
        set { self[AppPageElementCueKey.self] = newValue }
    }
    var appPageNewControlMotionEnabled:Bool {
        get { self[AppPageNewControlMotionKey.self] }
        set { self[AppPageNewControlMotionKey.self]=newValue }
    }
    var appPageSettingsRowsStatic:Bool {
        get {self[AppPageSettingsRowsStaticKey.self]}
        set {self[AppPageSettingsRowsStaticKey.self]=newValue}
    }
    var appPageRootOwnsCue: Bool {
        get { self[AppPageRootOwnsCueKey.self] }
        set { self[AppPageRootOwnsCueKey.self] = newValue }
    }
}

@available(iOS 17, macOS 14, *)
struct AppPageElementRun: Equatable, Sendable {
    let date: Date
    let delay: Double
    var remaining: Double = AppTabMotionTiming.duration
    let entering: Bool

    /// Native curve segments, normalized by the exact existing duration.
    /// Shared by cards, covers, headings, individual rows and text pairs.
    var normalizedBreakpoints: [Double] {
        let d=min(remaining-0.20,max(0.004,delay))
        let speed=(remaining-d)/0.575
        return [0,0.045,0.115*speed+d,0.285*speed+d,0.435*speed+d,remaining].map { $0/remaining }
    }
}

@available(iOS 17, macOS 14, *)
struct AppPageElementPose {
    var scale: Double = 1
    var y: Double = 0
    var alpha: Double = 1
    var angle: Double = 0

    @KeyframesBuilder<AppPageElementPose>
    static func tracks(kind: AppPageElementKind, run: AppPageElementRun,
                       from current: AppPageElementPose = .init()) -> some Keyframes<AppPageElementPose> {
        let d = min(run.remaining - 0.20, max(0.004, run.delay))
        let speed = (run.remaining - d) / 0.575
        KeyframeTrack(\.scale) {
            CubicKeyframe(current.scale + (kind.dip - current.scale) * 0.22, duration: 0.045,
                          endVelocity: (kind.dip - current.scale) * 0.22 / 0.045)
            CubicKeyframe(kind.dip, duration: 0.115 * speed + d - 0.045,
                          startVelocity: (kind.dip - current.scale) * 0.22 / 0.045, endVelocity: 0)
            CubicKeyframe(kind.peak, duration: 0.17 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(0.994, duration: 0.15 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(1.0, duration: 0.14 * speed, startVelocity: 0, endVelocity: 0)
        }
        KeyframeTrack(\.y) {
            CubicKeyframe(current.y + (kind.down - current.y) * 0.22, duration: 0.045,
                          endVelocity: (kind.down - current.y) * 0.22 / 0.045)
            CubicKeyframe(kind.down, duration: 0.115 * speed + d - 0.045,
                          startVelocity: (kind.down - current.y) * 0.22 / 0.045, endVelocity: 0)
            CubicKeyframe(kind.up, duration: 0.17 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(0.8, duration: 0.15 * speed, startVelocity: 0, endVelocity: 0)
            CubicKeyframe(0.0, duration: 0.14 * speed, startVelocity: 0, endVelocity: 0)
        }

        let tilt: Double = kind == .rowArtwork ? 1 : 0
        KeyframeTrack(\.angle) {
                CubicKeyframe(current.angle + (-4.0 * tilt - current.angle) * 0.20, duration: 0.045,
                              endVelocity: (-4.0 * tilt - current.angle) * 0.20 / 0.045)
                CubicKeyframe(-4.0 * tilt, duration: 0.115 * speed + d - 0.045,
                              startVelocity: (-4.0 * tilt - current.angle) * 0.20 / 0.045, endVelocity: 0)
                CubicKeyframe(2.8 * tilt, duration: 0.17 * speed, startVelocity: 0, endVelocity: 0)
                CubicKeyframe(-0.9 * tilt, duration: 0.15 * speed, startVelocity: 0, endVelocity: 0)
                CubicKeyframe(0.0, duration: 0.14 * speed, startVelocity: 0, endVelocity: 0)
            }

    }
}

/// Each native CubicKeyframe segment is a cubic polynomial in elapsed
/// time. Compile four exact control values from the already approved
/// KeyframeTimeline at admission, then evaluate only inexpensive fixed
/// coefficients on display updates. No per-frame timeline builder, search
/// through generic SwiftUI keyframes, image work, or new display scheduler.
@available(iOS 17, macOS 14, *)
struct AppPageCompiledCurve {
    struct Polynomial {
        let a,b,c,d: Double
        init(_ v0:Double,_ v1:Double,_ v2:Double,_ v3:Double) {
            let x=v1-v0,y=v2-2*v1+v0,z=v3-3*v2+3*v1-v0
            a=4.5*z;b=4.5*y-4.5*z;c=3*x-1.5*y+z;d=v0
        }
        init(start:Double,end:Double,startVelocity:Double,endVelocity:Double,duration:Double) {
            let m0=startVelocity*duration,m1=endVelocity*duration,delta=end-start
            a=m0+m1-2*delta;b=3*delta-2*m0-m1;c=m0;d=start
        }
        @inline(__always) func value(_ t:Double)->Double { ((a*t+b)*t+c)*t+d }
    }
    struct Segment {
        let lo,hi:Double
        let invSpan:Double
        let scale,y,angle,alpha:Polynomial
        init(lo:Double,hi:Double,sample:(Double)->AppPageElementPose) {
            self.lo=lo;self.hi=hi;invSpan=1/(hi-lo)
            let p0=sample(lo),p1=sample(lo+(hi-lo)/3),
                p2=sample(lo+(hi-lo)*2/3),p3=sample(hi)
            scale=Polynomial(p0.scale,p1.scale,p2.scale,p3.scale)
            y=Polynomial(p0.y,p1.y,p2.y,p3.y)
            angle=Polynomial(p0.angle,p1.angle,p2.angle,p3.angle)
            alpha=Polynomial(p0.alpha,p1.alpha,p2.alpha,p3.alpha)
        }
        init(lo:Double,hi:Double,duration:Double,from:AppPageElementPose,to:AppPageElementPose,
             startVelocity:AppPageElementPose,endVelocity:AppPageElementPose) {
            self.lo=lo;self.hi=hi;invSpan=1/(hi-lo)
            func polynomial(_ a:Double,_ b:Double,_ va:Double,_ vb:Double)->Polynomial {
                .init(start:a,end:b,startVelocity:va,endVelocity:vb,duration:duration)
            }
            scale=polynomial(from.scale,to.scale,startVelocity.scale,endVelocity.scale)
            y=polynomial(from.y,to.y,startVelocity.y,endVelocity.y)
            angle=polynomial(from.angle,to.angle,startVelocity.angle,endVelocity.angle)
            alpha=polynomial(from.alpha,to.alpha,0,0)
        }
        @inline(__always) func value(_ t:Double)->AppPageElementPose {
            let u=min(1,max(0,(t-lo)*invSpan))
            return .init(scale:scale.value(u),y:y.value(u),alpha:alpha.value(u),angle:angle.value(u))
        }
    }
    let segments:[Segment]
    init?(breakpoints:[Double],sample:(Double)->AppPageElementPose) {
        guard breakpoints.count>=2,breakpoints.allSatisfy({$0.isFinite}),
              zip(breakpoints,breakpoints.dropFirst()).allSatisfy({$0.1-$0.0>0.000001}) else {return nil}
        segments=zip(breakpoints,breakpoints.dropFirst()).map { Segment(lo:$0.0,hi:$0.1,sample:sample) }
    }
    /// Direct Hermite coefficients of the authored CubicKeyframes. The
    /// first segment starts at zero velocity; its explicit end velocity
    /// becomes segment two's start. The remaining segments start/end at rest.
    /// No generic timeline setup or twenty timeline reads per visible leaf.
    init(kind:AppPageElementKind,run:AppPageElementRun,from current:AppPageElementPose,
         verticalTranslation:Bool = true) {
        let tilt:Double=kind == .rowArtwork ? 1:0
        let down=verticalTranslation ? kind.down:0
        let up=verticalTranslation ? kind.up:0
        let afterY=verticalTranslation ? 0.8:0
        let first=AppPageElementPose(scale:current.scale+(kind.dip-current.scale)*0.22,
                                    y:current.y+(down-current.y)*0.22,alpha:current.alpha,
                                    angle:current.angle+(-4*tilt-current.angle)*0.20)
        let zero=AppPageElementPose(scale:0,y:0,alpha:0,angle:0)
        let velocity=AppPageElementPose(scale:(kind.dip-current.scale)*0.22/0.045,
                                       y:(down-current.y)*0.22/0.045,alpha:0,
                                       angle:(-4*tilt-current.angle)*0.20/0.045)
        let points=[current,first,
                    .init(scale:kind.dip,y:down,alpha:current.alpha,angle:-4*tilt),
                    .init(scale:kind.peak,y:up,alpha:current.alpha,angle:2.8*tilt),
                    .init(scale:0.994,y:afterY,alpha:current.alpha,angle:-0.9*tilt),
                    .init(scale:1,y:0,alpha:current.alpha,angle:0)]
        let speeds=[zero,velocity,zero,zero,zero,zero]
        let d=min(run.remaining-0.20,max(0.004,run.delay)),speed=(run.remaining-d)/0.575
        let durations=[0.045,0.115*speed+d-0.045,0.17*speed,0.15*speed,0.14*speed]
        let breaks=run.normalizedBreakpoints
        segments=durations.indices.map { i in
            Segment(lo:breaks[i],hi:breaks[i+1],duration:durations[i],
                    from:points[i],to:points[i+1],startVelocity:speeds[i],endVelocity:speeds[i+1])
        }
    }
    @inline(__always) func value(_ t:Double)->AppPageElementPose {
        for segment in segments where t<=segment.hi {return segment.value(t)}
        return segments[segments.count-1].value(t)
    }
}

/// The validated native keyframe curve is built once for each admitted tap.
/// Native SwiftUI animates a single scalar; only a geometry transform is
/// evaluated on each display frame, not a content-view/keyframe builder.
@available(iOS 17, macOS 14, *)
struct AppPageRenderRun {
    struct Trajectory {
        let duration: Double
        let value: (Double) -> AppPageElementPose
        // Already computed by the page admission path. Card text layers
        // reuse these exact polynomial segments in Core Animation.
        var nativeCaptionCurve:AppPageCompiledCurve?=nil
        static func compiled(duration:Double,breakpoints:[Double],
                             sample:@escaping (Double)->AppPageElementPose)->Self {
            guard let curve=AppPageCompiledCurve(breakpoints:breakpoints,sample:sample) else {
                return .init(duration:duration,value:sample)
            }
            return .init(duration:duration,value:{curve.value($0)},nativeCaptionCurve:curve)
        }
    }
    let date: Date
    let startedAt: Double
    let origin: Double
    let trajectory: Trajectory
    var duration: Double { trajectory.duration }
    var target: Double { origin + 1 }

    func progress(at now: Double) -> Double {
        origin + min(1, max(0, (now - startedAt) / max(0.0001, duration)))
    }

    func pose(at progress: Double) -> AppPageElementPose {
        trajectory.value(min(1, max(0, progress - origin)))
    }

    static func next(date: Date, previous: Self?, now: Double,
                     build: (AppPageElementPose) -> Trajectory) -> Self {
        let phase = previous?.progress(at: now) ?? 0
        let current = previous.flatMap { phase < $0.target ? $0.pose(at:phase) : nil } ?? .init()
        var next = build(current)
        // Ordinary leaf curves already accept the starting pose. A shared
        // title curve starts at neutral; bridge only an interrupted title
        // from its current pose and rejoin the approved trajectory promptly.
        let zero = next.value(0)
        if abs(current.scale-zero.scale)>0.00001 || abs(current.y-zero.y)>0.00001 ||
            abs(current.angle-zero.angle)>0.00001 {
            let authored = next
            let bridge = min(0.2, 0.105/max(0.001,authored.duration))
            let tail = (authored.nativeCaptionCurve?.segments.map(\.hi) ?? [1]).filter { $0>bridge+0.000001 }
            let stops = [0,bridge] + tail
            next = .compiled(duration:authored.duration,breakpoints:stops,sample:{ progress in
                guard progress<bridge else { return authored.value(progress) }
                let t=max(0,min(1,progress/bridge)), mix=t*t*(3-2*t)
                let target=authored.value(bridge)
                return .init(scale:current.scale+(target.scale-current.scale)*mix,
                             y:current.y+(target.y-current.y)*mix,
                             alpha:current.alpha+(target.alpha-current.alpha)*mix,
                             angle:current.angle+(target.angle-current.angle)*mix)
            })
        }
        return .init(date: date, startedAt: now, origin: phase, trajectory: next)
    }
}

/// Combine the old scale, optional rotation and translation as one matrix.
/// This effect has no layout changes, bitmap capture or extra frame clock.
@available(iOS 17, macOS 14, *)
struct AppPageAffineEffect: GeometryEffect {
    var progress: Double
    let run: AppPageRenderRun?
    let leading: Bool
    let rotates: Bool
    let enabled: Bool
    var roundedPanel: Bool = false

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    static func matrix(pose: AppPageElementPose, size: CGSize, leading: Bool, rotates: Bool) -> CGAffineTransform {
        if !rotates {
            let scale=CGFloat(pose.scale)
            let x=leading ? 0 : size.width/2,y=size.height/2
            return CGAffineTransform(a:scale,b:0,c:0,d:scale,tx:x*(1-scale),ty:y*(1-scale)+CGFloat(pose.y))
        }
        let angle = pose.angle * .pi / 180
        let a = CGFloat(pose.scale * cos(angle))
        let b = CGFloat(pose.scale * sin(angle))
        let c = -b
        let d = a
        let x = leading ? 0 : size.width / 2
        let y = size.height / 2
        return CGAffineTransform(a: a, b: b, c: c, d: d,
                                 tx: x - a * x - c * y,
                                 ty: y - b * x - d * y + CGFloat(pose.y))
    }

    /// A section can be several screens tall. Keep its actual rounded
    /// shape intact, and bound travel rather than clipping the drawn path.
    /// The original horizontal bounce remains; vertical travel is smoothly
    /// compressed to fit the 12/14pt gap around the separate section title.
    static func roundedPanelMatrix(pose: AppPageElementPose, size: CGSize) -> CGAffineTransform {
        guard size.width > 0, size.height > 0 else { return .identity }
        func softBound(_ value: CGFloat, _ limit: CGFloat) -> CGFloat {
            value / hypot(1, value / limit)
        }
        let halfHeight = size.height * 0.5
        let horizontal = CGFloat(pose.scale)
        let vertical = 1 + softBound((horizontal - 1) * halfHeight, min(4, halfHeight * 0.25)) / halfHeight
        let shift = softBound(CGFloat(pose.y), 2.4)
        return CGAffineTransform(a: horizontal, b: 0, c: 0, d: vertical,
                                 tx: size.width * 0.5 * (1 - horizontal),
                                 ty: halfHeight * (1 - vertical) + shift)
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard enabled, let run else { return ProjectionTransform(CGAffineTransform.identity) }
        let pose = run.pose(at: progress)
        return ProjectionTransform(roundedPanel ? Self.roundedPanelMatrix(pose: pose, size: size) :
            Self.matrix(pose: pose, size: size, leading: leading, rotates: rotates))
    }
}

@available(iOS 17, macOS 14, *)
enum AppRoundedPanelTrack {
    struct Frame {
        let time: Double
        let x: CGFloat
        let y: CGFloat
        let translation: CGFloat
    }
    static func make(run:AppPageRenderRun,size:CGSize,age:Double,prior:CGAffineTransform?)->[Frame] {
        let remaining=max(0.001,run.duration-age)
        return (0...128).map { i in
            let t=Double(i)/128
            let passed=age+t*remaining
            let pose=run.pose(at:run.origin+passed/run.duration)
            let matrix=AppPageAffineEffect.roundedPanelMatrix(pose:pose,size:size)
            let shift=matrix.ty-size.height*0.5*(1-matrix.d)
            if let prior, t*remaining<min(0.045,remaining) {
                let q=min(1,t*remaining/min(0.045,remaining)),blend=q*q*(3-2*q)
                return .init(time:t,x:prior.a+(matrix.a-prior.a)*blend,
                             y:prior.d+(matrix.d-prior.d)*blend,
                             translation:prior.ty+(shift-prior.ty)*blend)
            }
            return .init(time:t,x:matrix.a,y:matrix.d,translation:shift)
        }
    }
}

/// The exact cubic Hermite segments already compiled on entry can be
/// expressed as native cubic timing functions with linear time controls.
/// Only six endpoints and five timing functions, never a display clock.
@available(iOS 17, macOS 14, *)
struct AppPageCaptionLayerTrack {
    struct Timing {
        let y1:Double
        let y2:Double
    }
    let values:[Double]
    let keyTimes:[Double]
    let timing:[Timing]

    init(curve:AppPageCompiledCurve, component:(AppPageCompiledCurve.Segment)->AppPageCompiledCurve.Polynomial) {
        let segments=curve.segments
        values=[component(segments[0]).value(0)]+segments.map{component($0).value(1)}
        keyTimes=[0]+segments.map{$0.hi}
        timing=segments.map { segment in
            let p=component(segment),delta=p.value(1)-p.value(0)
            guard abs(delta)>1e-12 else {return .init(y1:1/3,y2:2/3)}
            return .init(y1:p.c/(3*delta),y2:1-(3*p.a+2*p.b+p.c)/(3*delta))
        }
    }
}

enum AppPageCardInkStyle:Hashable {
    case bodyMedium,cardTitle,caption,secondary,detailCentered,detailLeading,detailSubtitle,detailMetadata,rootTitle,providerTitle
    var font:Font {
        switch self {
        case .bodyMedium:return Theme.Typography.body.weight(.medium)
        case .cardTitle:return Theme.Typography.cardTitle
        case .caption:return Theme.Typography.caption
        case .secondary,.detailSubtitle:return Theme.Typography.secondary
        case .detailMetadata:return Theme.Typography.secondary.weight(.medium)
        case .detailCentered,.detailLeading,.providerTitle:return Theme.Typography.detailTitle
        case .rootTitle:return Theme.Typography.pageTitle
        }
    }
    var isSecondary:Bool { self == .caption || self == .secondary || self == .detailMetadata }
    var isDetail:Bool { self == .detailCentered || self == .detailLeading || self == .providerTitle || self == .rootTitle }
    var isHeader:Bool { isDetail && self != .providerTitle }
    var rendersWholeText:Bool { self == .detailSubtitle || self == .detailMetadata || self == .rootTitle || self == .providerTitle }
}

extension View {
    /// New page-control motion is visual only. The full-screen player
    /// explicitly opts out, including any shared control inside its sheets.
    @ViewBuilder func appPageControlMotion(_ kind:AppPageElementKind = .button,
                                          allowed:Bool = true) -> some View {
        if #available(iOS 17, *) {
            modifier(AppPageNewControlMotion(kind:kind,allowed:allowed))
        } else { self }
    }

    /// Only leaf content receives this modifier. No parent ScrollView, shelf,
    /// grid, NavigationStack, glass or hit-testing state is displaced.
    @ViewBuilder func appPageElementMotion(_ kind: AppPageElementKind, allowed: Bool = true,
                                                pairedText: Bool = false,
                                                secondText: Bool = true,
                                                thirdText: Bool = false,
                                                roundedPanel: Bool = false,
                                                phaseOffset: Double = 0) -> some View {
        if #available(iOS 17, *) {
            modifier(AppPageElementMotion(kind: kind, allowed: allowed, pairedText: pairedText, secondText:secondText, thirdText: thirdText, roundedPanel: roundedPanel, phaseOffset:phaseOffset))
        } else { self }
    }

    /// Consume the existing page cue without adding an affine transform.
    @ViewBuilder func appPageLinkedNativeCue(_ action:@escaping (AppPageElementCue,Double)->Void) -> some View {
        if #available(iOS 17,*) {modifier(AppPageLinkedNativeCue(action:action))}
        else {self}
    }

    /// Only the individual title and metadata line move. The parent text
    /// pair is one admitted event, one layout probe, and one transaction.
    @ViewBuilder func appPageTextPairLine(_ line: Int) -> some View {
        if #available(iOS 17, *) { modifier(AppPageTextPairLineMotion(line: line)) }
        else { self }
    }

    /// A pure static leaf within the original pair, e.g. song title or
    /// second-line caption. Keep live badges and buttons outside this layer.
    @ViewBuilder func appPageNativePairLine(_ line:Int,key:String,leading:Bool=true) -> some View {
        if #available(iOS 18,*),UIDevice.current.userInterfaceIdiom == .phone {
            AppPageStaticInk(ink:self,identity:key,line:line,leading:leading,rotates:false)
        } else if #available(iOS 17,*) { appPageTextPairLine(line) }
        else { self }
    }

    /// Static leaf on an existing unconditional page-motion path.
    @ViewBuilder func appPageNativeElementMotion(_ key:String,kind:AppPageElementKind,allowed:Bool=true) -> some View {
        if #available(iOS 18,*),UIDevice.current.userInterfaceIdiom == .phone,allowed {
            AppPageStaticInk(ink:self,identity:key,line:0,leading:kind == .rowText || kind == .row || kind == .section,rotates:kind == .rowArtwork)
                .appPageElementMotion(kind,pairedText:true,secondText:false)
        } else { appPageElementMotion(kind,allowed:allowed) }
    }

    /// Fixed labels/symbols on existing buttons. The live glass and menu
    /// are deliberately not rendered into an image.
    @ViewBuilder func appPageNativeControlMotion(_ key:String,kind:AppPageElementKind = .button,allowed:Bool=true) -> some View {
        if #available(iOS 18,*),UIDevice.current.userInterfaceIdiom == .phone {
            modifier(AppPageNativeControlGate(ink:self,identity:key,kind:kind,allowed:allowed))
        } else { appPageControlMotion(kind,allowed:allowed) }
    }

    /// The original Text supplies exact layout. On iPhone, cache only its
    /// shaped ink and animate native compositor layers without asking SwiftUI
    /// for a new per-frame geometry value for every caption.
    @ViewBuilder func appPageWrappedCardTitle(_ title:String,style:AppPageCardInkStyle,
                                               reservesTitleSpace:Bool=false) -> some View {
        if #available(iOS 18, *),UIDevice.current.userInterfaceIdiom == .phone {
            modifier(AppPageNativeCardInkModifier(title:title,style:style,lines:2,reserves:reservesTitleSpace))
        } else if #available(iOS 17, *) { appPageTextPairLine(0) }
        else { self }
    }

    @ViewBuilder func appPageCardArtistName(_ title:String,style:AppPageCardInkStyle) -> some View {
        if #available(iOS 18, *),UIDevice.current.userInterfaceIdiom == .phone {
            modifier(AppPageNativeCardInkModifier(title:title,style:style,lines:1,reserves:false,primaryLine:true))
                .appPageElementMotion(.detail,pairedText:true,secondText:false)
        } else { appPageElementMotion(.detail) }
    }

    @ViewBuilder func appPageCardSubtitle(_ title:String,style:AppPageCardInkStyle) -> some View {
        if #available(iOS 18, *),UIDevice.current.userInterfaceIdiom == .phone {
            modifier(AppPageNativeCardInkModifier(title:title,style:style,lines:1,reserves:false))
        } else if #available(iOS 17, *) { appPageTextPairLine(2) }
        else { self }
    }

    @available(iOS 18, *)
    @ViewBuilder func appPageCompositedDetailTitle(_ title:String,centered:Bool,
                                                   run:AppPageRenderRun?,enabled:Bool,captionStyle:AppPageCardInkStyle?=nil) -> some View {
        modifier(AppPageNativeCardInkModifier(title:title,style:captionStyle ?? (centered ? .detailCentered:.detailLeading),
                                               lines:captionStyle == nil ? 2:1,reserves:false,splitLines:false))
            .environment(\.appPageTextPairContext,.init(first:run,second:nil,third:nil,enabled:enabled))
    }

    @ViewBuilder func appPageDestinationMotion(forceLocal: Bool = false) -> some View {
        if #available(iOS 17, *) { modifier(AppPageDestinationMotion(forceLocal: forceLocal)) }
        else { self }
    }
}

import UIKit

extension AppPageElementCue {
    // Capture once per event, not for every visible leaf on every layout pass.
    @MainActor static func captureViewport() -> CGRect {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen.bounds ?? UIScreen.main.bounds
    }
}

@available(iOS 17, *)
private struct AppPageNewControlMotion:ViewModifier {
    let kind:AppPageElementKind
    let allowed:Bool
    @Environment(\.appPageNewControlMotionEnabled) private var enabled
    @Environment(\.appPageSettingsRowsStatic) private var settingsRowsStatic
    @ViewBuilder func body(content:Content)->some View {
        if enabled && allowed && !settingsRowsStatic { content.appPageElementMotion(kind) }
        else { content }
    }
}

@available(iOS 17, *)
private struct AppPageDestinationMotion: ViewModifier {
    let forceLocal: Bool
    @Environment(\.appPageRootOwnsCue) private var rootOwnsCue
    @Environment(\.appPageSettingsRowsStatic) private var settingsRowsStatic
    @Environment(\.appPageElementCue) private var parentCue
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ownCue: AppPageElementCue?

    func body(content: Content) -> some View {
        let cue = settingsRowsStatic ? nil:[parentCue, ownCue].compactMap { $0 }.max { $0.date < $1.date }
        content.environment(\.appPageElementCue, cue)
            .onAppear {
                guard !settingsRowsStatic else{ownCue=nil;return}
                guard UIDevice.current.userInterfaceIdiom == .phone,
                      verticalSizeClass != .compact, !reduceMotion else { return }
                // The tab's committed NavigationStack path owns pushes and
                // pops. A retained page arriving during an interactive
                // cancelled back swipe must not invent a second cue.
                if rootOwnsCue && !forceLocal { ownCue = nil; return }
                let now = Date()
                if !forceLocal, let parentCue, now.timeIntervalSince(parentCue.date) < 0.13 {
                    ownCue = parentCue
                } else {
                    ownCue = .init(date: now, entering: true, viewport: AppPageElementCue.captureViewport())
                }
            }
    }
}

@available(iOS 17, *)
private struct AppPageTextPairContext {
    let first: AppPageRenderRun?
    let second: AppPageRenderRun?
    let third: AppPageRenderRun?
    let enabled: Bool
}

@available(iOS 17, *)
private struct AppPageTextPairContextKey: EnvironmentKey {
    static let defaultValue: AppPageTextPairContext? = nil
}

@available(iOS 17, *)
private extension EnvironmentValues {
    var appPageTextPairContext: AppPageTextPairContext? {
        get { self[AppPageTextPairContextKey.self] }
        set { self[AppPageTextPairContextKey.self] = newValue }
    }
}

/// Preserve the original SF Symbol and its layout. The same visible-page
/// admission event that animates the other leaves triggers a discrete native
/// by-layer bounce on each symbol's authored sublayers. No custom replacement
/// artwork, geometry or timer is introduced.
@available(iOS 17, *)
private struct StorageSymbolLayerMotion: ViewModifier {
    @Environment(\.appPageTextPairContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content:Content) -> some View {
        content
            .symbolEffect(.bounce.byLayer,options:.speed(1.3),value:context?.first?.date)
            .symbolEffectsRemoved(reduceMotion || context?.enabled != true)
    }
}

extension View {
    @ViewBuilder func appPageStorageSymbolMotion() -> some View {
        if #available(iOS 17, *) {
            modifier(StorageSymbolLayerMotion())
                .appPageElementMotion(.button,pairedText:true,secondText:false)
        } else {
            appPageElementMotion(.button)
        }
    }
}

@available(iOS 17, *)
private struct AppPageTextPairLineMotion: ViewModifier {
    let line: Int
    @Environment(\.appPageTextPairContext) private var context
    func body(content: Content) -> some View {
        let run = line == 0 ? context?.first : (line == 1 ? context?.second : context?.third)
        content.modifier(AppPageAffineEffect(progress: run?.target ?? 0, run: run,
                                            leading: true, rotates: false,
                                            enabled: context?.enabled == true).ignoredByLayout())
    }
}

@available(iOS 18, *)
private final class AppPageCardInkLineCount:@unchecked Sendable {
    private let lock=NSLock()
    private var count=0
    func record(_ value:Int){lock.lock();count=max(count,value);lock.unlock()}
    func value()->Int{lock.lock();defer{lock.unlock()};return count}
}

@available(iOS 18, *)
private struct AppPageCardTileRenderer:TextRenderer {
    let tileHeight:CGFloat
    let lines:Int
    let splitLines:Bool
    let probe:AppPageCardInkLineCount

    // Shape the actual title only once. Draw each authored line in its
    // own tile, at the original baseline inside that tile. The extra
    // renderer padding is draw-only, outside the real layout reference.
    var displayPadding:EdgeInsets {
        .init(top:0,leading:0,bottom:splitLines && lines==2 ? tileHeight:0,trailing:0)
    }
    func draw(layout:Text.Layout,in ctx:inout GraphicsContext) {
        probe.record(layout.count)
        for (i,line) in layout.enumerated() where i<lines {
            var local=ctx
            if splitLines {local.translateBy(x:0,y:CGFloat(i)*tileHeight)}
            local.draw(line)
        }
    }
}

@available(iOS 18, *)
private struct AppPageCardInkSpec:Hashable {
    let title:String
    let style:AppPageCardInkStyle
    let lines:Int
    let reserves:Bool
    let primaryLine:Bool
    let splitLines:Bool
    let scheme:ColorScheme
    let typeSize:DynamicTypeSize
    let direction:LayoutDirection
    let locale:Locale
    let scale:CGFloat

    var text:some View {
        Text(title)
            .font(style.font)
            .lineLimit(lines,reservesSpace:reserves)
            .fixedSize(horizontal:false,vertical:lines == 2 && style == .bodyMedium)
            .multilineTextAlignment(style == .detailCentered ? .center : .leading)
            .minimumScaleFactor(style == .detailLeading ? 0.75:(style == .detailMetadata ? 0.8:(style == .rootTitle ? 0.6:1)))
            .foregroundStyle(style.isSecondary ? Color.secondary : Color.primary)
    }

    @MainActor func tileImages(size:CGSize)->[CGImage?]? {
        let probe=AppPageCardInkLineCount()
        let pixelHeight=max(1,Int(ceil(size.height*scale)))
        let tileHeight=CGFloat(pixelHeight)/scale
        // A single-line minimumScaleFactor must be laid out by original
        // Text. TextRenderer can alter its scale-to-fit decision. No need
        // for a splitter here: one real rendering produces one native layer.
        if style.rendersWholeText {
            let renderer=ImageRenderer(content:text
                .frame(width:size.width,height:tileHeight,alignment:.topLeading)
                .environment(\.colorScheme,scheme)
                .environment(\.dynamicTypeSize,typeSize)
                .environment(\.layoutDirection,direction)
                .environment(\.locale,locale)
                .environment(\.displayScale,scale))
            renderer.scale=scale
            renderer.isOpaque=false
            guard let image=renderer.cgImage else{return nil}
            return [image]
        }
        let renderer=ImageRenderer(content:
            text.textRenderer(AppPageCardTileRenderer(tileHeight:tileHeight,lines:lines,splitLines:splitLines,probe:probe))
                .frame(width:size.width,height:tileHeight,alignment:.topLeading)
                .padding(.bottom,splitLines && lines==2 ? tileHeight:0)
                .environment(\.colorScheme,scheme)
                .environment(\.dynamicTypeSize,typeSize)
                .environment(\.layoutDirection,direction)
                .environment(\.locale,locale)
                .environment(\.displayScale,scale))
        renderer.scale=scale
        renderer.isOpaque=false
        let tileCount=splitLines ? lines:1
        guard let image=renderer.cgImage,image.height==pixelHeight*tileCount,
              probe.value()>0 else{return nil}
        var tiles:[CGImage?]=[]
        for i in 0..<tileCount {
            if i>=probe.value(){tiles.append(nil);continue}
            guard let tile=image.cropping(to:CGRect(x:0,y:pixelHeight*i,width:image.width,height:pixelHeight)) else{return nil}
            tiles.append(tile)
        }
        return tiles
    }
}

@available(iOS 18, *)
private struct AppPageNativeCardInkModifier:ViewModifier {
    let title:String
    let style:AppPageCardInkStyle
    let lines:Int
    let reserves:Bool
    var primaryLine=false
    var splitLines=true
    @Environment(\.appPageTextPairContext) private var context
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var direction
    @Environment(\.locale) private var locale
    @Environment(\.displayScale) private var scale

    func body(content:Content)->some View {
        let spec=AppPageCardInkSpec(title:title,style:style,lines:lines,reserves:reserves,primaryLine:primaryLine,splitLines:splitLines,
                                     scheme:scheme,typeSize:typeSize,direction:direction,locale:locale,scale:scale)
        let runs = !splitLines ? [context?.first] :
            (lines==2 ? [context?.first,context?.second] : [primaryLine ? context?.first : context?.third])
        content.opacity(0)
            .overlay(alignment:.topLeading) {
                AppPageNativeCardInkSurface(spec:spec,runs:runs,enabled:context?.enabled == true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(style.isHeader ? .isHeader : [])
    }
}

@available(iOS 18, *)
private struct AppPageNativeCardInkSurface:UIViewRepresentable {
    let spec:AppPageCardInkSpec
    let runs:[AppPageRenderRun?]
    let enabled:Bool
    func makeUIView(context:Context)->AppPageNativeCardInkHost {.init()}
    func updateUIView(_ view:AppPageNativeCardInkHost,context:Context) {
        view.update(spec:spec,runs:runs,enabled:enabled)
    }
    static func dismantleUIView(_ view:AppPageNativeCardInkHost,coordinator:()) {view.stop()}
}

@available(iOS 18, *)
@MainActor
private final class AppPageNativeCardInkHost:UIView {
    private struct Key:Hashable {let spec:AppPageCardInkSpec;let width:CGFloat;let height:CGFloat}
    private final class KeyBox:NSObject {
        let value:Key
        init(_ value:Key){self.value=value}
        override var hash:Int {value.hashValue}
        override func isEqual(_ object:Any?)->Bool {(object as? KeyBox)?.value==value}
    }
    private final class Ink:NSObject {
        let images:[CGImage?]
        init(_ images:[CGImage?]) {self.images=images}
        var cost:Int {images.compactMap{$0}.reduce(0){$0+$1.bytesPerRow*$1.height}}
    }
    private static let cache:NSCache<KeyBox,Ink> = {
        let c=NSCache<KeyBox,Ink>();c.totalCostLimit=24*1024*1024;c.countLimit=96;return c
    }()
    private let layers=[CALayer(),CALayer()]
    private let fallback=UILabel()
    private var spec:AppPageCardInkSpec?
    private var key:Key?
    private var runs:[AppPageRenderRun?]=[]
    private var enabled=false
    private var usingFallback=false
    private var preparingInk=false
    private var last:[Date?]=[nil,nil]

    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true;clipsToBounds=false
        for l in layers {
            l.anchorPoint=CGPoint(x:0,y:0.5)
            l.contentsGravity = .resize
            layer.addSublayer(l)
        }
        fallback.isUserInteractionEnabled=false;fallback.accessibilityElementsHidden=true
        fallback.layer.anchorPoint=CGPoint(x:0,y:0.5)
        fallback.isHidden=true;addSubview(fallback)
    }
    required init?(coder:NSCoder){nil}

    override func didMoveToWindow(){
        super.didMoveToWindow()
        if window==nil {stop();last=[nil,nil]} else {setNeedsLayout();animateIfNeeded()}
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        guard let spec,bounds.width>1,bounds.height>1 else{return}
        let wanted=Key(spec:spec,width:bounds.width,height:bounds.height)
        if key != wanted {
            guard !preparingInk else{return}
            preparingInk=true
            defer{preparingInk=false}
            stop()
            let cacheKey=KeyBox(wanted)
            let result:Ink?
            if let stored=Self.cache.object(forKey:cacheKey) {result=stored}
            else {
                // One shaped layout and one image-renderer call for this
                // title. Split the two static tiles without re-shaping it
                // (important for fallback fonts/emoji on cold page entry).
                if let tiles=spec.tileImages(size:bounds.size) {
                    let ink=Ink(tiles)
                    Self.cache.setObject(ink,forKey:cacheKey,cost:ink.cost)
                    result=ink
                } else {result=nil}
            }
            CATransaction.begin();CATransaction.setDisableActions(true)
            if let result {
                usingFallback=false;fallback.isHidden=true
                for i in layers.indices {
                    let image=result.images.indices.contains(i) ? result.images[i] : nil
                    layers[i].contents=image
                    layers[i].contentsScale=spec.scale
                    layers[i].isHidden=image==nil
                }
            } else {
                // A failed system renderer never leaves a blank card.
                usingFallback=true
                layers.forEach{$0.contents=nil;$0.isHidden=true}
                fallback.text=spec.title;fallback.numberOfLines=spec.lines
                fallback.lineBreakMode = .byTruncatingTail
                fallback.textAlignment = spec.style == .detailCentered ? .center : .natural
                let textStyle:UIFont.TextStyle=spec.style == .rootTitle ? .largeTitle : (spec.style.isDetail ? .title2 : (spec.style == .bodyMedium ? .body : (spec.style == .cardTitle ? .headline : (spec.style == .caption ? .footnote : .subheadline))))
                let font=UIFont.preferredFont(forTextStyle:textStyle)
                fallback.font=spec.style.isDetail ? UIFont.systemFont(ofSize:font.pointSize,weight:.bold) :
                    ((spec.style == .bodyMedium || spec.style == .detailMetadata) ? UIFont.systemFont(ofSize:font.pointSize,weight:.medium) : font)
                let tint=spec.style.isSecondary ? UIColor.secondaryLabel:UIColor.label
                fallback.textColor=tint.resolvedColor(with:UITraitCollection(userInterfaceStyle:spec.scheme == .dark ? .dark:.light))
                fallback.isHidden=false
            }
            for l in layers+[fallback.layer] {
                l.anchorPoint=CGPoint(x:spec.primaryLine ? 0.5:0,y:0.5)
                l.bounds=CGRect(origin:.zero,size:bounds.size)
                l.position=CGPoint(x:spec.primaryLine ? bounds.midX:0,y:bounds.midY)
            }
            CATransaction.commit()
            key=wanted
            last=[nil,nil]
        }
        animateIfNeeded()
    }
    func update(spec:AppPageCardInkSpec,runs:[AppPageRenderRun?],enabled:Bool){
        let changed=self.spec != spec
        self.spec=spec;self.runs=runs;self.enabled=enabled
        if changed {setNeedsLayout()}
        if !enabled {stop()} else {animateIfNeeded()}
    }
    func stop(){
        CATransaction.begin();CATransaction.setDisableActions(true)
        for l in layers+[fallback.layer] {l.removeAnimation(forKey:"music.caption");l.transform=CATransform3DIdentity}
        CATransaction.commit()
    }
    private func animateIfNeeded(){
        guard enabled,window != nil,let spec,let key,key.spec==spec,
              key.width==bounds.width,key.height==bounds.height else{return}
        let now=ProcessInfo.processInfo.systemUptime,media=CACurrentMediaTime()
        for i in runs.indices where i<layers.count {
            guard let run=runs[i],last[i].map({run.date>$0}) ?? true else{continue}
            last[i]=run.date
            guard !usingFallback || i==0 else{continue}
            let target=usingFallback ? fallback.layer : layers[i]
            guard !target.isHidden else {continue}
            let age=max(0,now-run.startedAt)
            guard age<run.duration,let curve=run.trajectory.nativeCaptionCurve else {continue}
            AppPageNativeLayerAnimation.apply(run:run,curve:curve,to:target,age:age,media:media,rotates:false)

        }
    }
}

/// Core Animation consumes the same authored polynomial paths. The model
/// layer is always the resting pose; replacement/expiry are system-owned.
@available(iOS 17,*)
@MainActor
enum AppPageNativeLayerAnimation {
    static func apply(run:AppPageRenderRun,curve:AppPageCompiledCurve,to target:CALayer,
                      age:Double,media:Double,rotates:Bool) {
        func animation(_ key:String,_ track:AppPageCaptionLayerTrack)->CAKeyframeAnimation {
            let a=CAKeyframeAnimation(keyPath:key)
            a.values=track.values
            a.keyTimes=track.keyTimes.map{NSNumber(value:$0)}
            a.timingFunctions=track.timing.map{CAMediaTimingFunction(controlPoints:1.0/3,Float($0.y1),2.0/3,Float($0.y2))}
            a.calculationMode = .linear
            a.duration=run.duration
            return a
        }
        let scale=AppPageCaptionLayerTrack(curve:curve,component:{$0.scale})
        let y=AppPageCaptionLayerTrack(curve:curve,component:{$0.y})
        var motions:[CAAnimation]=[animation("transform.scale",scale),animation("transform.translation.y",y)]
        if rotates {
            let angle=AppPageCaptionLayerTrack(curve:curve,component:{$0.angle})
            let rotation=animation("transform.rotation.z",angle)
            rotation.values=angle.values.map{$0 * .pi / 180}
            motions.append(rotation)
        }
        let group=CAAnimationGroup()
        group.animations=motions
        group.duration=run.duration
        group.timingFunction=CAMediaTimingFunction(name:.linear)
        group.beginTime=target.convertTime(media-age,from:nil)
        CATransaction.begin();CATransaction.setDisableActions(true)
        target.transform=CATransform3DIdentity
        target.add(group,forKey:"music.caption")
        CATransaction.commit()
    }
}

/// A real active-request indicator, not a fabricated percent or a SwiftUI
/// frame clock. The eight rounded spokes pulse continuously in native CA
/// layers. The indicator is a child of the moving cover, never a second
/// independently animated photo overlay.
@MainActor
final class NativeAutomaticPairingRing {
    static let pulseKey = "automaticPairing.spokePulse"
    static let visibilityKey = "automaticPairing.visibility"
    static let pulsePeriod:Double = 0.96
    private final class Payload {
        let root = CALayer()
        let spinner = CALayer()
        let spokes = (0..<8).map { _ in CAShapeLayer() }
        var diameter: CGFloat = 0
        var tint: UIColor?
        var pulseEpoch:CFTimeInterval?
        init() {
            root.opacity = 0
            root.isHidden = true
            root.transform = CATransform3DMakeScale(0.88,0.88,1)
            root.addSublayer(spinner)
            for (index,shape) in spokes.enumerated() {
                shape.fillColor=nil
                shape.lineCap = .round
                shape.lineJoin = .round
                shape.opacity=Float(max(0.20,1.0-Double(index)*0.11))
                spinner.addSublayer(shape)
            }
        }
    }

    /// A task can begin and finish before Core Animation presents even one
    /// frame. If no presentation layer exists yet, evaluate the prior
    /// visibility run at the same compositor time instead of reading its
    /// already-final model opacity (which would flash a full-strength ring).
    private struct VisibilityRun {
        let began:CFTimeInterval
        let duration:CFTimeInterval
        let fromOpacity:Double
        let toOpacity:Double
        let fromScale:Double
        let toScale:Double
        func pose(at time:CFTimeInterval)->(opacity:Double,scale:Double) {
            let t=max(0,min(1,(time-began)/duration))
            let f=NativeAutomaticPairingRing.visibilityFraction(t)
            return (fromOpacity+(toOpacity-fromOpacity)*f,fromScale+(toScale-fromScale)*f)
        }
    }

    nonisolated static func visibilityFraction(_ t:Double)->Double {
        if t<=0 {return 0}
        if t>=1 {return 1}
        func cubic(_ u:Double,_ a:Double,_ b:Double)->Double {
            let v=1-u
            return 3*v*v*u*a+3*v*u*u*b+u*u*u
        }
        var low=0.0,high=1.0
        for _ in 0..<16 {
            let mid=(low+high)/2
            if cubic(mid,0.25,0.28)<t {low=mid}else{high=mid}
        }
        return cubic((low+high)/2,0.72,1)
    }

    private var payload: Payload?
    private var visibilityRun:VisibilityRun?
    private var visibleTarget = false
    private var transitionGeneration: UInt = 0
    private var cleanup:Task<Void,Never>?
    var rootLayer: CALayer? { payload?.root }
    var spinningLayer: CALayer? { payload?.spinner }
    var spokeLayers: [CAShapeLayer] { payload?.spokes ?? [] }

    func update(active: Bool, tint: UIColor, reduceMotion: Bool, parent: CALayer,
                bounds: CGRect, attached: Bool) {
        guard attached, bounds.width > 2, bounds.height > 2 else { stop(); return }
        guard active || payload != nil else { return }
        let node: Payload
        if let payload { node=payload }
        else {
            node=Payload()
            payload=node
        }
        if !active && !visibleTarget && node.root.isHidden {return}
        if node.root.superlayer !== parent {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            parent.addSublayer(node.root)
            CATransaction.commit()
        }
        if active && node.root.isHidden {
            CATransaction.begin();CATransaction.setDisableActions(true)
            node.root.isHidden=false
            CATransaction.commit()
        }
        layout(in:bounds)
        updateTint(tint,node:node)
        if active || visibleTarget {
            if reduceMotion {
                CATransaction.begin();CATransaction.setDisableActions(true)
                node.pulseEpoch=nil
                for (index,spoke) in node.spokes.enumerated() {
                    spoke.removeAnimation(forKey:Self.pulseKey)
                    spoke.opacity=Float(max(0.20,1.0-Double(index)*0.11))
                }
                CATransaction.commit()
            } else {
                ensurePulses(node)
            }
        }
        if visibleTarget != active {
            setVisible(active,node:node,reduceMotion:reduceMotion)
        }
    }

    func layout(in bounds: CGRect) {
        guard let node=payload, bounds.width>2,bounds.height>2 else {return}
        let diameter=min(38,max(24,min(bounds.width,bounds.height)*0.20))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        node.root.position=CGPoint(x:bounds.midX,y:bounds.midY)
        if node.diameter != diameter {
            node.diameter=diameter
            let square=CGRect(x:0,y:0,width:diameter,height:diameter)
            node.root.bounds=square
            node.spinner.bounds=square
            node.spinner.position=CGPoint(x:square.midX,y:square.midY)
            // System-style activity indicator: eight equal rounded rays,
            // without a dark backing disc or circular track.
            let center=CGPoint(x:square.midX,y:square.midY)
            let inner=diameter*0.20, outer=diameter*0.42
            for (index,shape) in node.spokes.enumerated() {
                let angle = CGFloat(index)*2*CGFloat.pi/CGFloat(node.spokes.count)-CGFloat.pi/2
                let path=UIBezierPath()
                path.move(to:CGPoint(x:center.x+inner*cos(angle),y:center.y+inner*sin(angle)))
                path.addLine(to:CGPoint(x:center.x+outer*cos(angle),y:center.y+outer*sin(angle)))
                shape.bounds=square
                shape.position=center
                shape.path=path.cgPath
                shape.lineWidth=max(2.5,diameter*0.095)
            }
        }
        CATransaction.commit()
    }

    private func updateTint(_ tint:UIColor,node:Payload) {
        guard node.tint != tint else {return}
        CATransaction.begin();CATransaction.setDisableActions(true)
        node.tint=tint
        for spoke in node.spokes {
            let old=spoke.presentation()?.strokeColor ?? spoke.strokeColor
            spoke.strokeColor=tint.cgColor
            if visibleTarget,let old {
                let change=CABasicAnimation(keyPath:"strokeColor")
                change.fromValue=old;change.toValue=tint.cgColor
                change.duration=0.18
                change.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
                spoke.add(change,forKey:"automaticPairing.tint")
            }
        }
        CATransaction.commit()
    }

    private func ensurePulses(_ node:Payload) {
        // A single shared compositor clock, with each ray time-shifted by
        // one eighth of a cycle. Cubic interpolation has equal endpoints:
        // no snapped rotation step, CPU frame loop or fixed screen rate.
        let now=node.pulseEpoch ?? CACurrentMediaTime()
        node.pulseEpoch=now
        for (index,spoke) in node.spokes.enumerated() {
            guard spoke.animation(forKey:Self.pulseKey)==nil else{continue}
            let pulse=CAKeyframeAnimation(keyPath:"opacity")
            pulse.values=[1.0,0.84,0.49,0.20,0.20,0.46,1.0]
            pulse.keyTimes=[0,0.10,0.25,0.48,0.68,0.85,1]
            pulse.timingFunctions=(0..<6).map{_ in CAMediaTimingFunction(name:.easeInEaseOut)}
            pulse.duration=Self.pulsePeriod;pulse.repeatCount = .infinity
            pulse.beginTime=spoke.convertTime(now,from:nil)-Self.pulsePeriod*Double(index)/Double(node.spokes.count)
            spoke.add(pulse,forKey:Self.pulseKey)
        }
    }

    private func setVisible(_ value:Bool,node:Payload,reduceMotion:Bool) {
        transitionGeneration &+= 1
        let generation=transitionGeneration
        cleanup?.cancel();cleanup=nil
        visibleTarget=value
        let now=node.root.convertTime(CACurrentMediaTime(),from:nil)
        let current=node.root.presentation()
        let prior=visibilityRun?.pose(at:now)
        let opacity=current.map{Double($0.opacity)} ?? prior?.opacity ?? Double(node.root.opacity)
        let currentScale=current.map{Double($0.transform.m11)} ?? prior?.scale ?? Double(node.root.transform.m11)
        let scale=value || reduceMotion ? 1.0:0.88
        let duration=value ? 0.23:0.20
        visibilityRun = .init(began:now,duration:duration,fromOpacity:opacity,
            toOpacity:value ? 1:0,fromScale:currentScale,toScale:scale)
        let fade=CABasicAnimation(keyPath:"opacity")
        fade.fromValue=opacity;fade.toValue=value ? 1.0:0.0
        fade.duration=duration
        var animations:[CAAnimation]=[fade]
        if !reduceMotion {
            let zoom=CABasicAnimation(keyPath:"transform.scale")
            zoom.fromValue=currentScale;zoom.toValue=scale;zoom.duration=duration
            animations.append(zoom)
        }
        let reveal=CAAnimationGroup()
        reveal.animations=animations;reveal.duration=duration
        reveal.beginTime=now
        reveal.timingFunction=CAMediaTimingFunction(controlPoints:0.25,0.72,0.28,1)
        CATransaction.begin();CATransaction.setDisableActions(true)
        node.root.opacity=value ? 1:0
        node.root.transform=CATransform3DMakeScale(scale,scale,1)
        // A rapid reactivation retargets from the presentation pose. An
        // old fade-out completion can never remove the newer active ring.
        node.root.add(reveal,forKey:Self.visibilityKey)
        CATransaction.commit()
        if !value {
            // CA transaction completion can be withheld by a concurrently
            // repeating descendant animation. The compositor still owns the
            // whole fade; a single cancellable cleanup after its end releases
            // the now-invisible spinner. This is not a frame timer and the
            // matching queue never waits for it.
            cleanup=Task { @MainActor [weak self] in
                do {try await Task.sleep(for:.milliseconds(250))} catch {return}
                guard let self,self.transitionGeneration==generation,!self.visibleTarget else{return}
                self.stop()
            }
        }
    }

    func stop() {
        transitionGeneration &+= 1
        cleanup?.cancel();cleanup=nil
        visibleTarget=false
        visibilityRun=nil
        guard let node=payload else{return}
        CATransaction.begin();CATransaction.setDisableActions(true)
        node.root.removeAllAnimations()
        node.spinner.removeAllAnimations()
        node.pulseEpoch=nil
        for spoke in node.spokes {spoke.removeAllAnimations()}
        // Keep one inactive, hidden payload per cover that has actually been
        // matched. Core Animation can retain a removed sublayer until a
        // later render commit; reusing this exact payload prevents invisible
        // layers accumulating on rapid repeated matching. Hidden stationary
        // layers do not render or run an animation.
        node.root.opacity=0
        node.root.transform=CATransform3DMakeScale(0.88,0.88,1)
        node.root.isHidden=true
        CATransaction.commit()
    }

    func detach() {
        stop()
        guard let node=payload else{return}
        CATransaction.begin();CATransaction.setDisableActions(true)
        node.root.removeFromSuperlayer()
        CATransaction.commit()
        payload=nil
    }
}

/// The same native ring can also live inside the fallback SwiftUI cover;
/// the outer cover transform still owns both the image and the ring.
@MainActor
struct AutomaticPairingRingSurface:UIViewRepresentable {
    let active:Bool
    let tint:UIColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeUIView(context:Context)->AutomaticPairingRingHost { .init() }
    func updateUIView(_ view:AutomaticPairingRingHost,context:Context) {
        view.configure(active:active,tint:tint,reduceMotion:reduceMotion)
    }
    static func dismantleUIView(_ view:AutomaticPairingRingHost,coordinator:()) {view.ring.detach()}
}

@MainActor
final class AutomaticPairingRingHost:UIView {
    let ring=NativeAutomaticPairingRing()
    private var active=false
    private var tint=UIColor.clear
    private var reduceMotion=false
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
        backgroundColor = .clear
    }
    required init?(coder:NSCoder){nil}
    func configure(active:Bool,tint:UIColor,reduceMotion:Bool) {
        self.active=active;self.tint=tint;self.reduceMotion=reduceMotion
        sync()
    }
    override func layoutSubviews(){super.layoutSubviews();sync()}
    override func didMoveToWindow(){super.didMoveToWindow();sync()}
    private func sync() {
        ring.update(active:active,tint:tint,reduceMotion:reduceMotion,parent:layer,
                    bounds:bounds,attached:window != nil)
    }
}

/// Home card photo, placeholder and hairline are one native compositor
/// surface. No SwiftUI geometry animation, bitmap snapshot or per-frame
/// callback. The CALayer model always owns the resting pose.
@available(iOS 18,*)
@MainActor
struct AppPageNativeAlbumCover: View {
    let url:URL?
    let fallback:Color
    let border:Color?
    let cornerRadius:CGFloat
    var showsNote=true
    var pairingActive=false
    var pairingColor:Color = .clear
    var preparedImage:UIImage? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controller=AppPageAlbumCoverController()
    @State private var imageState=CachedImageState()

    var body:some View {
        let image=preparedImage ?? imageState.image(for:url) ?? url.flatMap{ImageCache.shared.cachedImage(for:$0)}
        AppPageAlbumCoverSurface(image:image,background:UIColor(fallback),
            border:border.map{UIColor($0)},cornerRadius:cornerRadius,showsNote:showsNote,
            pairingActive:pairingActive,pairingColor:UIColor(pairingColor),reduceMotion:reduceMotion,controller:controller)
            .aspectRatio(1,contentMode:.fit)
            .appPageLinkedNativeCue {cue,uptime in controller.pulse(cue,uptime:uptime)}
            .task(id:url) {
                guard let url else {
                    if imageState.url != nil {imageState=CachedImageState()}
                    return
                }
                let hit=ImageCache.shared.cachedImage(for:url)
                if imageState.url != url {imageState=CachedImageState(url:url,image:hit)}
                else if let hit,imageState.image(for:url) !== hit {imageState.finish(hit,for:url)}
                guard hit == nil else{return}
                let cached=await ImageCache.shared.image(for:url) { preview in
                    guard !Task.isCancelled,imageState.url==url else{return}
                    if imageState.image(for:url) !== preview {imageState.finish(preview,for:url)}
                }
                guard !Task.isCancelled,imageState.url==url,let cached else{return}
                if imageState.image(for:url) !== cached {imageState.finish(cached,for:url)}
            }
    }
}

@available(iOS 18,*)
@MainActor
private final class AppPageAlbumCoverController {
    weak var host:AppPageAlbumCoverHost?
    func pulse(_ cue:AppPageElementCue,uptime:Double){host?.pulse(cue,uptime:uptime)}
}

@available(iOS 18,*)
private struct AppPageAlbumCoverSurface:UIViewRepresentable {
    let image:UIImage?
    let background:UIColor
    let border:UIColor?
    let cornerRadius:CGFloat
    let showsNote:Bool
    let pairingActive:Bool
    let pairingColor:UIColor
    let reduceMotion:Bool
    let controller:AppPageAlbumCoverController
    func makeUIView(context:Context)->AppPageAlbumCoverHost {
        let v=AppPageAlbumCoverHost()
        controller.host=v
        return v
    }
    func updateUIView(_ view:AppPageAlbumCoverHost,context:Context) {
        controller.host=view
        view.configure(image:image,background:background,border:border,cornerRadius:cornerRadius,showsNote:showsNote,
                       pairingActive:pairingActive,pairingColor:pairingColor,reduceMotion:reduceMotion)
    }
    static func dismantleUIView(_ uiView:AppPageAlbumCoverHost,coordinator:()) {uiView.stop();uiView.stopPairing()}
}

@available(iOS 18,*)
@MainActor
final class AppPageAlbumCoverHost:UIView {
    private let surface=UIView()
    private let photo=UIImageView()
    private let note=UIImageView(image:UIImage(systemName:"music.note",
        withConfiguration:UIImage.SymbolConfiguration(pointSize:42,weight:.light)))
    private var currentRun:AppPageRenderRun?
    private var lastDate:Date?
    private let pairingRing=NativeAutomaticPairingRing()
    private var pairingActive=false
    private var pairingColor=UIColor.clear
    private var pairingReduceMotion=false
    var nativeCoverLayer:CALayer {surface.layer}
    var nativePairingLayer:CALayer? {pairingRing.rootLayer}
    var nativePairingSpinner:CALayer? {pairingRing.spinningLayer}
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
        clipsToBounds=false
        surface.isUserInteractionEnabled=false
        surface.layer.cornerCurve = .continuous
        surface.layer.masksToBounds=true
        photo.contentMode = .scaleAspectFill
        note.contentMode = .center
        note.tintColor=UIColor.white.withAlphaComponent(0.8)
        note.image=note.image?.withRenderingMode(.alwaysTemplate)
        surface.addSubview(photo);surface.addSubview(note);addSubview(surface)
        NotificationCenter.default.addObserver(self,selector:#selector(resumeVisual),
            name:UIApplication.willEnterForegroundNotification,object:nil)
    }
    required init?(coder:NSCoder){nil}
    deinit{NotificationCenter.default.removeObserver(self)}
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        // Do not write UIView.frame when its presentation transform is active.
        // The identity model layer determines geometry and all children stay
        // attached to that same rounded surface.
        surface.layer.bounds=CGRect(origin:.zero,size:bounds.size)
        surface.layer.position=CGPoint(x:bounds.midX,y:bounds.midY)
        photo.frame=surface.bounds;note.frame=surface.bounds
        CATransaction.commit()
        syncPairingRing()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncPairingRing()
    }
    private func syncPairingRing() {
        pairingRing.update(active:pairingActive,tint:pairingColor,reduceMotion:pairingReduceMotion,
            parent:surface.layer,bounds:surface.bounds,attached:window != nil)
    }
    func stopPairing() {pairingRing.detach()}
    func configure(image:UIImage?,background:UIColor,border:UIColor?,cornerRadius:CGFloat,showsNote:Bool,
                   pairingActive:Bool,pairingColor:UIColor,reduceMotion:Bool) {
        CATransaction.begin();CATransaction.setDisableActions(true)
        if photo.image !== image {photo.image=image}
        if surface.backgroundColor != background {surface.backgroundColor=background}
        surface.layer.cornerRadius=cornerRadius
        surface.layer.borderWidth=border == nil ? 0:0.8
        surface.layer.borderColor=border?.cgColor
        photo.isHidden=image == nil
        note.isHidden=image != nil || !showsNote
        CATransaction.commit()
        self.pairingActive=pairingActive;self.pairingColor=pairingColor;pairingReduceMotion=reduceMotion
        syncPairingRing()
    }
    func pulse(_ cue:AppPageElementCue,uptime:Double) {
        guard let window,bounds.width>1,bounds.height>1,lastDate.map({cue.date>$0}) ?? true else{return}
        let frame=convert(bounds,to:window)
        let age=cue.batchAge ?? max(0,Date().timeIntervalSince(cue.date))
        guard let timing=AppTabMotionTiming.elementWindow(age:age,
            nominalDelay:AppPageElementKind.card.delay(frame:frame,viewport:cue.viewport)) else{return}
        let plan=AppPageElementRun(date:cue.date,delay:timing.delay,remaining:timing.remaining,
            entering:cue.entering && age<0.14)
        let presentation=surface.layer.presentation()?.affineTransform()
        let current=presentation.map{AppPageElementPose(scale:Double($0.a),y:Double($0.ty))} ?? .init()
        let curve=AppPageCompiledCurve(kind:.card,run:plan,from:current)
        let run=AppPageRenderRun(date:cue.date,startedAt:uptime,origin:0,
            trajectory:.init(duration:plan.remaining,value:{curve.value($0)},nativeCaptionCurve:curve))
        lastDate=cue.date;currentRun=run
        let elapsed=max(0,ProcessInfo.processInfo.systemUptime-uptime)
        guard elapsed<run.duration else{stop();return}
        AppPageNativeLayerAnimation.apply(run:run,curve:curve,to:surface.layer,
            age:elapsed,media:CACurrentMediaTime(),rotates:false)
    }
    @objc private func resumeVisual() {
        guard let run=currentRun,let curve=run.trajectory.nativeCaptionCurve else{return}
        let elapsed=max(0,ProcessInfo.processInfo.systemUptime-run.startedAt)
        if elapsed>=run.duration {stop()}
        else {
            AppPageNativeLayerAnimation.apply(run:run,curve:curve,to:surface.layer,
                age:elapsed,media:CACurrentMediaTime(),rotates:false)
        }
    }
    func stop() {
        CATransaction.begin();CATransaction.setDisableActions(true)
        surface.layer.removeAnimation(forKey:"music.caption")
        surface.layer.transform=CATransform3DIdentity
        CATransaction.commit()
        currentRun=nil
    }
}

/// A native continuous-rounded layer owns its fixed background and border.
/// The compositor interpolates its transform independently of row layout.
/// Match grouped-system card hierarchy rather than the page background.
private enum HapticRoundedPanelPalette {
    // A custom card must contrast even when UIKit flattens the dynamic
    // grouped color in a manually themed hosting view. Explicit sRGB,
    // not a system UIColor whose resolved traits can lag behind.
    static func color(_ scheme: ColorScheme) -> UIColor {
        scheme == .dark
            ? UIColor(red:41/255,green:41/255,blue:45/255,alpha:0.5)
            : .white
    }
    static func border(_ scheme:ColorScheme)->UIColor {
        scheme == .dark
            ? UIColor(red:66/255,green:66/255,blue:70/255,alpha:0.5)
            : .clear
    }
}

@available(iOS 18, *)
private struct AppPageRoundedPanelSurface: UIViewRepresentable {
    @Environment(\.appPageTextPairContext) private var motionContext
    @Environment(\.colorScheme) private var scheme
    func makeUIView(context: Context) -> AppPageRoundedPanelHost { .init() }
    func updateUIView(_ view: AppPageRoundedPanelHost, context: Context) {
        view.configure(run:motionContext?.first, enabled:motionContext?.enabled == true,
                       color:HapticRoundedPanelPalette.color(scheme),
                       border:HapticRoundedPanelPalette.border(scheme),dark:scheme == .dark)
    }
    static func dismantleUIView(_ view: AppPageRoundedPanelHost, coordinator: ()) { view.stop() }
}

@available(iOS 18, *)
@MainActor
private final class AppPageRoundedPanelHost: UIView {
    private let panel=CALayer()
    private var run:AppPageRenderRun?
    private var enabled=false
    private var last:Date?
    private var laidOutSize:CGSize = .zero
    override init(frame:CGRect) {
        super.init(frame:frame)
        clipsToBounds=false; isUserInteractionEnabled=false; accessibilityElementsHidden=true
        panel.masksToBounds=false
        panel.cornerCurve = .continuous
        layer.addSublayer(panel)
    }
    required init?(coder:NSCoder) { nil }
    func configure(run:AppPageRenderRun?,enabled:Bool,color:UIColor,border:UIColor,dark:Bool) {
        self.run=run; self.enabled=enabled
        CATransaction.begin(); CATransaction.setDisableActions(true)
        panel.backgroundColor=color.cgColor
        panel.borderColor=border.cgColor
        panel.borderWidth=dark ? 0.8:0
        CATransaction.commit()
        if !enabled { stop() } else { animate() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop(); last=nil } else { setNeedsLayout() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width>1,bounds.height>1 else { return }
        if laidOutSize != bounds.size {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            panel.bounds=CGRect(origin:.zero,size:bounds.size)
            panel.position=CGPoint(x:bounds.midX,y:bounds.midY)
            panel.cornerRadius=min(26,bounds.width/2,bounds.height/2)
            CATransaction.commit()
            laidOutSize=bounds.size; last=nil
        }
        animate()
    }
    func stop() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        panel.removeAnimation(forKey:"haptic.roundedPanel")
        panel.transform=CATransform3DIdentity
        CATransaction.commit()
    }
    private func animate() {
        guard enabled,window != nil,laidOutSize == bounds.size,laidOutSize.width>1,
              let run,last.map({run.date>$0}) ?? true else{return}
        last=run.date
        let age=max(0,ProcessInfo.processInfo.systemUptime-run.startedAt)
        let remaining=run.duration-age
        guard remaining>0.001 else {stop();return}
        let prior=panel.animation(forKey:"haptic.roundedPanel") != nil ?
            panel.presentation().map{CATransform3DGetAffineTransform($0.transform)} : nil
        let frames=AppRoundedPanelTrack.make(run:run,size:laidOutSize,age:age,prior:prior)
        func key(_ path:String,_ values:[CGFloat])->CAKeyframeAnimation {
            let a=CAKeyframeAnimation(keyPath:path)
            a.values=values.map{NSNumber(value:Double($0))}
            a.keyTimes=frames.map{NSNumber(value:$0.time)}
            a.calculationMode = .linear
            a.duration=remaining
            return a
        }
        let group=CAAnimationGroup()
        group.animations=[key("transform.scale.x",frames.map(\.x)),
                          key("transform.scale.y",frames.map(\.y)),
                          key("transform.translation.y",frames.map(\.translation))]
        group.duration=remaining
        group.timingFunction=CAMediaTimingFunction(name:.linear)
        group.beginTime=panel.convertTime(CACurrentMediaTime(),from:nil)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        panel.transform=CATransform3DIdentity
        panel.add(group,forKey:"haptic.roundedPanel")
        CATransaction.commit()
    }
}

extension View {
    @ViewBuilder func hapticRoundedPanel(scheme:ColorScheme)->some View {
        if #available(iOS 18, *) {
            AppPageRoundedPanelSurface()
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .appPageElementMotion(.card,pairedText:true,secondText:false)
        } else {
            RoundedRectangle(cornerRadius:26,style:.continuous)
                .fill(Color(uiColor:HapticRoundedPanelPalette.color(scheme)))
                .overlay {
                    if scheme == .dark {
                        RoundedRectangle(cornerRadius:26,style:.continuous)
                            .strokeBorder(Color(uiColor:HapticRoundedPanelPalette.border(scheme)),lineWidth:0.8)
                    }
                }
                .appPageElementMotion(.card,roundedPanel:true)
        }
    }
}

@available(iOS 18,*)
private struct AppPageStaticInkKey:Hashable {
    let content:String
    let scheme:ColorScheme
    let size:DynamicTypeSize
    let direction:LayoutDirection
    let locale:Locale
    let scale:CGFloat
    let enabled:Bool
    let lineLimit:Int?
    let font:Font?
}

/// Only use for static, explicitly identified text or symbol leaves, never
/// for a live menu, progress ring, image loader, glass or an input control.
/// The real leaf still owns layout/accessibility/press behavior; the overlay
/// is noninteractive, and the real leaf remains visible if rendering fails.
@available(iOS 18,*)
private struct AppPageStaticInk<Ink:View>:View {
    let ink:Ink
    let identity:String
    let line:Int
    let leading:Bool
    let rotates:Bool
    @Environment(\.appPageTextPairContext) private var context
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.layoutDirection) private var direction
    @Environment(\.locale) private var locale
    @Environment(\.displayScale) private var scale
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.lineLimit) private var lineLimit
    @Environment(\.font) private var inheritedFont
    @State private var prepared:AppPageStaticInkKey?
    var body:some View {
        let key=AppPageStaticInkKey(content:identity,scheme:scheme,size:size,direction:direction,locale:locale,scale:scale,enabled:isEnabled,lineLimit:lineLimit,font:inheritedFont)
        let run=line==0 ? context?.first : (line==1 ? context?.second:context?.third)
        let ready=prepared==key
        Group {
            if ready { ink.opacity(0.001) }
            else {
                ink.modifier(AppPageAffineEffect(progress:run?.target ?? 0,run:run,
                    leading:leading,rotates:rotates,enabled:context?.enabled == true).ignoredByLayout())
            }
        }
            .overlay {
                AppPageStaticInkSurface(key:key,run:run,active:context?.enabled == true,leading:leading,rotates:rotates,
                                        render:{ bounds in
                    let renderer=ImageRenderer(content:ink
                        .frame(width:bounds.width,height:bounds.height,alignment:leading ? .leading:.center)
                        .environment(\.colorScheme,scheme)
                        .environment(\.dynamicTypeSize,size)
                        .environment(\.layoutDirection,direction)
                        .environment(\.locale,locale)
                        .environment(\.displayScale,scale)
                        .environment(\.isEnabled,isEnabled)
                        .environment(\.lineLimit,lineLimit)
                        .environment(\.font,inheritedFont))
                    renderer.scale=scale
                    renderer.isOpaque=false
                    return renderer.cgImage
                },ready:{ success in
                    if success {prepared=key}
                    else if prepared==key {prepared=nil}
                })
                .opacity(ready ? 1:0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

@available(iOS 18,*)
private struct AppPageNativeControlGate<Ink:View>:ViewModifier {
    let ink:Ink
    let identity:String
    let kind:AppPageElementKind
    let allowed:Bool
    @Environment(\.appPageNewControlMotionEnabled) private var enabled
    @Environment(\.appPageSettingsRowsStatic) private var settingsRowsStatic
    @ViewBuilder func body(content:Content)->some View {
        if enabled && allowed && !settingsRowsStatic {
            AppPageStaticInk(ink:ink,identity:identity,line:0,
                             leading:kind == .rowText || kind == .row || kind == .section,
                             rotates:kind == .rowArtwork)
                .appPageElementMotion(kind,pairedText:true,secondText:false)
        } else {content}
    }
}

@available(iOS 18,*)
private struct AppPageStaticInkSurface:UIViewRepresentable {
    let key:AppPageStaticInkKey
    let run:AppPageRenderRun?
    let active:Bool
    let leading:Bool
    let rotates:Bool
    let render:(CGSize)->CGImage?
    let ready:(Bool)->Void
    func makeUIView(context:Context)->AppPageStaticInkHost {.init()}
    func updateUIView(_ view:AppPageStaticInkHost,context:Context) {
        view.update(key:key,run:run,active:active,leading:leading,rotates:rotates,render:render,ready:ready)
    }
    static func dismantleUIView(_ view:AppPageStaticInkHost,coordinator:()) {view.stop()}
}

@available(iOS 18,*)
@MainActor
private final class AppPageStaticInkHost:UIView {
    private struct CacheKey:Hashable {let key:AppPageStaticInkKey;let width:CGFloat;let height:CGFloat;let leading:Bool}
    private final class CacheBox:NSObject {
        let key:CacheKey
        init(_ key:CacheKey){self.key=key}
        override var hash:Int{key.hashValue}
        override func isEqual(_ object:Any?)->Bool {(object as? CacheBox)?.key==key}
    }
    private final class CachedImage:NSObject {
        let value:CGImage
        init(_ value:CGImage){self.value=value}
    }
    private static let cache:NSCache<CacheBox,CachedImage> = {
        let cache=NSCache<CacheBox,CachedImage>()
        cache.countLimit=192;cache.totalCostLimit=20*1024*1024
        return cache
    }()
    private let imageLayer=CALayer()
    private var key:AppPageStaticInkKey?
    private var builtKey:AppPageStaticInkKey?
    private var builtSize:CGSize = .zero
    private var run:AppPageRenderRun?
    private var active=false
    private var leading=false
    private var rotates=false
    private var render:((CGSize)->CGImage?)?
    private var ready:((Bool)->Void)?
    private var last:Date?
    private var preparing=false
    override init(frame:CGRect) {
        super.init(frame:frame)
        clipsToBounds=false;isUserInteractionEnabled=false;accessibilityElementsHidden=true
        imageLayer.contentsGravity = .resize
        layer.addSublayer(imageLayer)
    }
    required init?(coder:NSCoder){nil}
    override func didMoveToWindow(){
        super.didMoveToWindow()
        if window==nil {stop();last=nil}
        else {setNeedsLayout();animate()}
    }
    func update(key:AppPageStaticInkKey,run:AppPageRenderRun?,active:Bool,leading:Bool,rotates:Bool,
                render:@escaping (CGSize)->CGImage?,ready:@escaping (Bool)->Void){
        let changed=self.key != key || self.leading != leading || self.rotates != rotates
        self.key=key;self.run=run;self.active=active;self.leading=leading;self.rotates=rotates
        self.render=render;self.ready=ready
        if changed {setNeedsLayout()}
        if !active {stop()} else {animate()}
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        guard let key,bounds.width>1,bounds.height>1 else{return}
        if builtKey != key || builtSize != bounds.size {
            guard !preparing else{return}
            preparing=true
            defer{preparing=false}
            stop()
            let cacheKey=CacheBox(.init(key:key,width:bounds.width,height:bounds.height,leading:leading))
            let image:CGImage?
            if let cached=Self.cache.object(forKey:cacheKey) {image=cached.value}
            else {
                image=render?(bounds.size)
                if let image {Self.cache.setObject(.init(image),forKey:cacheKey,cost:image.bytesPerRow*image.height)}
            }
            CATransaction.begin();CATransaction.setDisableActions(true)
            imageLayer.anchorPoint=CGPoint(x:leading ? 0:0.5,y:0.5)
            imageLayer.bounds=CGRect(origin:.zero,size:bounds.size)
            imageLayer.position=CGPoint(x:leading ? 0:bounds.midX,y:bounds.midY)
            imageLayer.contents=image
            imageLayer.contentsScale=key.scale
            CATransaction.commit()
            builtKey=key;builtSize=bounds.size;last=nil
            let success=image != nil
            DispatchQueue.main.async{[weak self] in
                guard let self,self.key==key,self.builtKey==key else{return}
                self.ready?(success)
            }
        }
        animate()
    }
    func stop(){
        CATransaction.begin();CATransaction.setDisableActions(true)
        imageLayer.removeAnimation(forKey:"music.caption")
        imageLayer.transform=CATransform3DIdentity
        CATransaction.commit()
    }
    private func animate(){
        guard active,window != nil,let key,key==builtKey,builtSize==bounds.size,
              imageLayer.contents != nil,let run,last.map({run.date>$0}) ?? true,
              let curve=run.trajectory.nativeCaptionCurve else{return}
        last=run.date
        let age=max(0,ProcessInfo.processInfo.systemUptime-run.startedAt)
        guard age<run.duration else{return}
        AppPageNativeLayerAnimation.apply(run:run,curve:curve,to:imageLayer,age:age,media:CACurrentMediaTime(),rotates:rotates)
    }
}

@available(iOS 17, *)
private struct AppPageVisualGeometry:Equatable {
    let frame:CGRect
    let visible:CGRect
    static func capture(_ proxy:GeometryProxy)->Self {
        let frame=proxy.frame(in:.global)
        // Clip to the nearest scroll viewport as well as the screen.
        // The full frame still determines the authored stagger.
        let local=CGRect(origin:.zero,size:proxy.size)
        let clipped=proxy.bounds(of:.scrollView).map{local.intersection($0)} ?? local
        let visible=clipped.isNull ? CGRect.null : clipped.offsetBy(dx:frame.minX,dy:frame.minY)
        return .init(frame:frame,visible:visible)
    }
}
@available(iOS 17, *)
private final class AppPageGeometryCache {
    var current:AppPageVisualGeometry?
    var lastDisappearance:Date?
    var lastAdmittedDate:Date?
}

/// One scoped listener for a native visual group, no old transform or
/// per-frame clock. Uses the existing viewport/admission and event batch.
@available(iOS 17, *)
private struct AppPageLinkedNativeCue:ViewModifier {
    let action:(AppPageElementCue,Double)->Void
    @Environment(\.appPageElementCue) private var pageCue
    @Environment(\.appPageSongMotionChannel) private var channel
    @Environment(\.pushedDestination) private var destination
    @Environment(\.appPageSettingsRowsStatic) private var settingsRowsStatic
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var geometryCache=AppPageGeometryCache()
    private var active:Bool {
        !settingsRowsStatic && !reduced &&
        UIDevice.current.userInterfaceIdiom == .phone
    }
    private struct Probe:Equatable {
        let cue:AppPageElementCue?
        let visible:Bool
    }
    func body(content:Content)->some View {
        let cue=active && pageCue?.scope.matches(destination?.hashValue)==true ? pageCue:nil
        return content
            .onDisappear {geometryCache.lastDisappearance=Date()}
            .background {
                GeometryReader { proxy in
                    let geometry=cue.map{_ in AppPageVisualGeometry.capture(proxy)}
                    let visible=geometry.map{g in
                        g.frame.width>1 && g.frame.height>1 && cue?.viewport.intersects(g.visible)==true
                    } ?? false
                    Color.clear
                        .onGeometryChange(for:AppPageVisualGeometry.self) {proxy in
                            AppPageVisualGeometry.capture(proxy)
                        } action:{geometryCache.current=$0}
                        .onChange(of:Probe(cue:cue,visible:visible),initial:true) { prior,next in
                            guard let cue=next.cue,eligible(cue) else{return}
                            guard AppPageElementAdmission.accepts(entering:cue.entering,priorDate:prior.cue?.date,date:cue.date,
                                    priorVisible:prior.visible,visible:next.visible) else {
                                geometryCache.lastAdmittedDate=cue.date;return
                            }
                            if let channel,cue.scope != .all,!channel.alreadyDelivered(cue) {
                                channel.send(cue)
                            } else {admit(cue,visible:true)}
                        }
                        .onReceive(channel?.events(for:destination?.hashValue) ?? AppPageSongMotionChannel.empty) { event in
                            guard eligible(event) else{return}
                            let g=geometryCache.current ?? AppPageVisualGeometry.capture(proxy)
                            admit(event,visible:g.frame.width>1 && g.frame.height>1 && event.viewport.intersects(g.visible))
                        }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
    private func eligible(_ cue:AppPageElementCue)->Bool {
        let age=Date().timeIntervalSince(cue.date)
        return active && UIApplication.shared.applicationState == .active && cue.scope.matches(destination?.hashValue) &&
            (verticalSizeClass != .compact || cue.songTap) && age>=0 && age<0.32 &&
            (geometryCache.lastAdmittedDate.map{cue.date>$0} ?? true) &&
            (geometryCache.lastDisappearance.map{cue.date>$0} ?? true) &&
            AppPageMotionLifecycleGate.shared.accepts(cue.date)
    }
    private func admit(_ cue:AppPageElementCue,visible:Bool) {
        guard eligible(cue) else{return}
        geometryCache.lastAdmittedDate=cue.date
        guard visible else{return}
        var transaction=Transaction(animation:nil)
        transaction.disablesAnimations=true
        withTransaction(transaction) {
            action(cue,cue.batchUptime ?? ProcessInfo.processInfo.systemUptime)
        }
    }
}

@available(iOS 17, *)
private struct AppPageElementMotion: ViewModifier {
    let kind: AppPageElementKind
    let allowed: Bool
    let pairedText: Bool
    let secondText: Bool
    let thirdText: Bool
    let roundedPanel: Bool
    let phaseOffset: Double
    @Environment(\.appPageElementCue) private var pageCue
    @Environment(\.appPageSongMotionChannel) private var songChannel
    @Environment(\.appPageSettingsRowsStatic) private var settingsRowsStatic
    @Environment(\.pushedDestination) private var destination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var run: AppPageRenderRun?
    @State private var secondaryRun: AppPageRenderRun?
    @State private var tertiaryRun: AppPageRenderRun?
    @State private var geometryCache=AppPageGeometryCache()

    // Deactivation blocks new admission, not the existing visual pose.
    private var renderEnabled: Bool {
        allowed && !settingsRowsStatic && !reduceMotion &&
        UIDevice.current.userInterfaceIdiom == .phone &&
        (verticalSizeClass != .compact || pageCue?.songTap == true)
    }
    private var enabled: Bool { renderEnabled && UIApplication.shared.applicationState == .active }

    private struct Probe: Equatable {
        let cue: AppPageElementCue?
        let visible: Bool
    }

    func body(content: Content) -> some View {
        let cue = renderEnabled && pageCue?.scope.matches(destination?.hashValue) == true ? pageCue : nil
        // A native outgoing page can still be visible during transition.
        // Let an already-running pulse settle rather than jumping to rest.
        let leading = kind == .row || kind == .rowText || kind == .section
        return rendered(content, leading: leading)
        .background {
            if renderEnabled {
                GeometryReader { proxy in
                    let viewport = cue?.viewport ?? .zero
                    // No page cue means there is no admission to check. The
                    // scoped song event still queries geometry when it arrives.
                    let geometry = cue.map { _ in AppPageVisualGeometry.capture(proxy) }
                    let rect = geometry?.frame ?? .zero
                    // Local sheet entry is also clipped to its scroll viewport,
                    // not merely to the screen. Hidden rows must not start work.
                    let visible = geometry.map {
                        $0.frame.width > 1 && $0.frame.height > 1 && viewport.intersects($0.visible)
                    } ?? false
                    Color.clear
                    .onGeometryChange(for:AppPageVisualGeometry.self) { proxy in
                        AppPageVisualGeometry.capture(proxy)
                    } action: { geometryCache.current=$0 }
                    .onChange(of: Probe(cue: cue, visible: visible), initial: true) { prior, probe in
                        guard enabled, let cue = probe.cue, cue.date != run?.date,
                              AppPageMotionLifecycleGate.shared.accepts(cue.date),
                              AppPageElementAdmission.accepts(entering: cue.entering, priorDate: prior.cue?.date,
                                                              date: cue.date, priorVisible: prior.visible,
                                                              visible: probe.visible) else { return }
                        if let songChannel,cue.scope != .all,
                           Date().timeIntervalSince(cue.date)<0.32 {
                            if songChannel.alreadyDelivered(cue) { start(cue,rect:rect) }
                            else { songChannel.send(cue) }
                        } else {
                            start(cue,rect:rect)
                        }
                    }
                    .onReceive(songChannel?.events(for:destination?.hashValue) ?? AppPageSongMotionChannel.empty) { cue in
                        // The existing page scope still excludes retained detail/root
                        // screens. Query visible geometry once for this actual tap;
                        // no inherited page cue write or animated layout probe.
                        guard enabled, cue.scope.matches(destination?.hashValue),
                              AppPageMotionLifecycleGate.shared.accepts(cue.date),
                              run.map({cue.date > $0.date}) ?? true else { return }
                        let geometry=geometryCache.current ?? AppPageVisualGeometry.capture(proxy)
                        guard geometry.frame.width > 1, geometry.frame.height > 1,
                              cue.viewport.intersects(geometry.visible) else { return }
                        start(cue, rect: geometry.frame)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func rendered(_ content: Content, leading: Bool) -> some View {
        if pairedText {
            content.environment(\.appPageTextPairContext,
                                .init(first: run, second: secondaryRun, third:tertiaryRun, enabled: renderEnabled))
        } else {
            content.modifier(AppPageAffineEffect(progress: run?.target ?? 0,
                                                  run: run, leading: leading,
                                                  rotates: kind == .rowArtwork,
                                                  enabled: renderEnabled,
                                                  roundedPanel: roundedPanel).ignoredByLayout())
        }
    }

    private func start(_ cue: AppPageElementCue, rect: CGRect) {
        guard enabled, AppPageMotionLifecycleGate.shared.accepts(cue.date), run.map({ cue.date > $0.date }) ?? true else { return }
        let age = cue.batchAge ?? max(0, Date().timeIntervalSince(cue.date))
        guard let timing = AppTabMotionTiming.elementWindow(
            age: age, nominalDelay: kind.delay(frame: rect, viewport: cue.viewport) + phaseOffset) else { return }
        let windows = pairedText ? AppTabMotionTiming.textPairWindows(timing) : (timing, timing)
        let now = cue.batchUptime ?? ProcessInfo.processInfo.systemUptime
        // Native NavigationStack already moves the destination horizontally.
        // Section backgrounds may still compress and rebound around their
        // own center, but do not add a second vertical entry displacement.
        // A real play/transport tap retains the original full card motion.
        let anchoredEntry:Bool
        if cue.entering && !cue.songTap && kind == .card, case .hapticSettings(_)? = destination {
            anchoredEntry=true
        } else { anchoredEntry=false }
        func makeRun(_ window: AppTabMotionTiming.Window, previous: AppPageRenderRun?) -> AppPageRenderRun {
            let plan = AppPageElementRun(date: cue.date, delay: window.delay, remaining: window.remaining,
                                         entering: cue.entering && age < 0.14)
            return AppPageRenderRun.next(date: cue.date, previous: previous, now: now) { current in
                let curve=AppPageCompiledCurve(kind:kind,run:plan,from:current,
                                               verticalTranslation:!anchoredEntry)
                return .init(duration:plan.remaining,value:{curve.value($0)},
                             nativeCaptionCurve:pairedText ? curve:nil)
            }
        }
        let next = makeRun(windows.0, previous: run)
        let second = pairedText && secondText ? makeRun(windows.1, previous: secondaryRun) : nil
        let third = pairedText && thirdText ? makeRun(AppTabMotionTiming.textPairWindows(windows.1).1,
                                                      previous: tertiaryRun) : nil
        // One system transaction for the approved authored pair; no
        // custom mid-animation pose capture or blending.
        if cue.batchAge != nil {
            // Inherit the channel's single transaction; do not open a
            // second one for every cover, text run, or little button.
            run=next
            secondaryRun=second
            tertiaryRun=third
        } else {
            withAnimation(.linear(duration:next.duration)) {
                run=next
                secondaryRun=second
                tertiaryRun=third
            }
        }
    }
}
