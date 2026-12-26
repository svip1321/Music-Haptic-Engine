import CoreText
import SwiftUI
import UIKit
import QuartzCore

struct MusicBedStrengthCards: View {
    @Binding var strength: Double
    let onSelect: (Double) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .body) private var labelHeight = 15.0
    @State private var pulses: [MusicHapticBedLevel: MusicBedPulse] = [:]

    private var selected: MusicHapticBedLevel { .nearest(strength) }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("律动触感强度").hapticSettingsInk()
            HStack(alignment: .top, spacing: 12) {
                ForEach(MusicHapticBedLevel.allCases, id: \.rawValue) { level in
                    artwork(level)
                        .accessibilityHidden(true)
                        .overlay {
                            MusicBedTapSurface(level: level, selected: level == selected) { select(level) }
                        }
                }
            }
            .appPageLinkedNativeCue { _,uptime in linkedPulse(at:uptime) }
        }
        .opacity(isEnabled ? 1 : 0.47)
        .onChange(of: isEnabled) { enabled in
            if !enabled { pulses = [:] }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
            // Keep inactive/active state out of the visual tree. Expired
            // pulses can be retired once without a no-op state write.
            guard !pulses.isEmpty else{return}
            let now=ProcessInfo.processInfo.systemUptime
            if pulses.values.allSatisfy({now-$0.start >= MusicBedNativeCurve.duration}) {pulses=[:]}
        }
        .onDisappear { pulses = [:] }
        .task(id:pulses[selected]?.start) {
            guard let start=pulses[selected]?.start else{return}
            do {try await Task.sleep(for:.milliseconds(900))} catch {return}
            guard pulses.values.allSatisfy({$0.start==start}) else{return}
            pulses=[:]
        }
    }

    private func artwork(_ level:MusicHapticBedLevel)->some View {
        let pulse=pulses[level]
        return MusicBedOptionMotion(level:level,selected:level==selected,pulse:pulse,
                                    labelHeight:labelHeight,reduceMotion:reduceMotion)
    }

    private func select(_ level: MusicHapticBedLevel) {
        guard isEnabled else { return }
        let previous = selected
        strength = level.rawValue
        onSelect(level.rawValue)
        guard !reduceMotion, UIApplication.shared.applicationState == .active else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A repeated tap still performs the original action. One active
        // same-selection pulse finishes; switching levels redirects from
        // presentation transforms without interrupting the original haptics.
        if previous == level, let old = pulses[level], now-old.start < 0.70 {return}
        setPulse(at:now,focus:level,previous:previous)
    }
    private func linkedPulse(at uptime:Double) {
        guard !reduceMotion,UIApplication.shared.applicationState == .active else{return}
        // Even visibly disabled cards participate in a page cue, but no
        // linked cue invokes the original selection or vibration action.
        guard pulses.values.allSatisfy({abs($0.start-uptime)>0.045}) else{return}
        setPulse(at:uptime,focus:selected,previous:nil)
    }
    private func setPulse(at uptime:Double,focus:MusicHapticBedLevel,previous:MusicHapticBedLevel?) {
        pulses=Dictionary(uniqueKeysWithValues:MusicHapticBedLevel.allCases.map { item in
            let active=item == focus
            let distance=abs(item.ringCount-focus.ringCount)
            let intensity:Double=active ? 1 : (item == previous || (previous == nil && distance==1)) ? 0.50 : 0.34
            return (item,MusicBedPulse(start:uptime,strength:intensity,
                                       delay:active ? 0 : 0.035+0.019*Double(distance)))
        })
    }
}

/// Uses the primary UIKit control action so the entire cell works inside a Form,
/// including tapping the selected item again and accessibility activation.
private struct MusicBedTapSurface: UIViewRepresentable {
    let level: MusicHapticBedLevel
    let selected: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.locale) private var appLocale

    final class Coordinator {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.isAccessibilityElement = true
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in coordinator?.action() },
                         for: .primaryActionTriggered)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = isEnabled
        button.accessibilityIdentifier = "musicBedLevel.\(level.ringCount)"
        button.accessibilityLabel = HapticL10n.raw(level.title,locale:appLocale)
        button.accessibilityValue = level.rawValue.formatted(.percent.precision(.fractionLength(0)).locale(appLocale))
        button.accessibilityTraits = selected ? [.button, .selected] : .button
    }
}

