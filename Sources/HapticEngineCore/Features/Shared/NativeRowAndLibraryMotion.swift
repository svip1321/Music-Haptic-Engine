#if os(iOS) || NATIVE_MOTION_TEST
import Foundation
import CoreGraphics
import QuartzCore

/// Path samples describe a continuous curve for Core Animation interpolation.
/// They are not display frames or a display refresh-rate setting.
enum NativeLibraryGlyphKind: String, CaseIterable {
    case icloud, clock, download = "arrow.down", more = "ellipsis", star
}

struct NativeLibraryGlyphFrame {
    let paths: [CGPath]
    let maskTransform: CGAffineTransform
}

enum NativeLibraryGlyphGeometry {
    static let extent: CGFloat = 36
    static let segments = 72

    static func cloudPath(_ motion: LibraryShortcutMotion) -> CGPath {
        func p(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: 18 + ((x-534)*0.122*motion.cloudStretch+motion.cloudX)*0.33,
                    y: 18 + ((y-543)*0.122/motion.cloudStretch+motion.cloudY)*0.33)
        }
        let c = CGMutablePath()
        c.move(to: p(360,733))
        c.addCurve(to: p(244,626), control1: p(296,734), control2: p(244,687))
        c.addCurve(to: p(333,513), control1: p(244,571), control2: p(278,533))
        c.addCurve(to: p(479,393), control1: p(347,443), control2: p(408,393))
        c.addCurve(to: p(615,476), control1: p(539,393), control2: p(592,424))
        c.addCurve(to: p(756,607), control1: p(696,472), control2: p(756,532))
        c.addCurve(to: p(639,733), control1: p(756,677), control2: p(706,732))
        c.addLine(to: p(360,733))
        c.closeSubpath()
        return c
    }

    static func inverseCloudMask(weight: Double) -> CGPath {
        let path = cloudPath(.init(elapsed: -1))
        let stroke = path.copy(strokingWithWidth: 2 * (5.6 * weight / 2 + 1.35) * 0.33,
                               lineCap: .round, lineJoin: .round, miterLimit: 10)
        let solid = path.union(stroke)
        let mask = CGMutablePath()
        mask.addRect(CGRect(x: -100, y: -100, width: 236, height: 236))
        mask.addPath(solid)
        return mask
    }

    static func frame(_ kind: NativeLibraryGlyphKind, elapsed: Double, weight: Double) -> NativeLibraryGlyphFrame {
        let pose = LibraryShortcutMotion(elapsed: elapsed), scale = 0.33
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: 18 + x * scale, y: 18 + y * scale) }
        func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> CGPath {
            let c = p(x,y)
            return CGPath(ellipseIn: CGRect(x:c.x-rx*scale,y:c.y-ry*scale,width:2*rx*scale,height:2*ry*scale),transform:nil)
        }
        func line(_ points: [CGPoint], close: Bool = false) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points)
            if close { path.closeSubpath() }
            return path
        }
        switch kind {
        case .icloud:
            let sx = pose.cloudStretch, sy = 1 / sx
            let shift = CGAffineTransform(a:sx,b:0,c:0,d:sy,
                                          tx:18*(1-sx)+pose.cloudX*scale,
                                          ty:18*(1-sy)+pose.cloudY*scale)
            return .init(paths:[
                oval((696-534)*0.122+pose.sunX,(480-543)*0.122+pose.sunY,127*0.122,127*0.122),
                cloudPath(pose)
            ],maskTransform:shift)
        case .clock:
            return .init(paths:[
                oval(0,0,26-pose.clockRecoil,26+1.2*pose.clockRecoil),
                line([p(16*sin(pose.minute),-16*cos(pose.minute)),p(0,0),p(-13*cos(pose.hour),-13*sin(pose.hour))])
            ],maskTransform:.identity)
        case .download:
            let tip = 23+pose.arrowY, wing = 18.2+6*(1-pose.arrowStretch)
            return .init(paths:[line([p(0,-23+0.65*pose.arrowY),p(0,tip)]),
                                line([p(-wing,tip-18*pose.arrowStretch),p(0,tip),p(wing,tip-18*pose.arrowStretch)])],
                         maskTransform:.identity)
        case .star:
            let points=(0..<10).map { i in
                let angle=pose.starTilt-Double.pi/2+Double(i)*Double.pi/5
                let r=(i.isMultiple(of:2) ? 26.0:11.7)*pose.starScale
                return p(r*cos(angle)/sqrt(pose.starSquash),pose.starLift+r*sin(angle)*pose.starSquash)
            }
            return .init(paths:[line(points,close:true)],maskTransform:.identity)
        case .more:
            let dots=(0..<3).map { i in
                let d=pose.dot(i),r=d.radius*(1+(weight-1)*(0.12/0.22))
                return oval(d.x,d.y,r,r)
            }
            return .init(paths:dots,maskTransform:.identity)
        }
    }

    static func frames(_ kind: NativeLibraryGlyphKind, weight: Double) -> [NativeLibraryGlyphFrame] {
        (0...segments).map { frame(kind, elapsed: Double($0)/Double(segments)*LibraryShortcutMotion.duration, weight: weight) }
    }
}

