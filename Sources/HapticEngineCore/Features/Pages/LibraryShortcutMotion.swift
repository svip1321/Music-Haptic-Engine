import Foundation

#if os(iOS) || LIBRARY_MOTION_TEST
struct LibraryShortcutMotion {
    static let duration = 0.83
    let elapsed: Double

    var cloudX: Double { v([(0.11,-1.9),(0.30,2.1),(0.51,-0.48),(0.79,0)]) }
    var cloudY: Double { v([(0.12,2.5),(0.29,-3.2),(0.49,0.84),(0.76,0)]) }
    var cloudStretch: Double { 1 + v([(0.12,0.047),(0.27,-0.013),(0.46,0.008),(0.76,0)]) }
    var sunX: Double { v([(0.12,-1.4),(0.27,4.7),(0.44,-0.95),(0.59,0.57),(0.76,0)], delay: 0.063) }
    var sunY: Double { v([(0.11,1.4),(0.27,-7),(0.44,1.45),(0.61,-0.75),(0.76,0)], delay: 0.063) }
    var clockRecoil: Double { v([(0.13,1),(0.32,-0.35),(0.55,0.12),(0.8,0)]) }
    var minute: Double { v([(0.11,-12),(0.29,72),(0.43,-9),(0.60,4),(0.8,0)]) * .pi / 180 }
    var hour: Double { v([(0.15,-5),(0.34,23),(0.52,-5),(0.72,0)]) * .pi / 180 }
    var arrowY: Double { v([(0.11,-5.1),(0.31,10.5),(0.49,-2.9),(0.66,1),(0.82,0)]) }
    var arrowStretch: Double { 1 + v([(0.1,-0.09),(0.28,0.1),(0.46,-0.04),(0.67,0.01),(0.82,0)]) }
    var starScale: Double { 1 + v([(0.115,-0.01),(0.245,0.05),(0.36,0.02),(0.52,0),(0.75,0)]) }
    var starSquash: Double { 1 + v([(0.115,0.25),(0.245,-0.17),(0.36,0.10),(0.49,-0.06),(0.60,0.035),(0.74,0)]) }
    var starTilt: Double { v([(0.115,-7),(0.245,10),(0.36,-5.2),(0.49,2.8),(0.60,-1),(0.75,0)]) * .pi / 180 }
    var starLift: Double { v([(0.115,5.5),(0.245,-8.5),(0.36,4),(0.49,-2.3),(0.60,0.8),(0.74,0)]) }
    func dot(_ index: Int) -> (x: Double, y: Double, radius: Double) {
        let delay = 0.059 * Double(index), side = Double(index - 1)
        let pull = v([(0.12,1),(0.30,-0.26),(0.48,0.13),(0.66,0)], delay: delay)
        let y = v([(0.10,2.5),(0.25,-9.5),(0.40,2.8),(0.54,-1),(0.68,0)], delay: delay)
        return (side * (21 + 4.8 * pull), y, 5.7 * (1 + 0.14 * pull))
    }

    private func v(_ stops: [(Double, Double)], delay: Double = 0) -> Double {
        let t = elapsed - delay
        guard t > 0 else { return 0 }
        var a = (0.0, 0.0)
        for b in stops {
            if t <= b.0 {
                let f = (t-a.0) / (b.0-a.0)
                return a.1 + (b.1-a.1) * f * f * (3 - 2 * f)
            }
            a = b
        }
        return a.1
    }
}
#endif

#if os(iOS)
import SwiftUI

/// The same system-layer renderer is shared by portrait, landscape and
/// the full-screen lyrics menu; the motion equations above are unchanged.
struct LibraryShortcutAnimatedGlyph: View {
    enum Kind: String { case icloud, clock, download = "arrow.down", more = "ellipsis", star }
    let kind: Kind
    let pulse: Date?
    var strokeWeight: Double = 1
    var synchronized = false
    var body: some View {
        if let native = NativeLibraryGlyphKind(rawValue: kind.rawValue) {
            LibraryNativeShortcutGlyph(kind: native, pulse: pulse, strokeWeight: strokeWeight,synchronized:synchronized)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
        }
    }
}
#endif