private struct MusicBedPulse: Equatable {
    let start:Double
    let strength:Double
    let delay:Double
}

private struct MusicBedOptionMotion:View {
    let level:MusicHapticBedLevel
    let selected:Bool
    let pulse:MusicBedPulse?
    let labelHeight:Double
    var reduceMotion=false
    @Environment(\.locale) private var appLocale
    var body:some View {
        let title=HapticL10n.raw(level.title,locale:appLocale)
        let glyph=MusicBedStrokeMotion.glyph(for:level,text:title)
        let desiredWidth=max(labelHeight+20,labelHeight*glyph.aspect+20)
        VStack(spacing:7) {
            RoundedRectangle(cornerRadius:15)
                .fill(Color(uiColor:.secondarySystemFill))
                .aspectRatio(1,contentMode:.fit)
                .overlay {
                    MusicBedRingsSurface(level:level,selected:selected,pulse:pulse,reduced:reduceMotion)
                        .allowsHitTesting(false)
                }
                .frame(maxHeight:86)
            GeometryReader { proxy in
                MusicBedLabelSurface(level:level,title:title,selected:selected,pulse:pulse,reduced:reduceMotion)
                    .frame(width:min(proxy.size.width,desiredWidth),height:labelHeight+11)
                    .frame(maxWidth:.infinity)
            }
            .frame(height:labelHeight+11)
            .accessibilityHidden(true)
        }
        .frame(maxWidth:.infinity)
        .contentShape(Rectangle())
    }
}

private enum MusicBedNativeCurve {
    // Continuous cubic pieces follow the approved inner-to-outer spring.
    // Core Animation interpolates time at the device's refresh rate.
    static let duration=0.88
    static func ease(_ x:Double)->Double {let t=min(1,max(0,x));return t*t*(3-2*t)}
    static func curve(_ time:Double,_ points:[(Double,Double)])->Double {
        guard time>0 else{return 0}
        var a=0.0,v=0.0
        for (b,q) in points {
            if time<=b {return v+(q-v)*ease((time-a)/(b-a))}
            a=b;v=q
        }
        return 0
    }
    static func ring(_ t:Double,index:Int,strength:Double,delay:Double)->(Double,Double,Double) {
        let x=t-delay-Double(index)*0.050
        let p=curve(x,[(0.075,-0.135),(0.235,0.205),(0.365,-0.034),(0.49,0.013),(0.625,0)])
        let dy=0.58*strength*curve(x,[(0.075,1),(0.235,-2.2),(0.365,0.55),(0.49,-0.18),(0.625,0)])
        return (1+strength*p*(0.91-0.10*Double(index)),1+strength*p*(1-0.13*Double(index)),dy)
    }
    static func letter(_ t:Double,index:Int,strength:Double,delay:Double)->Double {
        // Strokes/characters remain in their own horizontal slots, with
        // bounded offsets and a common baseline after the one-shot wave.
        let x=t-delay-0.025-Double(index)*0.012
        return 0.58*strength*curve(x,[(0.075,3),(0.225,-5.2),(0.35,0.92),(0.47,-0.27),(0.60,0)])
    }
    static func plate(_ t:Double,strength:Double,delay:Double)->Double {
        1+strength*curve(t-delay,[(0.08,-0.05),(0.24,0.035),(0.38,-0.008),(0.54,0)])
    }
    static func animate(_ layer:CALayer,key:String,age:Double,value:(Double)->Any) {
        let remaining=duration-age
        guard remaining>0 else{return}
        let count=64
        let a=CAKeyframeAnimation(keyPath:key)
        a.values=(0...count).map{value(age+remaining*Double($0)/Double(count))}
        a.keyTimes=(0...count).map{NSNumber(value:Double($0)/Double(count))}
        a.duration=remaining;a.calculationMode = .linear
        layer.add(a,forKey:"bed."+key)
    }
    static func tint(_ layer:CALayer,key:String,from:Any?,to:Any,duration:Double=0.16) {
        guard let from else{return}
        let a=CABasicAnimation(keyPath:key)
        a.fromValue=from;a.toValue=to;a.duration=duration
        a.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
        layer.add(a,forKey:"bed.tint."+key)
    }
    static func bridge(_ age:Double,_ t:Double)->Double { 1-ease((t-age)/0.13) }
    static func mix(_ before:Double,_ target:Double,_ weight:Double)->Double {
        before*weight+target*(1-weight)
    }
}