enum NativeRowBadgeGeometry {
    static let period: Double = 2.4
    static let segments = 72
    static func ringPath(diameter: Double) -> CGPath {
        CGPath(ellipseIn: CGRect(x:(20-diameter)/2,y:(20-diameter)/2,width:diameter,height:diameter),transform:nil)
    }
    struct SingingPose {
        let micWave: Double
        let sparkleWave: Double
    }
    static func singing(at phase: Double) -> SingingPose {
        .init(micWave:(1-cos((phase-0.08)*Double.pi*2))/2,
              sparkleWave:(1-cos((phase-0.23)*Double.pi*2))/2)
    }
}
#endif

import UIKit
import SwiftUI

@MainActor
private enum NativeLayerCurve {
    private static let standardKeyTimes = (0...NativeRowBadgeGeometry.segments).map {
        NSNumber(value: Double($0) / Double(NativeRowBadgeGeometry.segments))
    }
    static func set(_ layer: CALayer, key: String, values: [Any], duration: Double, repeats: Bool = false, phase: Double = 0,
                    keyTimes: [NSNumber]? = nil, mediaTime: CFTimeInterval? = nil) {
        guard values.count > 1, duration > 0 else { return }
        let anim=CAKeyframeAnimation(keyPath:key)
        anim.values=values
        anim.keyTimes=keyTimes ?? (values.count == standardKeyTimes.count ? standardKeyTimes :
            values.indices.map { NSNumber(value:Double($0)/Double(values.count-1)) })
        anim.calculationMode = .linear
        anim.duration=duration
        anim.repeatCount=repeats ? .infinity : 0
        anim.beginTime=layer.convertTime(mediaTime ?? CACurrentMediaTime(),from:nil)-phase*duration
        layer.add(anim,forKey:"music."+key)
    }
    static func shape() -> CAShapeLayer {
        let l=CAShapeLayer()
        l.fillColor=nil
        l.lineCap = .round
        l.lineJoin = .round
        return l
    }
    static func sampled<T>(_ count:Int=NativeRowBadgeGeometry.segments,_ f:(Double)->T)->[T] {
        (0...count).map { f(Double($0)/Double(count)) }
    }
}

struct LibraryNativeShortcutGlyph: UIViewRepresentable {
    let kind: NativeLibraryGlyphKind
    let pulse: Date?
    var strokeWeight: Double = 1.22
    var synchronized = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    func makeUIView(context:Context)->LibraryNativeShortcutHost { .init(kind:kind,weight:strokeWeight) }
    func updateUIView(_ view:LibraryNativeShortcutHost,context:Context) {
        view.update(pulse:pulse,color: UIColor.label.resolvedColor(with:UITraitCollection(userInterfaceStyle:scheme == .dark ? .dark:.light)),
                    active:!reduceMotion && scenePhase != .background,synchronized:synchronized)
    }
    static func dismantleUIView(_ view:LibraryNativeShortcutHost,coordinator:()) { view.stop() }
}

@MainActor
final class LibraryNativeShortcutHost:UIView {
    private let kind:NativeLibraryGlyphKind
    private let weight:Double
    private let glyphs:[CAShapeLayer]
    private let maskLayer=CAShapeLayer()
    private var lastPulse:Date?
    private var requestedPulse:Date?
    private var requestedActive=false
    private var synchronized=false
    private var appliedColor:UIColor?
    private static var frames:[String:[NativeLibraryGlyphFrame]] = [:]
    private let samples:[NativeLibraryGlyphFrame]
    private let pathSeries:[[CGPath]]
    private let maskSeries:[NSValue]

