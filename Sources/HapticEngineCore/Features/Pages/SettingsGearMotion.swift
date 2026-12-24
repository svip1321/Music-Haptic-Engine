import Foundation

/// Angles are measured clockwise in screen coordinates; another tap retargets
/// from the current pose without snapping backwards through the last step.
struct SettingsGearMotion {
    static let turnDuration: TimeInterval = 0.31
    static let duration: TimeInterval = 0.48
    private(set) var from: Double = 0
    private(set) var target: Double = 0
    private(set) var anchor: Date?
    private var timeScale:Double = 1

    func angle(at now: Date) -> Double {
        guard let anchor else { return target }
        let x = max(0, min(1, now.timeIntervalSince(anchor) / (Self.turnDuration*timeScale)))
        return from + (target - from)*(x*x*(3-2*x))
    }

    mutating func tap(at now: Date,duration:TimeInterval = Self.duration) {
        let current = angle(at: now)
        if let anchor, now.timeIntervalSince(anchor) < Self.turnDuration*timeScale {
            from = current
        } else {
            target.formTruncatingRemainder(dividingBy: 360)
            from = target
        }
        target += 30
        anchor = now
        timeScale=max(0.001,duration/Self.duration)
    }

    func innerScale(at now: Date) -> Double {
        guard let anchor else { return 1 }
        let age = now.timeIntervalSince(anchor)/timeScale - 0.045
        guard age > 0 else { return 1 }
        var start = (0.0, 1.0)
        for end in [(0.095, 0.77), (0.215, 1.105), (0.32, 0.97), (0.42, 1.0)] {
            if age <= end.0 {
                let t = (age-start.0)/(end.0-start.0)
                return start.1 + (end.1-start.1)*(t*t*(3-2*t))
            }
            start = end
        }
        return 1
    }
}

#if os(iOS)
import SwiftUI

struct LibrarySettingsGearGlyph: View {
    let pulse: Date?
    var synchronized=false
    var body: some View {
        LibraryNativeGearGlyph(pulse: pulse,synchronized:synchronized)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }

    static func outline(center: CGPoint, heading: Double) -> Path {
        // Eight separate teeth and an independent circular hub. Round only
        // the contour corners, not the whole toolbar button.
        var points: [CGPoint] = []
        for tooth in 0..<8 {
            let a = heading + Double(tooth)*(.pi/4) - .pi/2
            let corners: [(Double,Double)] = [
                (-0.365,7.75),(-0.266,8.0),(-0.18,9.95),
                (0.18,9.95),(0.266,8.0),(0.365,7.75)
            ]
            for (delta,r) in corners {
                points.append(.init(x: center.x+r*cos(a+delta), y: center.y+r*sin(a+delta)))
            }
        }
        func mix(_ a: CGPoint,_ b: CGPoint) -> CGPoint {
            .init(x: 0.77*a.x+0.23*b.x,y: 0.77*a.y+0.23*b.y)
        }
        var path = Path()
        path.move(to: mix(points[0],points[points.count-1]))
        for i in points.indices {
            let now = points[i], prev = points[(i+points.count-1)%points.count]
            let next = points[(i+1)%points.count]
            path.addLine(to: mix(now,prev))
            path.addQuadCurve(to: mix(now,next), control: now)
        }
        path.closeSubpath()
        return path
    }
}
#endif