private struct MusicBedRingsSurface:UIViewRepresentable {
    @Environment(\.appThemePalette) private var appThemePalette
    let level:MusicHapticBedLevel
    let selected:Bool
    let pulse:MusicBedPulse?
    let reduced:Bool
    func makeUIView(context:Context)->MusicBedRingsHost {.init(count:level.ringCount)}
    func updateUIView(_ view:MusicBedRingsHost,context:Context){view.update(selected:selected,pulse:pulse,reduced:reduced,accent:appThemePalette.accent)}
    static func dismantleUIView(_ view:MusicBedRingsHost,coordinator:()){view.stop()}
}

@MainActor
private final class MusicBedRingsHost:UIView {
    private let rings:[CAShapeLayer]
    private var lastSelected:Bool?
    private var lastPulse:MusicBedPulse?
    private var lastReduced:Bool?
    init(count:Int){
        rings=(0..<count).map{_ in CAShapeLayer()}
        super.init(frame:.zero)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true
        for(i,ring) in rings.enumerated(){
            ring.fillColor=nil;ring.lineWidth=1.45+0.31*CGFloat(i)
            layer.addSublayer(ring)
        }
    }
    required init?(coder:NSCoder){nil}
    override func layoutSubviews(){
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        for(i,ring) in rings.enumerated(){
            let diameter=CGFloat(19+i*17)
            ring.bounds=CGRect(x:0,y:0,width:diameter,height:diameter)
            ring.position=CGPoint(x:bounds.midX,y:bounds.midY)
            ring.path=CGPath(ellipseIn:ring.bounds.insetBy(dx:ring.lineWidth/2,dy:ring.lineWidth/2),transform:nil)
        }
        CATransaction.commit()
    }
    func stop(){for ring in rings {ring.removeAllAnimations();ring.transform=CATransform3DIdentity}}
    func update(selected:Bool,pulse:MusicBedPulse?,reduced:Bool,accent:Color){
        let color=UIColor(selected ? accent:Color.secondary).resolvedColor(with:traitCollection)
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer{CATransaction.commit()}
        let selectionChanged=lastSelected != selected
        for(i,ring) in rings.enumerated(){
            let before=ring.presentation()
            let base=selected ? [0.43,0.69,1.0][i]:[0.40,0.52,0.64][i]
            let fromColor=before?.strokeColor ?? ring.strokeColor
            let fromAlpha=before?.opacity ?? ring.opacity
            ring.strokeColor=color.cgColor;ring.opacity=Float(base)
            if selectionChanged,lastSelected != nil {
                MusicBedNativeCurve.tint(ring,key:"strokeColor",from:fromColor,to:color.cgColor)
                MusicBedNativeCurve.tint(ring,key:"opacity",from:fromAlpha,to:Float(base))
            }
        }
        let changed=lastPulse != pulse || lastReduced != reduced
        lastSelected=selected;lastPulse=pulse;lastReduced=reduced
        guard changed else{return}
        let age=pulse.map{max(0,ProcessInfo.processInfo.systemUptime-$0.start)} ?? MusicBedNativeCurve.duration
        for(i,ring) in rings.enumerated(){
            let before=ring.presentation()?.transform ?? ring.transform
            ring.removeAnimation(forKey:"bed.transform")
            ring.transform=CATransform3DIdentity
            guard !reduced,let pulse,age<MusicBedNativeCurve.duration else{continue}
            let initial=MusicBedNativeCurve.ring(age,index:i,strength:pulse.strength,delay:pulse.delay)
            MusicBedNativeCurve.animate(ring,key:"transform",age:age){t in
                let p=MusicBedNativeCurve.ring(t,index:i,strength:pulse.strength,delay:pulse.delay)
                let blend=MusicBedNativeCurve.bridge(age,t)
                let interrupted=abs(Double(before.m11)-initial.0)>0.0001 || abs(Double(before.m22)-initial.1)>0.0001 || abs(Double(before.m42)-initial.2)>0.0001
                let bridge=interrupted ? blend:0
                var transform=CATransform3DMakeScale(MusicBedNativeCurve.mix(Double(before.m11),p.0,bridge),
                                                     MusicBedNativeCurve.mix(Double(before.m22),p.1,bridge),1)
                transform.m42=MusicBedNativeCurve.mix(Double(before.m42),p.2,bridge)
                return NSValue(caTransform3D:transform)
            }
        }
    }
}