    init(kind:NativeLibraryGlyphKind,weight:Double) {
        self.kind=kind
        self.weight=weight
        let key="\(kind.rawValue):\(weight)"
        let stored:[NativeLibraryGlyphFrame]
        if let cached=Self.frames[key] { stored=cached } else {
            stored=NativeLibraryGlyphGeometry.frames(kind,weight:weight)
            Self.frames[key]=stored
        }
        samples=stored
        pathSeries=stored[0].paths.indices.map { i in stored.map { $0.paths[i] } }
        maskSeries=kind == .icloud ? stored.map { NSValue(caTransform3D:CATransform3DMakeAffineTransform($0.maskTransform)) } : []
        glyphs=stored[0].paths.map { _ in NativeLayerCurve.shape() }
        super.init(frame:.zero)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
        for g in glyphs {
            g.frame=CGRect(x:0,y:0,width:36,height:36)
            layer.addSublayer(g)
        }
        if kind == .icloud {
            maskLayer.frame=CGRect(x:0,y:0,width:36,height:36)
            maskLayer.anchorPoint = .zero
            maskLayer.position = .zero
            maskLayer.path=NativeLibraryGlyphGeometry.inverseCloudMask(weight:weight)
            maskLayer.fillRule = .evenOdd
            maskLayer.fillColor=UIColor.white.cgColor
            glyphs[0].mask=maskLayer
        }
        reset()
    }
    required init?(coder:NSCoder) { nil }

    private func reset() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let rest = NativeLibraryGlyphGeometry.frame(kind,elapsed:-1,weight:weight)
        for (g,path) in zip(glyphs,rest.paths) { g.path=path }
        maskLayer.setAffineTransform(rest.maskTransform)
        CATransaction.commit()
    }
    func stop() {
        glyphs.forEach { $0.removeAllAnimations() }
        maskLayer.removeAllAnimations()
        reset()
    }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { stop() } else { startIfNeeded() } }

    func update(pulse:Date?,color:UIColor,active:Bool,synchronized:Bool) {
        self.synchronized=synchronized
        if appliedColor?.isEqual(color) != true {
            appliedColor=color
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for (i,g) in glyphs.enumerated() {
                let filled = kind == .more || (kind == .icloud && i == 0)
                g.fillColor=filled ? color.cgColor : nil
                g.strokeColor=filled ? nil : color.cgColor
                let width:Double = kind == .download ? 6 : (kind == .clock ? 5.3 : 5.6)
                g.lineWidth=width*0.33*weight
            }
            CATransaction.commit()
        }
        requestedPulse=pulse;requestedActive=active
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard requestedActive else { lastPulse=requestedPulse;stop();return }
        guard let pulse=requestedPulse,pulse != lastPulse,window != nil else { return }
        lastPulse=pulse
        let age=max(0,Date().timeIntervalSince(pulse))
        guard age<0.32 else { return }
        let duration=synchronized ? AppTabMotionTiming.duration-age : LibraryShortcutMotion.duration
        // Use the system's keyed animation replacement. Each real tap
        // replays the original motion without custom path/transform splicing.
        CATransaction.begin();CATransaction.setDisableActions(true)
        let mediaTime=CACurrentMediaTime()
        for (i,g) in glyphs.enumerated() {
            NativeLayerCurve.set(g,key:"path",values:pathSeries[i],duration:duration,mediaTime:mediaTime)
        }
        if kind == .icloud {
            NativeLayerCurve.set(maskLayer,key:"transform",values:maskSeries,duration:duration,mediaTime:mediaTime)
        }
        CATransaction.commit()
    }
}

struct LibraryNativeGearGlyph: UIViewRepresentable {
    @Environment(\.appThemePalette) private var appThemePalette
    let pulse:Date?
    var synchronized=false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    func makeUIView(context:Context)->LibraryNativeGearHost { .init() }
    func updateUIView(_ view:LibraryNativeGearHost,context:Context) {
        view.update(pulse:pulse,color:UIColor(appThemePalette.accent),active:!reduceMotion && scenePhase != .background,synchronized:synchronized)
    }
    static func dismantleUIView(_ view:LibraryNativeGearHost,coordinator:()) { view.stop() }
}

