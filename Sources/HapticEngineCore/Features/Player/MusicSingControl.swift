#if os(iOS)
import SwiftUI
import UIKit

/// Changes the recorded vocal gain only. The bottom edge stays fixed so
/// opening the slider never moves the lyric viewport or playback scrubber.
@MainActor
struct MusicSingControl: View {
    let buttonBounds: CGRect
    let level: Double
    let setLevel: (Double) -> Void
    var available = true
    var interactionEnabled = true
    let interactionChanged: (Bool) -> Void
    var autoDismissDelay: Duration? = .seconds(2.8)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @GestureState private var touching = false
    @State private var expanded = false
    @State private var glyphTap: UInt = 0
    @State private var drag: Drag?
    @State private var edgeOffset: CGFloat = 0
    @State private var feedback = UISelectionFeedbackGenerator()
    @State private var boundaryFeedback = UIImpactFeedbackGenerator(style: .soft)

    private struct Drag {
        let initialLevel: Double
        var level: Double
        var armedDetents: UInt8
    }

    static let coordinateSpace = "MusicSingOverlay"
    private static let target: CGFloat = 44
    private static let plate: CGFloat = 38
    private static let threshold: CGFloat = 4
    private static let sliderGap: CGFloat = 5

    private var displayed: Double { drag?.level ?? MusicSingSliderMotion.clamp(level) }
    private var selected: Bool { expanded || displayed < 0.999 }

    private var sliderBottomInset: CGFloat { Self.target / 2 + Self.plate / 2 + Self.sliderGap }
    private var interactionHeight: CGFloat {
        expanded ? MusicSingSliderMotion.travel + sliderBottomInset : Self.target
    }

