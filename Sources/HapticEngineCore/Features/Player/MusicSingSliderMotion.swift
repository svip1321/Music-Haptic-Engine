import Foundation

/// Gesture travel and visible fill use the same ruler. Only the indicator
/// overshoots; gain remains bounded and never snaps to a feedback detent.
enum MusicSingSliderMotion {
    static let travel: CGFloat = 114
    static let trailingInset: CGFloat = 4
    static let edgeLimit: CGFloat = 14
    static let detentHysteresis: Double = 0.03

    struct Position {
        let level: Double
        let edgeOffset: CGFloat
    }

    static func clamp(_ level: Double) -> Double {
        level.isFinite ? min(1, max(0, level)) : 1
    }

    static func position(origin: Double, translationY: CGFloat, reducedMotion: Bool = false) -> Position {
        let original = clamp(origin)
        guard translationY.isFinite else { return .init(level: original, edgeOffset: 0) }
        let raw = original - Double(translationY / travel)
        let level = clamp(raw)
        let beyond = CGFloat(level - raw) * travel
        // Starts soft at the bounds and progressively stiffens under pull.
        let resisted = beyond * edgeLimit / (abs(beyond) + edgeLimit * 1.65)
        return .init(level: level, edgeOffset: reducedMotion ? 0 : resisted)
    }

    struct RailPose {
        let widthScale: CGFloat
        let heightScale: CGFloat
        let down: CGFloat
    }

    /// Applied about the bottom center, then translated down. Upward pulls
    /// leave the bottom pinned; downward pulls leave the top pinned.
    static func railPose(edgeOffset: CGFloat, bottomClearance: CGFloat) -> RailPose {
        let edge = edgeOffset.isFinite ? min(edgeLimit, max(-edgeLimit, edgeOffset)) : 0
        let up = max(0, -edge)
        // Leave at least one point between the rail and the mic's plate.
        let remainingGap = bottomClearance.isFinite ? max(0, bottomClearance - 1) : 0
        let down = min(remainingGap, max(0, edge) * 0.28)
        let visiblePull = max(up, down * 2.5)
        return .init(widthScale: 1 - 0.112 * min(1, visiblePull / 11),
                     heightScale: 1 + (up + down) / travel, down: down)
    }

    private static let interiorDetents = [0.25, 0.5, 0.75]

    static func armedDetents(at level: Double) -> UInt8 {
        var mask: UInt8 = 0
        for (index, mark) in interiorDetents.enumerated() where abs(level - mark) >= detentHysteresis {
            mask |= UInt8(1 << index)
        }
        return mask
    }

    static func crossedDetent(from previous: Double, to level: Double, armed: inout UInt8) -> Bool {
        if level <= 0 && previous > 0 || level >= 1 && previous < 1 {
            armed = armedDetents(at: level)
            return true
        }
        var changed = false
        for (index, mark) in interiorDetents.enumerated() {
            let bit = UInt8(1 << index)
            let crossed = previous < mark && level >= mark || previous > mark && level <= mark
            if armed & bit != 0, crossed {
                armed &= ~bit
                changed = true
            } else if abs(level - mark) >= detentHysteresis {
                armed |= bit
            }
        }
        return changed
    }
}