@MainActor
final class LibraryNativeGearHost:UIView {
    private let outline=NativeLayerCurve.shape(), inner=NativeLayerCurve.shape()
    private var motion=SettingsGearMotion()
    // Inner-ring shape depends only on normalized phase, never on the
    // cumulative gear angle, tint, tap count or actual duration.
    private static let cachedInnerPaths:[CGPath] = {
        let start=Date(timeIntervalSinceReferenceDate:0)
        var curve=SettingsGearMotion()
        curve.tap(at:start)
        return NativeLayerCurve.sampled { t in
            let r=3.15*curve.innerScale(at:start.addingTimeInterval(t*SettingsGearMotion.duration))
            return CGPath(ellipseIn:CGRect(x:12-r,y:12-r,width:2*r,height:2*r),transform:nil)
        }
    }()
    private let innerPaths:[CGPath] = LibraryNativeGearHost.cachedInnerPaths
    private var synchronized=false
    private var lastPulse:Date?
    private var requestedPulse:Date?
    private var requestedActive=false
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
        for g in [outline,inner] { g.frame=CGRect(x:0,y:0,width:24,height:24);g.lineWidth=1.6;layer.addSublayer(g) }
        outline.path=LibrarySettingsGearGlyph.outline(center:CGPoint(x:12,y:12),heading:0).cgPath
        inner.path=CGPath(ellipseIn:CGRect(x:8.85,y:8.85,width:6.3,height:6.3),transform:nil)
    }
    required init?(coder:NSCoder) { nil }
    func stop() { outline.removeAllAnimations();inner.removeAllAnimations() }
    override func didMoveToWindow() { super.didMoveToWindow();if window == nil { stop() } else { startIfNeeded() } }
    func update(pulse:Date?,color:UIColor,active:Bool,synchronized:Bool) {
        self.synchronized=synchronized
        CATransaction.begin();CATransaction.setDisableActions(true)
        outline.strokeColor=color.cgColor;inner.strokeColor=color.cgColor
        CATransaction.commit()
        requestedPulse=pulse;requestedActive=active
        startIfNeeded()
    }
    private func startIfNeeded() {
        guard requestedActive else { lastPulse=requestedPulse;stop();return }
        guard let pulse=requestedPulse,pulse != lastPulse,window != nil else { return }
        lastPulse=pulse
        let now=Date(),age=max(0,Date().timeIntervalSince(pulse))
        guard age<0.32 else { return }
        let duration=synchronized ? AppTabMotionTiming.duration-age : SettingsGearMotion.duration
        motion.tap(at:now,duration:duration)
        let turn=NativeLayerCurve.sampled { t in motion.angle(at:now.addingTimeInterval(t*duration))*Double.pi/180 }
        CATransaction.begin();CATransaction.setDisableActions(true)
        outline.setAffineTransform(CGAffineTransform(rotationAngle:motion.target*Double.pi/180))
        inner.path=innerPaths.last
        let mediaTime=CACurrentMediaTime()
        NativeLayerCurve.set(outline,key:"transform.rotation.z",values:turn,duration:duration,mediaTime:mediaTime)
        NativeLayerCurve.set(inner,key:"path",values:innerPaths,duration:duration,mediaTime:mediaTime)
        CATransaction.commit()
    }
}

struct NativeAlignmentBreathingRings: UIViewRepresentable {
    let color:UIColor
    let active:Bool
    let phase:Double
    func makeUIView(context:Context)->NativeAlignmentRingHost { .init() }
    func updateUIView(_ view:NativeAlignmentRingHost,context:Context) { view.update(color:color,active:active,phase:phase) }
    static func dismantleUIView(_ view:NativeAlignmentRingHost,coordinator:()) { view.stop() }
}

