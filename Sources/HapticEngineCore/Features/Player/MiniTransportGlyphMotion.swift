import Foundation

struct MiniTransportMotionCue: Equatable {
    let date: Date
    var grouped = false
    var wasPlaying: Bool? = nil

    static func latest(_ a: Self?, _ b: Self?) -> Self? {
        guard let a else { return b }
        guard let b else { return a }
        return a.date >= b.date ? a : b
    }
}

/// A superseded timer must never stop a newer tap's timeline.
struct MiniTransportPulseState {
    private(set) var active: MiniTransportMotionCue?
    private var interrupted: MiniTransportMotionCue?

    mutating func start(_ cue: MiniTransportMotionCue?, enabled: Bool, suspended: Bool,
                        now: Date, duration: Double = AppTabMotionTiming.duration) -> Double? {
        active = nil
        guard let cue, enabled else { return nil }
        if suspended { interrupted = cue; return nil }
        guard cue != interrupted else { return nil }
        let remaining = duration - now.timeIntervalSince(cue.date)
        guard remaining > 0 else { return nil }
        active = cue
        return remaining
    }

    mutating func finish(_ cue: MiniTransportMotionCue) {
        if active == cue { active = nil }
    }

    mutating func suspend(_ cue: MiniTransportMotionCue?) {
        interrupted = cue
        active = nil
    }

    mutating func stop() { active = nil }

    func isAnimating(_ cue: MiniTransportMotionCue?) -> Bool {
        active != nil && active == cue && cue != interrupted
    }
}

struct MiniTransportGlyphPose {
    static let duration = 0.78
    let time: Double

    func arrow(_ order: Int, forward: Bool, grouped: Bool) -> (x: Double, y: Double, scale: Double) {
        let delay = Double(order) * 0.052 + (grouped ? 0.036 : 0)
        let d = forward ? 1.0 : -1.0
        return (d * v([(0.10,-2),(0.23,8.3),(0.40,-2),(0.55,0.8),(0.70,0)], delay),
                v([(0.10,1.8),(0.22,-6.4),(0.39,2.1),(0.54,-0.72),(0.69,0)], delay),
                1 + v([(0.09,-0.12),(0.24,0.07),(0.42,-0.02),(0.67,0)], delay))
    }

    func bar(_ index: Int) -> (x: Double, y: Double) {
        let delay = 0.054 * Double(index), d = index == 0 ? -1.0 : 1.0
        return (d * v([(0.10,-1.3),(0.25,2.6),(0.45,-0.72),(0.67,0)], delay),
                v([(0.10,3),(0.25,-5),(0.42,1.65),(0.57,-0.55),(0.72,0)], delay))
    }

    var centerY: Double { v([(0.12,2),(0.28,-4.2),(0.45,1.4),(0.57,-0.5),(0.72,0)]) }
    var centerScale: Double { 1 + v([(0.12,-0.10),(0.31,0.065),(0.48,-0.02),(0.68,0)]) }
    var crossfade: Double { v([(0.07,0),(0.26,1)]) }

    private func v(_ stops: [(Double, Double)], _ delay: Double = 0) -> Double {
        let t = time - delay
        guard t > 0 else { return 0 }
        var a = (0.0, 0.0)
        for b in stops {
            if t <= b.0 {
                let u = (t-a.0)/(b.0-a.0)
                return a.1 + (b.1-a.1)*u*u*(3-2*u)
            }
            a = b
        }
        return a.1
    }
}

/// Render-only approval curves from the mini-player preview. Artwork rotates
/// around its center; the text keeps its leading edge and uses the native
/// tab title's spring, with the subtitle arriving a beat behind.
struct MiniTrackSummaryPose {
    static let duration = 0.82
    let time: Double
    private static let artworkStops:[(Double,Double)]=[(0.09,0),(0.23,-7),(0.37,5.3),(0.51,-2.7),(0.63,1),(0.76,0)]
    private static let textScaleStops:[(Double,Double)]=[(0.07,0),(0.22,-0.13),(0.415,0.17),(0.55,-0.03),(0.70,0)]
    private static let textOffsetStops:[(Double,Double)]=[(0.07,0),(0.22,6),(0.415,-4.6),(0.55,2.1),(0.69,-0.65),(0.77,0)]
    var artworkAngle: Double {
        value(at: time, stops:Self.artworkStops)
    }

