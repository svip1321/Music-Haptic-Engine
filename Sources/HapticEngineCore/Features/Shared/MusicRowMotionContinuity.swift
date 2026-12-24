import Foundation

/// A display-only clock. Inactive time never advances the row's pulse.
struct MusicRowPulseClock {
    private var elapsed: TimeInterval = 0
    private var resumedAt: TimeInterval?

    mutating func setActive(_ active: Bool, at now: TimeInterval) {
        if active {
            if resumedAt == nil { resumedAt = now }
        } else if let start = resumedAt {
            elapsed += max(0, now - start)
            resumedAt = nil
        }
    }

    func phase(at now: TimeInterval, period: TimeInterval = 2.4) -> Double {
        let time = elapsed + (resumedAt.map { max(0, now - $0) } ?? 0)
        return time.truncatingRemainder(dividingBy: period) / period
    }
}

enum MusicRowResumeBlend {
    static func weight(elapsed: TimeInterval) -> Double {
        let p = min(1, max(0, elapsed / 0.20))
        return p * p * (3 - 2 * p)
    }
}

/// Geometry for a single drawing surface; never rebuilds three shape views on a tick.
enum MusicAlignmentBadgePulse {
    struct Ring {
        let diameter: Double
        let opacity: Double
    }

    private static let styles: [(base: Double, swell: Double, rest: Double, pulse: Double)] = [
        (13, 3.1, 0.53, 0.43), (22, 4.6, 0.43, 0.51), (31, 6.8, 0.35, 0.55)
    ]

    static func rings(at phase: Double) -> [Ring] {
        styles.indices.reversed().map { i in
            let style = styles[i]
            let wave = (1 - cos((phase - Double(i) * 0.105) * .pi * 2)) / 2
            return Ring(diameter: (style.base + style.swell * wave) * 0.51,
                        opacity: style.rest + style.pulse * wave)
        }
    }
}