@MainActor
final class NativeAlignmentRingHost:UIView {
    private let ringLayers=[NativeLayerCurve.shape(),NativeLayerCurve.shape(),NativeLayerCurve.shape()]
    private static let paths = (0..<3).map { i in
        NativeLayerCurve.sampled { p in NativeRowBadgeGeometry.ringPath(diameter:MusicAlignmentBadgePulse.rings(at:p)[i].diameter) }
    }
    private static let alphas = (0..<3).map { i in
        NativeLayerCurve.sampled { p in MusicAlignmentBadgePulse.rings(at:p)[i].opacity }
    }
    private var active=false
    private var phase=0.0
    private var looping=false
    private var ink:UIColor?
    private var sourceInk:UIColor?
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
        for g in ringLayers { g.frame=CGRect(x:0,y:0,width:20,height:20);g.lineWidth=0.95;layer.addSublayer(g) }
    }
    required init?(coder:NSCoder) { nil }
    override func didMoveToWindow() { super.didMoveToWindow();if window == nil { stop() } else { configure() } }
    func stop() { ringLayers.forEach { $0.removeAllAnimations() };looping=false }
    func update(color:UIColor,active:Bool,phase:Double) {
        self.active=active;self.phase=phase
        sourceInk=color
        applyInk(color)
        configure()
    }
    override func traitCollectionDidChange(_ previousTraitCollection:UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let sourceInk {applyInk(sourceInk)}
    }
    private func applyInk(_ color:UIColor) {
        let resolved=color.resolvedColor(with:traitCollection)
        guard ink != resolved else{return}
        ink=resolved
        CATransaction.begin();CATransaction.setDisableActions(true)
        ringLayers.forEach{$0.strokeColor=resolved.cgColor}
        CATransaction.commit()
        // Do not restart paths or opacity loops on color changes.
    }
    private func configure() {
        guard active,window != nil else {
            stop();let values=MusicAlignmentBadgePulse.rings(at:phase)
            CATransaction.begin();CATransaction.setDisableActions(true)
            for (g,v) in zip(ringLayers,values) { g.path=NativeRowBadgeGeometry.ringPath(diameter:v.diameter);g.opacity=Float(v.opacity) }
            CATransaction.commit()
            return
        }
        guard !looping else { return }; looping=true
        CATransaction.begin();CATransaction.setDisableActions(true)
        let mediaTime=CACurrentMediaTime()
        for (i,g) in ringLayers.enumerated() {
            g.path=Self.paths[i][0];g.opacity=Float(Self.alphas[i][0])
            NativeLayerCurve.set(g,key:"path",values:Self.paths[i],duration:NativeRowBadgeGeometry.period,repeats:true,phase:phase,mediaTime:mediaTime)
            NativeLayerCurve.set(g,key:"opacity",values:Self.alphas[i],duration:NativeRowBadgeGeometry.period,repeats:true,phase:phase,mediaTime:mediaTime)
        }
        CATransaction.commit()
    }
}

struct NativeAlignmentSingingGlyph: UIViewRepresentable {
    let color:UIColor
    let active:Bool
    let phase:Double
    func makeUIView(context:Context)->NativeAlignmentSingingHost { .init() }
    func updateUIView(_ view:NativeAlignmentSingingHost,context:Context) { view.update(color:color,active:active,phase:phase) }
    static func dismantleUIView(_ view:NativeAlignmentSingingHost,coordinator:()) { view.stop() }
}