    func text(_ line: Int) -> (scale: Double, y: Double) {
        let t = time - Double(line) * 0.042
        return (1 + 0.58 * value(at: t, stops:Self.textScaleStops),
                0.63 * value(at: t, stops:Self.textOffsetStops))
    }

    private func value(at time: Double, stops: [(Double, Double)]) -> Double {
        guard time > 0 else { return 0 }
        var left = (0.0, 0.0)
        for right in stops {
            if time <= right.0 {
                let t = (time - left.0) / (right.0 - left.0)
                return left.1 + (right.1 - left.1) * t * t * (3 - 2 * t)
            }
            left = right
        }
        return left.1
    }
}

/// Immutable sampled pose of the approved mini summary curve. The image
/// and strings themselves remain outside the frame clock.
struct MiniSummaryFrame {
    var angle: Double
    var titleScale: Double
    var titleY: Double
    var subtitleScale: Double
    var subtitleY: Double

    init(time: Double) {
        let pose = MiniTrackSummaryPose(time: time)
        let first = pose.text(0), second = pose.text(1)
        angle = pose.artworkAngle
        titleScale = first.scale; titleY = first.y
        subtitleScale = second.scale; subtitleY = second.y
    }


}

struct MiniSummaryRenderRun {
    let cue: MiniTransportMotionCue
    let origin: Double
    let startUptime: Double
    let initialAge: Double
    let carry: MiniSummaryFrame?
    var duration: Double { AppTabMotionTiming.duration - initialAge }
    var target: Double { origin+1 }
    func progress(at uptime: Double) -> Double {
        origin+min(1,max(0,(uptime-startUptime)/max(0.0001,duration)))
    }
    func frame(at progress: Double) -> MiniSummaryFrame {
        let local = min(1,max(0,progress-origin))*duration
        var next = MiniSummaryFrame(time: (initialAge+local)*MiniTrackSummaryPose.duration/AppTabMotionTiming.duration)
        if let carry {
            let bridge = min(0.105, duration * 0.55)
            let t = min(1, max(0, local / max(0.0001, bridge)))
            let mix = t*t*(3-2*t)
            next.angle = carry.angle + (next.angle-carry.angle)*mix
            next.titleScale = carry.titleScale + (next.titleScale-carry.titleScale)*mix
            next.titleY = carry.titleY + (next.titleY-carry.titleY)*mix
            next.subtitleScale = carry.subtitleScale + (next.subtitleScale-carry.subtitleScale)*mix
            next.subtitleY = carry.subtitleY + (next.subtitleY-carry.subtitleY)*mix
        }
        return next
    }
    static func next(cue: MiniTransportMotionCue, now: Date, uptime: Double, previous: Self?) -> Self? {
        let age = max(0,now.timeIntervalSince(cue.date))
        guard age < AppTabMotionTiming.duration else { return nil }
        let phase = previous?.progress(at:uptime) ?? 0
        let carry = previous.flatMap { phase < $0.target ? $0.frame(at: phase) : nil }
        return .init(cue:cue,origin:phase,startUptime:uptime,initialAge:age,carry:carry)
    }
}

#if os(iOS)
import SwiftUI
import UIKit

