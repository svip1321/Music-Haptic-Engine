import Foundation

/// A sampled presentation value can be frozen before an app suspension;
/// the job's true count is independent of this purely visual catch-up.
struct MusicAlignmentProgressMotion: Equatable {
    private(set) var from = 0.0
    private(set) var target = 0.0
    private var started = 0.0
    private var duration = 0.0

    func value(at time: TimeInterval) -> Double {
        guard duration > 0 else { return target }
        let x = min(1, max(0, (time - started) / duration))
        let eased = x*x*(3-2*x)
        return from + (target - from) * eased
    }

    func remaining(at time: TimeInterval) -> TimeInterval {
        max(0, started + duration - time)
    }

    func isAnimating(at time: TimeInterval) -> Bool {
        duration > 0 && time < started + duration
    }

    mutating func move(to value: Double, at time: TimeInterval, duration: TimeInterval) {
        let current = self.value(at: time)
        from = current
        target = min(1, max(0, value))
        started = time
        self.duration = from == target ? 0 : max(0, duration)
    }

    mutating func freeze(at time: TimeInterval) {
        move(to: value(at: time), at: time, duration: 0)
    }
}

/// Independent view-only progress for standalone vocal/accompaniment generation.
/// It never changes lyric coverage, queue state, or the stored singing pair.
struct MusicStemRowProgress: Equatable {
    private(set) var stage: MusicStemDisplayProgress?
    private(set) var motion = MusicAlignmentProgressMotion()

    mutating func update(_ next: MusicStemDisplayProgress?, at now: TimeInterval,
                         animated: Bool, returning: Bool = false) {
        if stage == nil { motion = MusicAlignmentProgressMotion() }
        stage = next
        guard let next else {
            motion = MusicAlignmentProgressMotion()
            return
        }
        motion.move(to: next.fraction, at: now,
                    duration: animated && next != .preparing ? (returning ? 0.48 : 0.23) : 0)
    }

    mutating func freeze(at now: TimeInterval) {
        motion.freeze(at: now)
    }
}
