import SwiftUI
#if os(iOS)
import UIKit
import QuartzCore
#endif

/// The checkmark punches a hole through the fill, revealing any background.
struct VerifiedDownloadBadge: View {
    var size: CGFloat = 15

    var body: some View {
        Circle()
            .fill(Color(red: 0.18, green: 0.72, blue: 0.35))
            .overlay {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.53, weight: .bold))
                    .foregroundStyle(.white)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct DownloadProgressIcon: View {
    let progress: Double?
    var size: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(.foreground.opacity(0.2), lineWidth: 1.8)
            if let progress {
                Circle()
                    .trim(from: 0, to: min(1, max(0.025, progress)))
                    .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: progress)
            } else {
                DownloadSpinningArc(size:size)
            }
            Image(systemName: "stop.fill")
                .font(.system(size: size * 0.4, weight: .semibold))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Keep the completed ring on screen while it fills, then grow the saved icon.
/// Already-downloaded rows start in their final state when first displayed.
struct DownloadButtonIcon: View {
    let isActive: Bool
    let isComplete: Bool
    let progress: Double?
    let size: CGFloat
    let symbolSize: CGFloat
    let completedSymbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completionVisible: Bool

    init(isActive: Bool, isComplete: Bool, progress: Double?, size: CGFloat,
         symbolSize: CGFloat, completedSymbol: String) {
        self.isActive = isActive
        self.isComplete = isComplete
        self.progress = progress
        self.size = size
        self.symbolSize = symbolSize
        self.completedSymbol = completedSymbol
        _completionVisible = State(initialValue: isComplete)
    }

    var body: some View {
        ZStack {
            if isComplete && completionVisible {
                VerifiedDownloadBadge(size: size)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.35).combined(with: .opacity))
            } else if isActive || isComplete {
                DownloadProgressIcon(progress: isComplete ? 1 : progress, size: size)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.35).combined(with: .opacity))
            } else {
                Image(systemName: "arrow.down")
                    .font(.system(size: symbolSize, weight: .medium))
            }
        }
        .frame(width: size, height: size)
        .task(id: isComplete) {
            guard isComplete else { completionVisible = false; return }
            guard !completionVisible else { return }
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1)) {
                completionVisible = true
            }
        }
        .accessibilityHidden(true)
    }
}

private struct DownloadSpinningArc: View {
    let size:CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var motion = MusicRowPulseClock()

    @ViewBuilder var body: some View {
        #if os(iOS)
        NativeDownloadArcSurface(size:size,active:isMoving,reduced:reduceMotion,tint:Theme.accent)
            .frame(width:size,height:size)
            .accessibilityHidden(true)
        #else
        TimelineView(.animation(minimumInterval: AppDisplayMotion.timelineInterval, paused: !isMoving)) { context in
            let angle = reduceMotion ? -90.0 :
                -90 + 360 * motion.phase(at: context.date.timeIntervalSinceReferenceDate, period: 1)
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(.degrees(angle))
        }
        .onAppear { updateClock(isMoving) }
        .onChange(of: isMoving) { updateClock($0) }
        .onDisappear { updateClock(false) }
        #endif
    }

    private var isMoving: Bool { scenePhase == .active && !reduceMotion }

    private func updateClock(_ active: Bool) {
        motion.setActive(active, at: Date().timeIntervalSinceReferenceDate)
    }
}

#if os(iOS)
private struct NativeDownloadArcSurface:UIViewRepresentable {
    let size:CGFloat
    let active:Bool
    let reduced:Bool
    let tint:Color
    func makeUIView(context:Context)->NativeDownloadArcHost { .init() }
    func updateUIView(_ view:NativeDownloadArcHost,context:Context) {
        view.update(active:active,reduced:reduced,color:UIColor(tint))
    }
    static func dismantleUIView(_ view:NativeDownloadArcHost,coordinator:()) {view.stop()}
}
@MainActor
private final class NativeDownloadArcHost:UIView {
    private let ring=CAShapeLayer()
    private var clock=MusicRowPulseClock()
    private var moving=false
    private var requested=false
    private var reduced=false
    private var tint=UIColor.clear
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false;accessibilityElementsHidden=true
        ring.fillColor=nil;ring.lineWidth=1.8;ring.lineCap = .round
        layer.addSublayer(ring)
    }
    required init?(coder:NSCoder){nil}
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        ring.bounds=CGRect(origin:.zero,size:bounds.size)
        ring.position=CGPoint(x:bounds.midX,y:bounds.midY)
        let center=CGPoint(x:bounds.width/2,y:bounds.height/2)
        let path=CGMutablePath()
        path.addArc(center:center,radius:min(bounds.width,bounds.height)/2,
                    startAngle:0,endAngle:2*CGFloat.pi*0.28,clockwise:false)
        ring.path=path
        CATransaction.commit()
    }
    override func didMoveToWindow() {super.didMoveToWindow(); sync()}
    override func traitCollectionDidChange(_ old:UITraitCollection?) {
        super.traitCollectionDidChange(old)
        CATransaction.begin();CATransaction.setDisableActions(true)
        ring.strokeColor=tint.resolvedColor(with:traitCollection).cgColor
        CATransaction.commit()
    }
    func update(active:Bool,reduced:Bool,color:UIColor) {
        requested=active;self.reduced=reduced;tint=color
        CATransaction.begin();CATransaction.setDisableActions(true)
        ring.strokeColor=color.resolvedColor(with:traitCollection).cgColor
        CATransaction.commit()
        sync()
    }
    func stop(){requested=false;sync()}
    private func sync() {
        let active=requested && window != nil && !reduced
        let now=Date().timeIntervalSinceReferenceDate
        if moving != active {
            moving=active;clock.setActive(active,at:now)
        }
        let angle = -Double.pi/2 + (reduced ? 0 : 2*Double.pi*clock.phase(at:now,period:1))
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer{CATransaction.commit()}
        if !active {
            ring.removeAnimation(forKey:"download.spin")
            ring.setAffineTransform(CGAffineTransform(rotationAngle:angle))
        } else if ring.animation(forKey:"download.spin")==nil {
            ring.setAffineTransform(CGAffineTransform(rotationAngle:angle))
            let animation=CABasicAnimation(keyPath:"transform.rotation.z")
            animation.fromValue=angle;animation.toValue=angle+2*Double.pi
            animation.duration=1;animation.repeatCount = .infinity
            animation.timingFunction=CAMediaTimingFunction(name:.linear)
            ring.add(animation,forKey:"download.spin")
        }
    }
}
#endif