struct MiniSummaryAffineEffect: GeometryEffect {
    enum Part { case artwork, title, subtitle }
    let part: Part
    var progress: Double
    let run: MiniSummaryRenderRun?
    var animatableData: Double { get { progress } set { progress = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        guard let run else { return ProjectionTransform(CGAffineTransform.identity) }
        let pose = run.frame(at:progress)
        switch part {
        case .artwork:
            let angle = pose.angle * .pi / 180
            let a = CGFloat(cos(angle)), b = CGFloat(sin(angle))
            let x = size.width/2, y = size.height/2
            return ProjectionTransform(CGAffineTransform(a:a,b:b,c:-b,d:a,tx:x-a*x+b*y,ty:y-b*x-a*y))
        case .title, .subtitle:
            let scale = CGFloat(part == .title ? pose.titleScale : pose.subtitleScale)
            let y = CGFloat(part == .title ? pose.titleY : pose.subtitleY)
            return ProjectionTransform(CGAffineTransform(a:scale,b:0,c:0,d:scale,tx:0,ty:size.height/2*(1-scale)+y))
        }
    }
}

enum MiniTransportNativeKind: Hashable { case previous, toggle, next }

struct MiniTransportLayerFrame {
    let path: CGPath
    let lineWidth: CGFloat
    let alpha: Float
}

/// The old Canvas equations, expressed as fixed-topology native paths.
/// Keyframe control points describe the same continuous curve, not a
/// screen frame rate. Core Animation interpolates at the display cadence.
enum MiniTransportNativeGeometry {
    static let controls = 72
    static func frames(kind: MiniTransportNativeKind, size: CGFloat,
                       cue: MiniTransportMotionCue?, playing: Bool, time: Double) -> [MiniTransportLayerFrame] {
        let pose=MiniTransportGlyphPose(time:time)
        let unit=Double(size)/49
        let origin=CGPoint(x:(size+15)/2,y:(size+15)/2)
        func point(_ x:Double,_ y:Double)->CGPoint {
            CGPoint(x:origin.x+x*unit,y:origin.y+y*unit)
        }
        func triangle(_ x:Double,_ y:Double,_ scale:Double,_ sign:Double,_ alpha:Double)->MiniTransportLayerFrame {
            let path=CGMutablePath()
            path.move(to:point(x-sign*13*scale,y-16*scale))
            path.addLine(to:point(x+sign*15*scale,y))
            path.addLine(to:point(x-sign*13*scale,y+16*scale))
            path.closeSubpath()
            return .init(path:path,lineWidth:CGFloat(3.6*scale*unit),alpha:Float(max(0,min(1,alpha))))
        }
        func bar(_ i:Int,_ alpha:Double)->MiniTransportLayerFrame {
            let move=pose.bar(i), p=point(-12.5+15*Double(i)+move.x,-17+move.y)
            let path=CGPath(roundedRect:CGRect(origin:p,size:CGSize(width:10*unit,height:34*unit)),
                            cornerWidth:3*unit,cornerHeight:3*unit,transform:nil)
            return .init(path:path,lineWidth:0,alpha:Float(max(0,min(1,alpha))))
        }
        switch kind {
        case .previous,.next:
            let forward=kind == .next
            let arrows=(0..<2).map { i -> MiniTransportLayerFrame in
                let move=pose.arrow(forward ? 1-i : i,forward:forward,grouped:cue?.grouped == true)
                return triangle(-12+24*Double(i)+move.x,move.y,0.83*move.scale,forward ? 1 : -1,1)
            }
            return arrows+[bar(0,0),bar(1,0)]
        case .toggle:
            let hidden=triangle(0,0,1,1,0)
            if time >= 0,time < MiniTransportGlyphPose.duration,
               let wasPlaying=cue?.wasPlaying,wasPlaying != playing {
                let q=pose.crossfade
                if playing {
                    return [triangle(1-3*q,3*q,1-0.5*q,1,1-q),hidden,bar(0,q),bar(1,q)]
                }
                return [triangle(1,pose.centerY,pose.centerScale,1,q),hidden,bar(0,1-q),bar(1,1-q)]
            }
            if playing { return [triangle(1,pose.centerY,pose.centerScale,1,0),hidden,bar(0,1),bar(1,1)] }
            return [triangle(1,pose.centerY,pose.centerScale,1,1),hidden,bar(0,0),bar(1,0)]
        }
    }
}

/// Cache complete, immutable Core Animation tracks, not only the raw path
/// samples. Each tap can then install the existing curve at its event time
/// without trimming and re-boxing hundreds of control points on the main thread.
@MainActor
private enum MiniTransportNativeCurveCache {
    private struct Key:Hashable {
        let kind:MiniTransportNativeKind
        let size:CGFloat
        let grouped:Bool
        let playing:Bool
        let wasPlaying:Bool?
    }
    struct Tracks {
        let path:CAKeyframeAnimation?
        let width:CAKeyframeAnimation?
        let opacity:CAKeyframeAnimation?
    }
    struct Plan {
        let tracks:[Tracks]
        let rest:[MiniTransportLayerFrame]
    }
    private static var cache:[Key:Plan]=[:]
    private static var restCache:[Key:[MiniTransportLayerFrame]]=[:]
    private static let times=(0...MiniTransportNativeGeometry.controls).map {
        NSNumber(value:Double($0)/Double(MiniTransportNativeGeometry.controls))
    }
    private static func key(kind:MiniTransportNativeKind,size:CGFloat,cue:MiniTransportMotionCue?,playing:Bool)->Key {
        let toggle=kind == .toggle
        return .init(kind:kind,size:size,grouped:!toggle && cue?.grouped == true,
                     playing:toggle && playing,wasPlaying:toggle ? cue?.wasPlaying:nil)
    }
    static func rest(kind:MiniTransportNativeKind,size:CGFloat,playing:Bool)->[MiniTransportLayerFrame] {
        let k=key(kind:kind,size:size,cue:nil,playing:playing)
        if let hit=restCache[k] {return hit}
        let value=MiniTransportNativeGeometry.frames(kind:kind,size:size,cue:nil,playing:playing,time:-1)
        if restCache.count>=64 {restCache.removeAll(keepingCapacity:true)}
        restCache[k]=value
        return value
    }
    private static func template(_ path:String,_ values:[Any])->CAKeyframeAnimation {
        let a=CAKeyframeAnimation(keyPath:path)
        a.values=values;a.keyTimes=times;a.duration=AppTabMotionTiming.duration
        a.calculationMode = .linear
        return a
    }
    static func plan(kind:MiniTransportNativeKind,size:CGFloat,cue:MiniTransportMotionCue,playing:Bool)->Plan {
        let k=key(kind:kind,size:size,cue:cue,playing:playing)
        if let hit=cache[k] {return hit}
        let frames=(0...MiniTransportNativeGeometry.controls).map { i in
            MiniTransportNativeGeometry.frames(kind:kind,size:size,cue:cue,playing:playing,
                  time:MiniTransportGlyphPose.duration*Double(i)/Double(MiniTransportNativeGeometry.controls))
        }
        let settled=rest(kind:kind,size:size,playing:playing)
        let tracks=settled.indices.map { i -> Tracks in
            let samples=frames.map{$0[i]}
            guard settled[i].alpha>0 || samples.contains(where:{$0.alpha>0}) else {
                return .init(path:nil,width:nil,opacity:nil)
            }
            let widths=samples.map{$0.lineWidth},alphas=samples.map{$0.alpha}
            return .init(path:template("path",samples.map{$0.path}),
                         width:widths.allSatisfy{$0==widths[0]} ? nil : template("lineWidth",widths.map{NSNumber(value:Double($0))}),
                         opacity:alphas.allSatisfy{$0==alphas[0]} ? nil : template("opacity",alphas.map{NSNumber(value:$0)}))
        }
        let built=Plan(tracks:tracks,rest:settled)
        if cache.count>=64 {cache.removeAll(keepingCapacity:true)}
        cache[k]=built
        return built
    }
}

struct MiniTransportAnimatedGlyph: View {
    typealias Kind = MiniTransportNativeKind
    let kind: Kind
    let tint: Color
    let size: CGFloat
    let cue: MiniTransportMotionCue?
    var playing = false
    var suspendsMotion = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        MiniTransportNativeSurface(kind:kind,tint:tint,size:size,cue:cue,playing:playing,
                                   suspended:suspendsMotion || reduceMotion || phase != .active)
            .frame(width:size+15,height:size+15)
            .accessibilityHidden(true)
    }
}