@MainActor
final class NativeAlignmentSingingHost:UIView {
    private let mic=CALayer(), sparkle=CALayer()
    private var active=false,looping=false
    private var phase=0.0
    private var ink:UIColor?
    private static var images: [String:(CGImage,CGSize)] = [:]
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true
        for l in [mic,sparkle] { layer.addSublayer(l) }
    }
    required init?(coder:NSCoder) { nil }
    override func didMoveToWindow() { super.didMoveToWindow();if window == nil { stop() } else { configure() } }
    func stop() { mic.removeAllAnimations();sparkle.removeAllAnimations();looping=false }
    private static func symbol(_ name:String,size:CGFloat,color:UIColor)->(CGImage,CGSize)? {
        let key="\(name):\(size):\(color.description)"
        if let found=images[key] { return found }
        guard let symbol=UIImage(systemName:name,withConfiguration:UIImage.SymbolConfiguration(pointSize:size,weight:.semibold))?
            .withTintColor(color,renderingMode:.alwaysOriginal) else { return nil }
        let renderer=UIGraphicsImageRenderer(size:symbol.size)
        guard let image=renderer.image(actions:{_ in symbol.draw(at:.zero)}).cgImage else { return nil }
        let result=(image,symbol.size);images[key]=result;return result
    }
    func update(color:UIColor,active:Bool,phase:Double) {
        self.active=active;self.phase=phase
        if ink != color {
            ink=color
            CATransaction.begin();CATransaction.setDisableActions(true)
            if let (img,size)=Self.symbol("mic.fill",size:12,color:color) { mic.contents=img;mic.bounds=CGRect(origin:.zero,size:size) }
            if let (img,size)=Self.symbol("sparkle",size:6,color:color) { sparkle.contents=img;sparkle.bounds=CGRect(origin:.zero,size:size) }
            CATransaction.commit()
        }
        configure()
    }
    // These tracks are independent of a row's track ID, tint, and clock
    // phase. Allocate once for all badges, not on each scroll/remount.
    private static let series:[(transforms:[NSValue],positions:[NSValue],opacities:[Double])] = {
        let samples=NativeLayerCurve.sampled { pose($0) }
        return (0..<2).map { i in
            (samples.map{NSValue(caTransform3D:$0[i].0)},
             samples.map{NSValue(cgPoint:$0[i].1)},
             samples.map{$0[i].2})
        }
    }()
    private static func pose(_ p:Double) -> [(CATransform3D,CGPoint,Double)] {
        let v=NativeRowBadgeGeometry.singing(at:p)
        let m=v.micWave,s=v.sparkleWave
        let mt=CGAffineTransform(rotationAngle:(38-7*m)*Double.pi/180).scaledBy(x:0.94+0.13*m,y:0.94+0.13*m)
        let st=CGAffineTransform(rotationAngle:-8*s*Double.pi/180).scaledBy(x:0.8+0.32*s,y:0.8+0.32*s)
        return [(CATransform3DMakeAffineTransform(mt),CGPoint(x:7.5,y:11-1.4*m),0.72+0.28*m),
                (CATransform3DMakeAffineTransform(st),CGPoint(x:13.5+0.5*s,y:5-1.1*s),0.62+0.38*s)]
    }
    private func apply(_ phase:Double) {
        CATransaction.begin();CATransaction.setDisableActions(true)
        for (l,p) in zip([mic,sparkle],Self.pose(phase)) { l.transform=p.0;l.position=p.1;l.opacity=Float(p.2) }
        CATransaction.commit()
    }
    private func configure() {
        guard active,window != nil else {stop();apply(phase);return}
        guard !looping else {return};looping=true
        apply(phase)
        let series=Self.series
        let mediaTime=CACurrentMediaTime()
        for (i,l) in [mic,sparkle].enumerated() {
            NativeLayerCurve.set(l,key:"transform",values:series[i].transforms,duration:NativeRowBadgeGeometry.period,repeats:true,phase:phase,mediaTime:mediaTime)
            NativeLayerCurve.set(l,key:"position",values:series[i].positions,duration:NativeRowBadgeGeometry.period,repeats:true,phase:phase,mediaTime:mediaTime)
            NativeLayerCurve.set(l,key:"opacity",values:series[i].opacities,duration:NativeRowBadgeGeometry.period,repeats:true,phase:phase,mediaTime:mediaTime)
        }
    }
}

struct NativeAlignmentProgressRing: UIViewRepresentable {
    let color:UIColor
    let motion:MusicAlignmentProgressMotion
    let active:Bool
    func makeUIView(context:Context)->NativeAlignmentProgressHost { .init() }
    func updateUIView(_ view:NativeAlignmentProgressHost,context:Context) { view.update(color:color,motion:motion,active:active) }
    static func dismantleUIView(_ view:NativeAlignmentProgressHost,coordinator:()) { view.stop() }
}

@MainActor
final class NativeAlignmentProgressHost:UIView {
    let backgroundRing=NativeLayerCurve.shape(),foregroundRing=NativeLayerCurve.shape()
    private var lastMotion:MusicAlignmentProgressMotion?
    private var lastActive=false
    private var ink:UIColor?
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true
        let path=CGMutablePath()
        path.addArc(center:CGPoint(x:10,y:10),radius:8.5,startAngle:-.pi/2,endAngle:3 * .pi/2,clockwise:false)
        for l in [backgroundRing,foregroundRing] { l.frame=CGRect(x:0,y:0,width:20,height:20);l.path=path;l.lineWidth=3;l.lineCap = .butt;layer.addSublayer(l) }
    }
    required init?(coder:NSCoder) { nil }
    func stop(){foregroundRing.removeAllAnimations()}
    override func didMoveToWindow(){
        super.didMoveToWindow()
        // A view can be configured while detached and remounted without
        // another SwiftUI update. Resume the original remaining trajectory.
        if window == nil {stop()} else {render()}
    }
    func update(color:UIColor,motion:MusicAlignmentProgressMotion,active:Bool) {
        if ink != color {
            ink=color
            CATransaction.begin();CATransaction.setDisableActions(true)
            backgroundRing.strokeColor=color.withAlphaComponent(0.18).cgColor;foregroundRing.strokeColor=color.cgColor
            CATransaction.commit()
        }
        guard lastMotion != motion || lastActive != active else {return}
        lastMotion=motion;lastActive=active
        render()
    }
    private func render() {
        guard let motion=lastMotion else {return}
        let active=lastActive && window != nil
        let now=Date().timeIntervalSinceReferenceDate
        let remaining=motion.remaining(at:now)
        stop()
        CATransaction.begin();CATransaction.setDisableActions(true)
        foregroundRing.strokeEnd=active ? motion.target : motion.value(at:now)
        if active && remaining>0 {
            NativeLayerCurve.set(foregroundRing,key:"strokeEnd",values:NativeLayerCurve.sampled { motion.value(at:now+$0*remaining) },duration:remaining)
        }
        CATransaction.commit()
    }
}