    var body: some View {
        // Render the visible rail inside the interactive frame, not as
        // overflow from the button. The full 44-point column owns touches.
        ZStack(alignment: .bottom) {
            slider
                .scaleEffect(x: 1, y: expanded || reduceMotion ? 1 : 0.16, anchor: .bottom)
                .opacity(expanded ? 1 : 0)
                .animation(reduceMotion ? nil : .timingCurve(0.20, 0.78, 0.28, 1, duration: 0.23),
                           value: expanded)
                .padding(.bottom, sliderBottomInset)
                .accessibilityHidden(true)
            animatedGlyph.frame(width: Self.target, height: Self.target)
        }
        .frame(width: Self.target, height: interactionHeight, alignment: .bottom)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
                .updating($touching) { _, active, _ in active = true }
                .onChanged { value in
                    guard interactionEnabled else { return }
                    let y = value.translation.height
                    if drag == nil {
                        guard abs(y) >= Self.threshold, abs(y) > abs(value.translation.width) else { return }
                        let initial = MusicSingSliderMotion.clamp(level)
                        drag = .init(initialLevel: initial, level: initial, armedDetents: MusicSingSliderMotion.armedDetents(at: initial))
                        feedback.prepare()
                        boundaryFeedback.prepare()
                        setExpanded(true)
                    }
                    guard var current = drag else { return }
                    let next = MusicSingSliderMotion.position(origin: current.initialLevel, translationY: y,
                                                              reducedMotion: reduceMotion)
                    if MusicSingSliderMotion.crossedDetent(from: current.level, to: next.level,
                                                           armed: &current.armedDetents) {
                        if next.level == 0 || next.level == 1 {
                            boundaryFeedback.impactOccurred(intensity: 0.78)
                            boundaryFeedback.prepare()
                        } else {
                            feedback.selectionChanged()
                            feedback.prepare()
                        }
                    }
                    current.level = next.level
                    // Animate the panel and release only, not the live value.
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        drag = current
                        edgeOffset = next.edgeOffset
                        setLevel(next.level)
                    }
                }
                .onEnded { value in
                    guard interactionEnabled else { return }
                    if drag == nil, buttonBounds.contains(value.startLocation),
                       abs(value.translation.height) < Self.threshold,
                       abs(value.translation.width) < Self.threshold {
                        if !reduceMotion { glyphTap &+= 1 }
                        setExpanded(!expanded)
                    }
                    release()
                }
        )
        .onChange(of: touching) { active in
            if !active { release() }
            interactionChanged(interactionEnabled && (active || expanded))
        }
        .onChange(of: expanded) { interactionChanged(interactionEnabled && ($0 || touching)) }
        .onChange(of: interactionEnabled) { enabled in
            guard !enabled else { return }
            // Locking keeps the resting glyph mounted; retire only the slider.
            setExpanded(false)
            release()
            interactionChanged(false)
        }
        .onDisappear { interactionChanged(false) }
        .task(id: expanded && !touching && !voiceOverEnabled) {
            guard expanded, !touching, !voiceOverEnabled, let autoDismissDelay else { return }
            do { try await Task.sleep(for: autoDismissDelay) } catch { return }
            guard !Task.isCancelled else { return }
            setExpanded(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("演唱：原唱音量")
        .accessibilityValue(Text(displayed.formatted(.percent.precision(.fractionLength(0)))))
        .accessibilityHint(available ? Text("上滑增加原唱，下滑减弱原唱，伴奏音量不变") : Text("完成歌词对齐并生成人声与伴奏后可用"))
        .disabled(!available)
        .accessibilityAdjustableAction { direction in
            guard interactionEnabled else { return }
            switch direction {
            case .increment: setLevel(MusicSingSliderMotion.clamp(displayed + 0.1))
            case .decrement: setLevel(MusicSingSliderMotion.clamp(displayed - 0.1))
            @unknown default: break
            }
        }
        .accessibilityIdentifier("nowPlayingSingVocalLevel")
        .position(x: buttonBounds.midX, y: buttonBounds.maxY - interactionHeight / 2)
    }

    private var slider: some View {
        let pose = MusicSingSliderMotion.railPose(edgeOffset: edgeOffset, bottomClearance: Self.sliderGap)
        return ZStack(alignment: .bottom) {
            Capsule()
                .fill(.white.opacity(0.18))
            // The moving waterline stays straight. Only the stationary
            // rail mask rounds the outer ends and clips the bottom corners.
            Rectangle()
                .fill(.white.opacity(0.88))
                .frame(height: MusicSingSliderMotion.travel * CGFloat(displayed))
        }
        .frame(width: Self.plate, height: MusicSingSliderMotion.travel, alignment: .bottom)
        .clipShape(Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.7) }
        // Visual deformation only: keep the gesture ruler, hit area and
        // actual gain independent of the stretched pill.
        .scaleEffect(x: pose.widthScale, y: pose.heightScale, anchor: .bottom)
        .offset(y: pose.down)
    }

    @ViewBuilder
    private var animatedGlyph: some View {
        let reduced = reduceMotion
        let isSelected = selected
        let hasVocal = displayed > 0
        let opening = expanded
        if #available(iOS 17.0, *) {
            // Keep the system clock on the stable icon subtree. The rail
            // and the gesture frame can change without interrupting it.
            Self.glyph(at: Self.glyphDuration, selected: isSelected, hasVocal: hasVocal, opening: opening, available: available)
                .keyframeAnimator(initialValue: Self.glyphDuration, trigger: glyphTap) { _, elapsed in
                    Self.glyph(at: reduced ? Self.glyphDuration : elapsed, selected: isSelected, hasVocal: hasVocal, opening: opening, available: available)
                } keyframes: { _ in
                    KeyframeTrack(\.self) {
                        MoveKeyframe(0.0)
                        LinearKeyframe(Self.glyphDuration, duration: Self.glyphDuration)
                    }
                }
        } else {
            Self.glyph(at: Self.glyphDuration, selected: isSelected, hasVocal: hasVocal, opening: opening, available: available)
                .scaleEffect(!reduceMotion && expanded ? 1.045 : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.67), value: expanded)
        }
    }

    private static let glyphDuration = 0.52

    private nonisolated static func glyphTravel(at elapsed: Double, opening: Bool, depth: Double, delay: Double,
                             damping: Double, frequency: Double, launchVelocity: Double) -> Double {
        let t = elapsed - delay
        let press = 0.07
        if t <= 0 { return 0 }
        if t < press {
            return -depth * (1 - cos(.pi * t / press)) / 2 * (opening ? 1 : -1)
        }
        let rebound = t - press
        if rebound >= 0.41 { return 0 }
        let q = min(1, max(0, (rebound - 0.31) / 0.10))
        let settle = 1 - q * q * (3 - 2 * q)
        let spring = exp(-damping * rebound) * (-depth * cos(frequency * rebound) +
            (launchVelocity - damping * depth) / frequency * sin(frequency * rebound))
        return spring * settle * (opening ? 1 : -1)
    }

    private nonisolated static func glyph(at elapsed: Double, selected: Bool, hasVocal: Bool, opening: Bool, available: Bool) -> some View {
        let plate = glyphTravel(at: elapsed, opening: opening, depth: 1.5, delay: 0, damping: 17, frequency: 21, launchVelocity: 106)
        let body = glyphTravel(at: elapsed, opening: opening, depth: 3.2, delay: 0.014, damping: 11.5, frequency: 22, launchVelocity: 290)
        let star = glyphTravel(at: elapsed, opening: opening, depth: 3.6, delay: 0.032, damping: 10, frequency: 24, launchVelocity: 337)
        return ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(0.16 + 0.025 * min(1, abs(plate))))
                .offset(x: -0.14 * plate, y: -0.53 * plate)
            Image(systemName: hasVocal ? "mic.fill" : "mic.slash.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(available ? 0.93 : 0.35))
                .rotationEffect(.degrees(38 + 1.1 * body))
                .offset(x: -1 - 0.30 * body, y: 0.5 - body)
            Image(systemName: "sparkle")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.white.opacity(available ? (hasVocal ? 0.95 : 0.58) + 0.05 * tanh(star / 4) : 0.35))
                .rotationEffect(.degrees(-1.1 * star))
                .offset(x: 9 + 0.46 * star, y: -8 - star)
        }
        .frame(width: Self.plate, height: Self.plate)
        .accessibilityHidden(true)
    }

    private func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        // Commit the real hit frame immediately. Only the rail's mask/opacity
        // animate, without moving the footer or animating SwiftUI's hit geometry.
        expanded = value
    }

    private func release() {
        drag = nil
        guard edgeOffset != 0 else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.23, dampingFraction: 0.78)) { edgeOffset = 0 }
    }
}
#endif