private struct MusicBedLabelSurface:UIViewRepresentable {
    @Environment(\.appThemePalette) private var appThemePalette
    let level:MusicHapticBedLevel
    let title:String
    let selected:Bool
    let pulse:MusicBedPulse?
    let reduced:Bool
    func makeUIView(context:Context)->MusicBedLabelHost {.init(level:level,title:title)}
    func updateUIView(_ view:MusicBedLabelHost,context:Context){view.updateTitle(level:level,title:title);view.update(selected:selected,pulse:pulse,reduced:reduced,accent:appThemePalette.accent)}
    static func dismantleUIView(_ view:MusicBedLabelHost,coordinator:()){view.stop()}
}

@MainActor
private final class MusicBedLabelHost:UIView {
    private var glyph:MusicBedStrokeMotion.Glyph
    private var labelText:String
    private let tile=CALayer(),full=CAShapeLayer()
    private var pieces:[CAShapeLayer]
    private var lastSelected:Bool?
    private var lastPulse:MusicBedPulse?
    private var lastReduced:Bool?
    init(level:MusicHapticBedLevel,title:String) {
        let geometry=MusicBedStrokeMotion.glyph(for:level,text:title)
        glyph=geometry
        labelText=title
        pieces=geometry.masks.map{_ in CAShapeLayer()}
        super.init(frame:.zero)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true
        tile.cornerRadius=8;tile.cornerCurve = .continuous
        layer.addSublayer(tile);layer.addSublayer(full)
        for piece in pieces{
            piece.mask=CAShapeLayer()
            piece.opacity=0
            layer.addSublayer(piece)
        }
    }
    required init?(coder:NSCoder){nil}
    // Retain the host/layer identity and currently selected strength. Rebuild
    // only the translated label's masks when the locale actually changes.
    func updateTitle(level:MusicHapticBedLevel,title:String) {
        guard title != labelText else { return }
        stop()
        labelText=title
        glyph=MusicBedStrokeMotion.glyph(for:level,text:title)
        CATransaction.begin();CATransaction.setDisableActions(true)
        pieces.forEach{$0.removeFromSuperlayer()}
        pieces=glyph.masks.map{_ in CAShapeLayer()}
        for piece in pieces {
            piece.mask=CAShapeLayer()
            piece.opacity=0
            layer.addSublayer(piece)
        }
        CATransaction.commit()
        lastSelected=nil;lastPulse=nil;lastReduced=nil
        setNeedsLayout()
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        let inner=CGRect(x:7,y:3,width:max(0,bounds.width-14),height:max(0,bounds.height-6))
        let h=min(max(0,inner.height-5),inner.width/max(0.001,glyph.aspect)),w=h*glyph.aspect
        var base=CGAffineTransform(a:w,b:0,c:0,d:h,tx:inner.midX-w/2,ty:inner.midY-h/2)
        CATransaction.begin();CATransaction.setDisableActions(true)
        tile.frame=bounds;full.frame=bounds;full.path=glyph.outline.cgPath.copy(using:&base)
        for(i,piece) in pieces.enumerated() {
            piece.frame=bounds;piece.path=full.path
            if let mask=piece.mask as? CAShapeLayer {
                mask.frame=piece.bounds;mask.fillColor=UIColor.white.cgColor
                mask.path=glyph.masks[i].cgPath.copy(using:&base)
            }
        }
        CATransaction.commit()
    }
    func stop(){
        tile.removeAllAnimations()
        full.removeAllAnimations()
        for p in pieces {p.removeAllAnimations();p.transform=CATransform3DIdentity}
        tile.transform=CATransform3DIdentity
    }
    func update(selected:Bool,pulse:MusicBedPulse?,reduced:Bool,accent:Color){
        let tint=UIColor(selected ? Color.white:Color.primary).resolvedColor(with:traitCollection)
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer{CATransaction.commit()}
        let selectionChanged=lastSelected != selected
        let priorOpacity=tile.presentation()?.opacity ?? tile.opacity
        tile.backgroundColor=UIColor(accent).resolvedColor(with:traitCollection).cgColor
        tile.opacity=selected ? 1:0
        for piece in [full]+pieces {
            let prior=piece.presentation()?.fillColor ?? piece.fillColor
            piece.fillColor=tint.cgColor
            if selectionChanged,lastSelected != nil {
                MusicBedNativeCurve.tint(piece,key:"fillColor",from:prior,to:tint.cgColor)
            }
        }
        if selectionChanged,lastSelected != nil {
            MusicBedNativeCurve.tint(tile,key:"opacity",from:priorOpacity,to:tile.opacity)
        }
        let changed=lastPulse != pulse || lastReduced != reduced
        lastSelected=selected;lastPulse=pulse;lastReduced=reduced
        guard changed else{return}
        let priorTile=tile.presentation()?.transform ?? tile.transform
        let previous=pieces.map{$0.presentation()?.transform ?? $0.transform}
        tile.removeAnimation(forKey:"bed.transform")
        tile.transform=CATransform3DIdentity
        full.removeAnimation(forKey:"bed.visibility");full.opacity=1
        for p in pieces {
            p.removeAnimation(forKey:"bed.visibility");p.removeAnimation(forKey:"bed.transform")
            p.opacity=0;p.transform=CATransform3DIdentity
        }
        let age=pulse.map{max(0,ProcessInfo.processInfo.systemUptime-$0.start)} ?? MusicBedNativeCurve.duration
        guard !reduced,let pulse,age<MusicBedNativeCurve.duration else{return}
        if selected {
            let initial=MusicBedNativeCurve.plate(age,strength:pulse.strength,delay:pulse.delay)
            MusicBedNativeCurve.animate(tile,key:"transform",age:age){t in
                let p=MusicBedNativeCurve.plate(t,strength:pulse.strength,delay:pulse.delay)
                let bridge=abs(Double(priorTile.m11)-initial)>0.0001 ? MusicBedNativeCurve.bridge(age,t):0
                let q=MusicBedNativeCurve.mix(Double(priorTile.m11),p,bridge)
                return NSValue(caTransform3D:CATransform3DMakeScale(q,1+(q-1)*0.4,1))
            }
        }
        guard !pieces.isEmpty else{return}
        // At the final sampled time every piece is back at the exact original
        // path and baseline; retain the full idle outline to avoid mask seams.
        let end=min(0.865,max(0.79,pulse.delay+0.025+Double(pieces.count-1)*0.012+0.60))
        let remaining=MusicBedNativeCurve.duration-age
        guard age<end else{return}
        let cut=max(0,min(1,(end-age)/remaining))
        func visibility(_ layer:CALayer,from:Float,to:Float) {
            let a=CAKeyframeAnimation(keyPath:"opacity")
            a.values=[from,to,to];a.keyTimes=[0,NSNumber(value:cut),1];a.duration=remaining
            a.calculationMode = .discrete
            layer.add(a,forKey:"bed.visibility")
        }
        visibility(full,from:0,to:1)
        for(i,piece) in pieces.enumerated(){
            visibility(piece,from:1,to:0)
            let initial=MusicBedNativeCurve.letter(age,index:i,strength:pulse.strength,delay:pulse.delay)
            MusicBedNativeCurve.animate(piece,key:"transform",age:age){t in
                let y=MusicBedNativeCurve.letter(t,index:i,strength:pulse.strength,delay:pulse.delay)
                let bridge=abs(Double(previous[i].m42)-initial)>0.0001 ? MusicBedNativeCurve.bridge(age,t):0
                let dy=MusicBedNativeCurve.mix(Double(previous[i].m42),y,bridge)
                return NSValue(caTransform3D:CATransform3DMakeTranslation(0,dy,0))
            }
        }
    }
}