/// The home badge shares a fixed slot regardless of the job state. The
/// authored page pulse targets the parent content layer, never its breathing,
/// sparkle or progress sublayers; neither operation changes the row layout.
enum NativeAlignmentSlotKind: Equatable {case hidden,queued,progress,singing,breathing}

@available(iOS 17,*)
@MainActor
final class NativeAlignmentSlotRelay {
    weak var host:NativeAlignmentSlotHost?
    func pulse(_ cue:AppPageElementCue,uptime:Double,offset:Double) {
        host?.pulse(cue,uptime:uptime,offset:offset)
    }
}

@available(iOS 17,*)
struct NativeAlignmentLinkedSlotSurface:UIViewRepresentable {
    let kind:NativeAlignmentSlotKind
    let color:UIColor
    let progress:MusicAlignmentProgressMotion
    let active:Bool
    let phase:Double
    let relay:NativeAlignmentSlotRelay
    func makeUIView(context:Context)->NativeAlignmentSlotHost {
        let v=NativeAlignmentSlotHost()
        relay.host=v
        return v
    }
    func updateUIView(_ view:NativeAlignmentSlotHost,context:Context) {
        relay.host=view
        view.update(kind:kind,color:color,progress:progress,active:active,phase:phase)
    }
    static func dismantleUIView(_ view:NativeAlignmentSlotHost,coordinator:()) {
        view.stopLinked()
        view.stopPayload()
    }
}