private struct MiniTransportNativeSurface: UIViewRepresentable {
    let kind: MiniTransportNativeKind
    let tint: Color
    let size: CGFloat
    let cue: MiniTransportMotionCue?
    let playing: Bool
    let suspended: Bool
    func makeUIView(context:Context)->MiniTransportNativeHost { .init(kind:kind,size:size) }
    func updateUIView(_ view:MiniTransportNativeHost,context:Context) {
        view.update(kind:kind,size:size,color:UIColor(tint),cue:cue,playing:playing,suspended:suspended)
    }
    static func dismantleUIView(_ view:MiniTransportNativeHost,coordinator:()) { view.stop() }
}

@MainActor
private final class MiniTransportNativeHost: UIView {
    private var kind:MiniTransportNativeKind
    private var size:CGFloat
    private let glyphs=(0..<4).map { _ in CAShapeLayer() }
    private var lastCue:MiniTransportMotionCue?
    private var interrupted:MiniTransportMotionCue?
    private var lastPlaying:Bool?
    private var lastActive:Bool?
    private var generation:UInt=0
    private var lastColor:UIColor?
    private var latest: (MiniTransportNativeKind,CGFloat,UIColor,MiniTransportMotionCue?,Bool,Bool)?
    init(kind:MiniTransportNativeKind,size:CGFloat) {
        self.kind=kind;self.size=size
        super.init(frame:.zero)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true
        for g in glyphs {
            g.lineCap = .round;g.lineJoin = .round
            layer.addSublayer(g)
        }
    }
    required init?(coder:NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        for g in glyphs { g.frame=bounds }
        CATransaction.commit()
    }
    func stop() { generation &+= 1;glyphs.forEach { $0.removeAllAnimations() } }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop();lastCue=nil;lastPlaying=nil;lastActive=nil }
        else if let u=latest { lastPlaying=nil;update(kind:u.0,size:u.1,color:u.2,cue:u.3,playing:u.4,suspended:u.5) }
    }
    override func traitCollectionDidChange(_ previousTraitCollection:UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.hasDifferentColorAppearance(comparedTo:traitCollection) != false,
              let u=latest else { return }
        // CA stores concrete colors. Re-resolve on theme change even if
        // neither the cue nor playback identity has changed.
        lastColor=nil
        update(kind:u.0,size:u.1,color:u.2,cue:u.3,playing:u.4,suspended:u.5)
    }
    func update(kind:MiniTransportNativeKind,size:CGFloat,color:UIColor,cue:MiniTransportMotionCue?,playing:Bool,suspended:Bool) {
        latest=(kind,size,color,cue,playing,suspended)
        let changed=kind != self.kind || size != self.size
        self.kind=kind;self.size=size
        let active = !suspended && window != nil
        let age=cue.map{max(0,Date().timeIntervalSince($0.date))} ?? .infinity
        let isCurrentCue=active && cue != nil && cue != interrupted && age < AppTabMotionTiming.duration
        // A toggle tap has an explicit visual target. Real intent may be
        // published just after the cue; that acknowledgement is not a
        // second animation. On expiry, reconcile to the actual icon state.
        let visualPlaying=kind == .toggle && (isCurrentCue ? cue?.wasPlaying.map{!$0} ?? playing : playing)
        let resolved=color.resolvedColor(with:traitCollection)
        let colorChanged=lastColor?.isEqual(resolved) != true
        let different=changed || lastCue != cue || lastPlaying != visualPlaying || lastActive != active
        guard different || colorChanged else {return}
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if colorChanged {
            lastColor=resolved
            for (i,g) in glyphs.enumerated() {
                g.fillColor=resolved.cgColor;g.strokeColor=i<2 ? resolved.cgColor : nil
            }
        }
        guard different else{return}
        lastCue=cue;lastPlaying=visualPlaying;lastActive=active
        if suspended {interrupted=cue}
        guard isCurrentCue,let cue else {
            stop()
            apply(MiniTransportNativeCurveCache.rest(kind:kind,size:size,playing:visualPlaying))
            return
        }
        let plan=MiniTransportNativeCurveCache.plan(kind:kind,size:size,cue:cue,playing:visualPlaying)
        generation &+= 1
        let current=generation
        // A single compositor time for every layer. Replacing a same-key
        // CA animation is the system's interruption behavior.
        let clock = CACurrentMediaTime()
        let beginning=clock-age
        // Retarget from the compositor's current geometry on rapid taps.
        // Idle taps still install the identical precompiled approved template.
        let old: [MiniTransportLayerFrame?] = glyphs.map { g in
            guard !changed, g.animationKeys()?.contains(where: { $0.hasPrefix("mini.") }) == true,
                  let p = g.presentation(), let path = p.path else { return nil }
            return .init(path: path, lineWidth: p.lineWidth, alpha: p.opacity)
        }
        apply(plan.rest)
        for (i,g) in glyphs.enumerated() {
            let tracks=plan.tracks[i]
            install(g,key:"path",template:tracks.path,beginning:beginning,from:old[i]?.path,to:plan.rest[i].path,clock:clock)
            install(g,key:"lineWidth",template:tracks.width,beginning:beginning,from:old[i].map { NSNumber(value:Double($0.lineWidth)) },to:NSNumber(value:Double(plan.rest[i].lineWidth)),clock:clock)
            install(g,key:"opacity",template:tracks.opacity,beginning:beginning,from:old[i].map { NSNumber(value:$0.alpha) },to:NSNumber(value:plan.rest[i].alpha),clock:clock)
        }
        if kind == .toggle {
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self,self.generation==current,self.window != nil,
                          let latest=self.latest,!latest.5,self.lastPlaying != latest.4 else{return}
                    self.lastPlaying=latest.4
                    CATransaction.begin();CATransaction.setDisableActions(true)
                    self.apply(MiniTransportNativeCurveCache.rest(kind:.toggle,size:self.size,playing:latest.4))
                    CATransaction.commit()
                }
            }
        }
    }

    private func apply(_ frames:[MiniTransportLayerFrame]) {
        for (g,f) in zip(glyphs,frames) { g.path=f.path;g.lineWidth=f.lineWidth;g.opacity=f.alpha }
    }
    private func install(_ layer:CAShapeLayer,key:String,template:CAKeyframeAnimation?,beginning:CFTimeInterval,
                         from:Any?,to:Any,clock:CFTimeInterval) {
        let name="mini."+key
        let age = max(0, clock-beginning)
        let remaining = AppTabMotionTiming.duration-age
        if let from, remaining > 0 {
            // A bounded bridge uses the existing cached control points. No
            // per-frame path generation and no second display clock.
            if let template, let values=template.values, let times=template.keyTimes,
               let animation=template.copy() as? CAKeyframeAnimation,
               let first=times.firstIndex(where:{ $0.doubleValue*template.duration >= age+min(0.105,remaining*0.55) }) {
                animation.values = [from]+Array(values[first...])
                animation.keyTimes = [NSNumber(value:0)] + times[first...].map {
                    NSNumber(value:min(1,max(0,($0.doubleValue*template.duration-age)/remaining)))
                }
                animation.duration=remaining
                animation.beginTime=layer.convertTime(clock,from:nil)
                layer.add(animation,forKey:name)
            } else {
                let a=CABasicAnimation(keyPath:key)
                a.fromValue=from; a.toValue=to
                a.duration=min(0.105,remaining)
                a.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
                a.beginTime=layer.convertTime(clock,from:nil)
                layer.add(a,forKey:name)
            }
            return
        }
        guard let template,let animation=template.copy() as? CAKeyframeAnimation else {
            if layer.animation(forKey:name) != nil {layer.removeAnimation(forKey:name)}
            return
        }
        animation.beginTime=layer.convertTime(beginning,from:nil)
        layer.add(animation,forKey:name)
    }
}
#endif