private enum MusicBedStrokeMotion {
    struct Glyph {
        let outline: Path
        let aspect: Double
        let masks: [Path]
        let centres: [CGPoint]


    }

    // Cache the actual text + level, not just the three Chinese characters.
    // The native outline never changes at rest and the original Chinese stroke
    // guides remain intact. Non-Chinese labels use their actual glyph groups.
    @MainActor private static var localizedGlyphs:[String:Glyph]=[:]
    @MainActor static func glyph(for level: MusicHapticBedLevel,text:String) -> Glyph {
        let key="\(level.ringCount):\(text)"
        if let value=localizedGlyphs[key] { return value }
        let value=makeGlyph(level,text:text)
        if localizedGlyphs.count>=60 { localizedGlyphs.removeAll(keepingCapacity:true) }
        localizedGlyphs[key]=value
        return value
    }

    @MainActor private static func makeGlyph(_ level: MusicHapticBedLevel,text:String) -> Glyph {
        let font = UIFont(name: "PingFangSC-Semibold", size: 100) ?? UIFont.systemFont(ofSize: 100, weight: .bold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
                                                                       attributes: [.font: font]))
        let raw = CGMutablePath()
        var glyphBounds:[CGRect]=[]
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let fontValue = attributes[kCTFontAttributeName] else { continue }
            let runFont = fontValue as! CTFont
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var ids = Array(repeating: CGGlyph(), count: count)
            var positions = Array(repeating: CGPoint.zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &ids)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for i in ids.indices {
                if let outline = CTFontCreatePathForGlyph(runFont, ids[i], nil) {
                    let shift=CGAffineTransform(translationX:positions[i].x,y:positions[i].y)
                    raw.addPath(outline,transform:shift)
                    let box=outline.boundingBoxOfPath.applying(shift)
                    if !box.isNull,box.width>0 {glyphBounds.append(box)}
                }
            }
        }
        let b = raw.boundingBoxOfPath
        guard !b.isNull, b.width > 0, b.height > 0 else {
            return Glyph(outline: Path(), aspect: 1, masks: [], centres: [])
        }
        let normalized = CGAffineTransform(a: 1/b.width, b: 0, c: 0, d: -1/b.height,
                                           tx: -b.minX/b.width, ty: b.maxY/b.height)
        let outline = Path(raw).applying(normalized)
        if text != level.title {
            // Partition the original glyph outlines at normalized centres.
            // A translated word uses its own letter/character groups, not the
            // geometric guides for 弱/中/强; no new strokes are drawn.
            var xs:[CGFloat]=[]
            for x in glyphBounds.map({($0.midX-b.minX)/b.width}).sorted() {
                if xs.last.map({abs($0-x)<0.012}) != true {xs.append(x)}
            }
            let centres=xs.map{CGPoint(x:$0,y:0.5)}
            let masks=xs.indices.map { i -> Path in
                let left=i==0 ? 0 : (xs[i-1]+xs[i])/2
                let right=i==xs.count-1 ? 1 : (xs[i]+xs[i+1])/2
                return Path(CGRect(x:left,y:0,width:max(0,right-left),height:1))
            }
            return Glyph(outline:outline,aspect:b.width/b.height,masks:masks,centres:centres)
        }
        let paths = guides[level.ringCount - 1]
        let flat = paths.flatMap { $0 }
        let minX = flat.map(\.x).min()!, maxX = flat.map(\.x).max()!
        let minY = flat.map(\.y).min()!, maxY = flat.map(\.y).max()!
        let samples = paths.map { line in line.map {
            CGPoint(x: ($0.x-minX)/(maxX-minX), y: ($0.y-minY)/(maxY-minY))
        }}
        let centers = samples.map { line in
            CGPoint(x: line.map(\.x).reduce(0,+) / CGFloat(line.count),
                    y: line.map(\.y).reduce(0,+) / CGFloat(line.count))
        }
        func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x-a.x, dy=b.y-a.y
            let length = dx*dx+dy*dy
            let t = length > 0 ? min(1,max(0,((p.x-a.x)*dx+(p.y-a.y)*dy)/length)) : 0
            let x=p.x-a.x-t*dx, y=p.y-a.y-t*dy
            return x*x+y*y
        }
        let segments = samples.map { Array(zip($0, $0.dropFirst())) }
        func owner(_ p: CGPoint) -> Int {
            var best = CGFloat.infinity
            var index = 0
            for i in segments.indices {
                for (a,b) in segments[i] {
                    let d=distance(p,a,b)
                    if d<best { best=d; index=i }
                }
            }
            return index
        }
        var pieces = Array(repeating: Path(), count: paths.count)
        let grid = 80
        let step = 1 / CGFloat(grid)
        for row in 0..<grid {
            let y = CGFloat(row)*step
            var previous = owner(CGPoint(x: step*0.5,y: y+step*0.5))
            var start = 0
            for x in 1...grid {
                let index = x == grid ? -1 : owner(CGPoint(x: (CGFloat(x)+0.5)*step, y: y+step*0.5))
                if index == previous { continue }
                pieces[previous].addRect(CGRect(x: CGFloat(start)*step, y: y,
                                                width: CGFloat(x-start)*step, height: step))
                previous = index
                start = x
            }
        }
        return .init(outline: outline, aspect: b.width/b.height, masks: pieces, centres: centers)
    }

    // These guides only partition the filled PingFang outline. They are
    // never drawn and cannot change the visible static text.
    private static let guides = rawGuides.map { $0.map { $0.map { CGPoint(x: $0.0, y: $0.1) } } }
    private static let rawGuides: [[[(Double, Double)]]] = [
        [
            [(2.5,3.3),(11.4,3.3),(11.2,9)],[(3.1,9),(11.1,9)],[(3.3,9),(2.5,14.1),(12.1,14.1),(11.3,24.4),(9.3,25.6),(7.7,24.6)],[(4.5,17),(6.8,19.1)],[(3.0,22.8),(9.1,20.7)],
            [(15.6,3.3),(24.4,3.3),(24.2,9)],[(16.2,9),(24.2,9)],[(16.3,9),(15.4,14.1),(25.3,14.1),(24.2,24.4),(22.2,25.6),(20.8,24.7)],[(17.4,17),(19.8,19.1)],[(16.0,22.8),(22.0,20.7)]
        ],
        [
            [(4.4,7.5),(4.4,20.3)],[(4.4,7.8),(23.6,7.8),(23.6,20.3)],[(4.5,19.3),(23.6,19.3)],[(14,2.7),(14,25.8)]
        ],
        [
            [(2.5,3.2),(10.8,3.2),(10.6,8.9)],[(3.6,8.9),(10.6,8.9)],[(3.8,8.9),(2.8,14.5),(11.1,14.5),(10.0,24.3),(8.5,25.4),(6.8,24.8)],
            [(14.7,3.6),(14.7,9.1)],[(14.9,3.6),(24.4,3.6),(24.4,9.1)],[(14.8,9.1),(24.4,9.1)],
            [(14.1,13.2),(14.1,19.0)],[(14.2,13.2),(25.1,13.2),(25.1,19)],[(14.2,18.8),(25.1,18.8)],[(19.7,10.2),(19.7,24.7)],[(13,25.1),(25.2,23.6)],[(23.5,21.7),(26.2,25.7)]
        ]
    ]
}