@available(iOS 17,*)
@MainActor
final class NativeAlignmentSlotHost:UIView {
    let contentHost=UIView()
    private(set) var payload:UIView?
    private(set) var kind:NativeAlignmentSlotKind = .hidden
    private var currentRun:AppPageRenderRun?
    private var lastDate:Date?
    var linkedLayer:CALayer {contentHost.layer}
    override init(frame:CGRect) {
        super.init(frame:frame)
        clipsToBounds=false
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
        contentHost.isUserInteractionEnabled=false
        contentHost.clipsToBounds=false
        addSubview(contentHost)
        NotificationCenter.default.addObserver(self,selector:#selector(resumeVisual),
            name:UIApplication.willEnterForegroundNotification,object:nil)
    }
    required init?(coder:NSCoder){nil}
    deinit{NotificationCenter.default.removeObserver(self)}
    override func layoutSubviews(){
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        // Never change UIView.frame on the actively transformed layer.
        linkedLayer.bounds=CGRect(origin:.zero,size:bounds.size)
        linkedLayer.position=CGPoint(x:bounds.midX,y:bounds.midY)
        positionPayload()
        CATransaction.commit()
    }
    private func positionPayload() {
        let width:CGFloat = kind == .singing ? 17:20
        let frame=CGRect(x:contentHost.bounds.midX-width/2,y:contentHost.bounds.midY-10,width:width,height:20)
        if payload?.frame != frame {payload?.frame=frame}
    }
    override func didMoveToWindow(){
        super.didMoveToWindow()
        if window == nil {stopLinked()}
        else {resumeVisual()}
    }
    func update(kind:NativeAlignmentSlotKind,color:UIColor,progress:MusicAlignmentProgressMotion,
                active:Bool,phase:Double) {
        if self.kind != kind {
            let previous=payload
            self.kind=kind
            // State changes replace only the payload, not the pulse layer or
            // the fixed 20-point slot. Preserve the old native inner tracks.
            switch kind {
            case .hidden: payload=nil
            case .queued: payload=NativeAlignmentQueuedHost()
            case .progress: payload=NativeAlignmentProgressHost()
            case .singing: payload=NativeAlignmentSingingHost()
            case .breathing: payload=NativeAlignmentRingHost()
            }
            CATransaction.begin();CATransaction.setDisableActions(true)
            if let payload {
                contentHost.addSubview(payload)
                positionPayload()
                if previous != nil && active && window != nil {
                    // Native payload-only reveal for a state change. The
                    // outer linked motion remains untouched.
                    let fade=CABasicAnimation(keyPath:"opacity")
                    fade.fromValue=0.0;fade.toValue=1.0;fade.duration=0.19
                    payload.layer.add(fade,forKey:"badge.stateReveal")
                }
            }
            previous?.removeFromSuperview()
            CATransaction.commit()
            if kind == .hidden {stopLinked()}
        }
        switch payload {
        case let v as NativeAlignmentQueuedHost:v.update(color:color)
        case let v as NativeAlignmentProgressHost:v.update(color:color,motion:progress,active:active)
        case let v as NativeAlignmentSingingHost:v.update(color:color,active:active,phase:phase)
        case let v as NativeAlignmentRingHost:v.update(color:color,active:active,phase:phase)
        default:break
        }
    }
    func pulse(_ cue:AppPageElementCue,uptime:Double,offset:Double) {
        guard kind != .hidden,let window,bounds.width>1,bounds.height>1,
              lastDate.map({cue.date>$0}) ?? true else{return}
        let rect=convert(bounds,to:window)
        let age=cue.batchAge ?? max(0,Date().timeIntervalSince(cue.date))
        guard let timing=AppTabMotionTiming.elementWindow(age:age,
            nominalDelay:AppPageElementKind.button.delay(frame:rect,viewport:cue.viewport)+offset) else{return}
        let plan=AppPageElementRun(date:cue.date,delay:timing.delay,remaining:timing.remaining,
            entering:cue.entering && age<0.14)
        let current=linkedLayer.presentation().map{ $0.affineTransform().mapBadgePose } ?? .init()
        let curve=AppPageCompiledCurve(kind:.button,run:plan,from:current)
        let run=AppPageRenderRun(date:cue.date,startedAt:uptime,origin:0,
            trajectory:.init(duration:plan.remaining,value:{curve.value($0)},nativeCaptionCurve:curve))
        lastDate=cue.date;currentRun=run
        let elapsed=max(0,ProcessInfo.processInfo.systemUptime-uptime)
        guard elapsed<run.duration else{stopLinked();return}
        AppPageNativeLayerAnimation.apply(run:run,curve:curve,to:linkedLayer,
            age:elapsed,media:CACurrentMediaTime(),rotates:false)
    }
    @objc private func resumeVisual() {
        guard let run=currentRun,let curve=run.trajectory.nativeCaptionCurve else{return}
        let elapsed=max(0,ProcessInfo.processInfo.systemUptime-run.startedAt)
        if elapsed>=run.duration {stopLinked()}
        else {AppPageNativeLayerAnimation.apply(run:run,curve:curve,to:linkedLayer,
            age:elapsed,media:CACurrentMediaTime(),rotates:false)}
    }
    func stopLinked() {
        CATransaction.begin();CATransaction.setDisableActions(true)
        linkedLayer.removeAnimation(forKey:"music.caption")
        linkedLayer.transform=CATransform3DIdentity
        CATransaction.commit()
        currentRun=nil
    }
    func stopPayload() {
        switch payload {
        case let v as NativeAlignmentProgressHost:v.stop()
        case let v as NativeAlignmentSingingHost:v.stop()
        case let v as NativeAlignmentRingHost:v.stop()
        default:break
        }
    }
}

@available(iOS 17,*)
private extension CGAffineTransform {
    var mapBadgePose:AppPageElementPose {.init(scale:Double(a),y:Double(ty))}
}

@available(iOS 17,*)
@MainActor
final class NativeAlignmentQueuedHost:UIView {
    private let ring=NativeLayerCurve.shape()
    private var ink:UIColor?
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
        ring.frame=CGRect(x:0,y:0,width:20,height:20)
        ring.path=CGPath(ellipseIn:CGRect(x:1,y:1,width:18,height:18),transform:nil)
        ring.lineWidth=2
        ring.lineDashPattern=[2,3]
        ring.lineCap = .butt
        layer.addSublayer(ring)
    }
    required init?(coder:NSCoder){nil}
    func update(color:UIColor) {
        let tint=color.withAlphaComponent(0.42)
        guard ink != tint else{return}
        ink=tint
        CATransaction.begin();CATransaction.setDisableActions(true)
        ring.strokeColor=tint.cgColor
        CATransaction.commit()
    }
}
