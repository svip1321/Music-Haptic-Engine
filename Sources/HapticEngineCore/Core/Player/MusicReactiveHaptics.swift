import Foundation

/// An app-only strength control. The note detector and transient shape do not
/// change between settings, so pitch differences stay audible to the touch.
enum MusicHapticIntensity {
    static let defaultStrength = 0.84

    static func clampedStrength(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : defaultStrength
    }

    static func load(saved: Double?, legacy: String?) -> Double {
        if let saved, saved.isFinite { return clampedStrength(saved) }
        switch legacy {
        case "light": return 0.62
        case "strong": return 0.98
        default: return defaultStrength
        }
    }

    static func sharpness(_ original: Float) -> Float {
        // Keep the amplitude curve unchanged. Reinforce relative contour with
        // a rounded low-note transient and a crisp high-note transient.
        let pitchPosition = min(1, max(0, (original - 0.25) / 0.36))
        return 0.20 + 0.55 * pitchPosition
    }

    static func scaled(_ original: Float, slider: Double, relativeGain: Float = 1) -> Float {
        guard original.isFinite, original > 0 else { return 0 }
        let p = min(1, max(0, (original - 0.25) / 0.36))
        let light: Float = 0.32 + 0.30 * p
        let normal: Float = 0.50 + 0.34 * p
        let strong: Float = 0.70 + 0.28 * p
        let value = clampedStrength(slider)
        func interpolate(_ a: Float, _ b: Float, _ lo: Double, _ hi: Double) -> Float {
            a + (b - a) * Float((value - lo) / (hi - lo))
        }
        let amplitude: Float
        switch value {
        case ...0.62: amplitude = interpolate(0, light, 0, 0.62)
        case ...0.84: amplitude = interpolate(light, normal, 0.62, 0.84)
        case ...0.98: amplitude = interpolate(normal, strong, 0.84, 0.98)
        default: amplitude = interpolate(strong, strong / 0.98, 0.98, 1)
        }
        return min(1, max(0, amplitude * relativeGain))
    }
}

/// Which part of the song the app uses for its own Music Haptics.
enum MusicHapticMode: String, CaseIterable, Hashable, Sendable {
    case vocal, fullMix, accompaniment, bedOnly

    var vocalPoints: Bool { self == .vocal || self == .fullMix }
    var accompanimentPoints: Bool { self == .accompaniment || self == .fullMix }

    init(vocal: Bool, accompaniment: Bool) {
        switch (vocal, accompaniment) {
        case (true,true): self = .fullMix
        case (true,false): self = .vocal
        case (false,true): self = .accompaniment
        case (false,false): self = .bedOnly
        }
    }

    static func load(_ stored: String?) -> Self {
        stored.flatMap(Self.init(rawValue:)) ?? .fullMix
    }

    func includesAudio(clockAvailable: Bool, nearAuthored: Bool) -> Bool {
        !clockAvailable || (self == .fullMix && !nearAuthored)
    }

    func acceptsAudioDetail(pitch: Float?, level: Float, bass: Float, lead: Float) -> Bool {
        guard self == .vocal else { return true }
        // Local estimate only: an actual attack with a voiced-range,
        // reasonably clear lead in the mix. No vocal isolation claim.
        guard let pitch, pitch.isFinite, (82...680).contains(pitch), level > 0.004 else { return false }
        return lead > max(0.0026, bass * 0.45, level * 0.12)
    }
}

/// Recording-version labels decide the haptic source only. A generic word
/// such as "piano" in a song name or album isn't a version label.
enum MusicInstrumentalHapticPolicy {
    private static let explicit = #"伴奏(?:版)?|純音樂|纯音乐|純器樂|纯器乐|器樂(?:版)?|器乐(?:版)?|無人聲(?:版)?|无人声(?:版)?|instrumental(?:\s+(?:only|version|mix))?|backing\s+track|accompaniment(?:\s+version)?|karaoke(?:\s+version)?|off[\s-]?vocal|カラオケ|オフ[ヴボ]ォーカル|반주(?:\s*버전)?|연주곡|mr"#
    private static let instruments = #"鋼琴|钢琴|吉他|小提琴|大提琴|薩克斯|萨克斯|古箏|古筝|二胡|笛子|長笛|长笛|架子鼓|電子琴|电子琴|piano|guitar|violin|cello|saxophone|flute|harp|drums?|organ|ピアノ|ギター|피아노|기타"#
    private static let qualified = #"(?:\#(instruments))(?:\s*(?:独奏|獨奏|演奏|版|solo|version|instrumental|cover|ver\.?|演奏版|연주))"#
    private static let label = try! NSRegularExpression(
        pattern: #"^(?:\#(explicit)|\#(qualified)|\#(instruments))$"#, options: .caseInsensitive)
    private static let bracketed = try! NSRegularExpression(pattern: #"[\(\[【「]\s*([^\)\]】」]+?)\s*[\)\]】」]"#)
    private static let suffix = try! NSRegularExpression(
        pattern: #"(?:\s[-–—:]\s*|\s+)(?:\#(explicit)|\#(qualified))$"#, options: .caseInsensitive)
    private static let appendable = try! NSRegularExpression(
        pattern: #"(?:伴奏版|純音樂版|纯音乐版|器樂版|器乐版|鋼琴版|钢琴版|吉他版|小提琴版|大提琴版|獨奏版|独奏版|纯伴奏)$"#)
    private static let whole = try! NSRegularExpression(
        pattern: #"^(?:\#(explicit)|\#(qualified))$"#, options: .caseInsensitive)

    static func isInstrumental(title: String, hasLyricsInstrumentalMarker: Bool = false) -> Bool {
        if hasLyricsInstrumentalMarker { return true }
        let title = title.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        let wholeRange = NSRange(title.startIndex..., in: title)
        if whole.firstMatch(in: title, range: wholeRange) != nil
            || suffix.firstMatch(in: title, range: wholeRange) != nil
            || appendable.firstMatch(in: title, range: wholeRange) != nil { return true }
        return bracketed.matches(in: title, range: wholeRange).contains { match in
            guard let range = Range(match.range(at: 1), in: title) else { return false }
            let tag = String(title[range])
            return label.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) != nil
        }
    }

    static func lyricMarks(_ lines: [TimedLyricLine], instrumental: Bool) -> [MusicLyricHapticMark] {
        instrumental ? [] : MusicLyricHapticMark.authored(in: lines)
    }

    static func effectiveMode(_ preference: MusicHapticMode, instrumental: Bool) -> MusicHapticMode {
        instrumental ? (preference.accompanimentPoints ? .accompaniment : .bedOnly) : preference
    }
}

/// Very light continuous texture under the existing, independent transient
/// players. Use the decoded music envelope and spectral balance, not BPM buzz.
enum MusicHapticBedLevel: Double, CaseIterable {
    case weak = 0.40
    case medium = 0.65
    case strong = 1.00

    static func nearest(_ old: Double?) -> Self {
        guard let old, old.isFinite else { return .weak }
        if old < 0.525 { return .weak }
        if old < 0.825 { return .medium }
        return .strong
    }

    var ringCount: Int {
        switch self { case .weak: 1; case .medium: 2; case .strong: 3 }
    }

    var title: String {
        switch self { case .weak: "弱"; case .medium: "中"; case .strong: "强" }
    }
}

struct MusicHapticBed {
    /// The continuous music envelope is shared; mode only controls discrete points.
    static func layerStrength(_ strength: Double, enabled: Bool) -> Double {
        enabled ? clampedStrength(strength) : 0
    }

    enum PlaybackVisibility {
        case active, transition, background

        var permitsBed: Bool { self != .background }
    }

    static func acceptsPlaybackWindow(visibility: PlaybackVisibility, strength: Double, now: TimeInterval,
                                      stamp: TimeInterval) -> Bool {
        visibility.permitsBed && clampedStrength(strength) > 0 && abs(now - stamp) <= 0.090
    }

    struct Texture {
        let intensity: Float
        let sharpness: Float
    }

    static let hardwareCap: Float = 1.0
    static let defaultStrength: Double = 0.33

    static func clampedStrength(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : defaultStrength
    }
    private var envelope: Float = 0
    private var bassFloor: Float?
    private var accent: Float = 0
    private var pitchContour: Float = 0.5
    private var pitchWeight: Float = 0
    private var proposedPitch: Float?
    private var pitchObservations = 0
    private var quiet: Float = 0
    private var lastStamp: TimeInterval?

    private func approach(_ from: Float, _ to: Float, dt: Float, time: Float) -> Float {
        from + (to - from) * (1 - exp(-dt / time))
    }

    mutating func update(level: Float, bass: Float, lead: Float,
                         strength: Double, enabled: Bool, pitch: Float? = nil,
                         stamp: TimeInterval? = nil) -> Texture {
        let scale = Float(Self.clampedStrength(strength))
        let silent = Texture(intensity: 0, sharpness: 0.16)
        guard enabled, scale > 0, level.isFinite, bass.isFinite, lead.isFinite,
              level >= 0, bass >= 0, lead >= 0 else {
            self = Self()
            return silent
        }
        var dt: Float = 0.024
        if let stamp, stamp.isFinite {
            if let lastStamp {
                let elapsed = stamp - lastStamp
                if elapsed < 0 || elapsed > 0.15 { self = Self() }
                else { dt = Float(elapsed) }
            }
            lastStamp = stamp
        }
        // A sung rest is not silence: bass/drums still drive the same floor.
        // Only a quiet mix releases it, and never sustain through genuine silence.
        if max(level, bass) < 0.0024 {
            quiet += dt
            if quiet >= 0.085 || envelope < 0.006 {
                let heldQuiet = quiet
                self = Self()
                lastStamp = stamp
                quiet = heldQuiet
                return silent
            }
            envelope = approach(envelope, 0, dt: dt, time: 0.031)
            accent = approach(accent, 0, dt: dt, time: 0.024)
            pitchWeight = approach(pitchWeight, 0, dt: dt, time: 0.050)
            return Texture(intensity: min(1, scale * (envelope + 0.20 * accent)),
                           sharpness: 0.20)
        }
        quiet = 0
        let mix = max(level, bass)
        let energy = min(1, max(0, (mix - 0.0024) / 0.10))
        let lowShare = min(1, bass / max(mix, 0.003))
        let leadShare = min(1, lead / max(mix, 0.003))
        let drive = pow(energy, 0.56) * (0.54 + 0.31 * lowShare + 0.15 * leadShare)
        envelope = approach(envelope, drive, dt: dt, time: drive > envelope ? 0.032 : 0.083)

        // Accentuate the bass onset against a slower local reference. This
        // controls one continuous motor envelope, not a bonus point tap.
        let low = min(1, bass / 0.065)
        let baseline = bassFloor ?? 0
        let crest = min(1, max(0, (low - baseline - 0.038) * 2.1))
        bassFloor = approach(baseline, low, dt: dt, time: low > baseline ? 0.105 : 0.155)
        accent = approach(accent, crest, dt: dt, time: crest > accent ? 0.018 : 0.069)

        // Only a sustained, consistent lead contributes contour. This shapes
        // the texture (soft/hard), not motor pitch or beat timing.
        if let pitch, pitch.isFinite, (78...850).contains(pitch),
           lead >= max(0.004, bass * 0.30, mix * 0.13) {
            let normalized = min(1, max(0, log2(pitch / 85) / log2(760 / 85)))
            if let proposedPitch, abs(normalized - proposedPitch) < 0.085, dt > 0 {
                pitchObservations = min(4, pitchObservations + 1)
            } else if dt > 0 {
                pitchObservations = 1
            }
            proposedPitch = normalized
            if pitchObservations >= 2 {
                pitchContour = approach(pitchContour, normalized, dt: dt, time: 0.061)
                pitchWeight = approach(pitchWeight, 1, dt: dt, time: 0.085)
            } else {
                pitchWeight = approach(pitchWeight, 0, dt: dt, time: 0.095)
            }
        } else {
            proposedPitch = nil
            pitchObservations = 0
            pitchWeight = approach(pitchWeight, 0, dt: dt, time: 0.095)
        }
        let contour = (pitchContour - 0.5) * pitchWeight
        let intensity = min(1, max(0, envelope * (0.89 + 0.16 * contour) + accent * 0.43))
        let sharpness = min(0.83, max(0.04, 0.25 + 0.13 * leadShare + 0.13 * accent + contour * 0.66))
        return Texture(intensity: Self.hardwareCap * scale * intensity, sharpness: sharpness)
    }
}

/// Schedule adjacent finite continuous events on the haptic engine clock.
/// The next segment uses the preceding segment's end, not the Swift poll.
enum MusicHapticBedClock {
    static let duration: TimeInterval = 1.6
    static let horizon: TimeInterval = 0.15
    static let commandLead: TimeInterval = 0.004

    static func nextStart(now: TimeInterval, currentEnd: TimeInterval?) -> TimeInterval? {
        guard now.isFinite else { return nil }
        guard let currentEnd else { return now + commandLead }
        guard currentEnd.isFinite, currentEnd - now <= horizon else { return nil }
        return currentEnd > now ? currentEnd : now + commandLead
    }
}

struct MusicHapticModeState {
    private(set) var mode: MusicHapticMode = .fullMix
    private var freshAfter: TimeInterval = -.infinity

    mutating func change(to next: MusicHapticMode, at stamp: TimeInterval) -> Bool {
        guard mode != next, stamp.isFinite else { return false }
        mode = next
        freshAfter = stamp
        return true
    }

    func accepts(stamp: TimeInterval) -> Bool { stamp >= freshAfter }
}

/// Estimates the dominant pitched component of a short mixed-audio window.
/// A noisy/unpitched window returns nil instead of inventing a melodic pitch.
enum MusicPitchEstimate {
    static let window = 216
    static let articulationWindow = 84
    static let sustainedWindow = 144

    static func voicedFrequency(_ samples: [Float], rate: Double, validCount: Int) -> Float? {
        guard validCount >= articulationWindow else { return nil }
        if let direct = frequency(samples, rate: rate, windowLength: articulationWindow) { return direct }
        // On a seek or route reset the unfilled part may hold old samples.
        guard validCount >= sustainedWindow else { return nil }
        return frequency(samples, rate: rate, windowLength: sustainedWindow)
    }

    static func frequency(_ samples: [Float], rate: Double, windowLength: Int = window) -> Float? {
        guard rate.isFinite, rate >= 2_000, rate <= 5_000,
              windowLength >= articulationWindow, windowLength <= window,
              samples.count >= windowLength else { return nil }
        let maxLag = min(52, windowLength * 3 / 8, Int(rate / 78))
        let minLag = max(3, Int(rate / 850))
        guard minLag < maxLag else { return nil }
        let count = windowLength - maxLag - 1
        let base = samples.count - windowLength
        var score = [Float](repeating: 1, count: maxLag + 1)
        var sum: Float = 0
        for lag in 1...maxLag {
            var difference: Float = 0
            for j in 0..<count {
                let delta = samples[base + j] - samples[base + j + lag]
                difference += delta * delta
            }
            sum += difference
            score[lag] = sum > 0.000001 ? difference * Float(lag) / sum : 1
        }
        for lag in minLag..<maxLag where score[lag] < 0.23 &&
            score[lag] <= score[lag - 1] && score[lag] <= score[lag + 1] {
            let b = score[lag]
            let denominator = score[lag - 1] - 2 * b + score[lag + 1]
            let offset = abs(denominator) > 0.0001
                ? min(0.5, max(-0.5, 0.5 * (score[lag - 1] - score[lag + 1]) / denominator)) : 0
            let frequency = Float(rate) / (Float(lag) + offset)
            return (78...850).contains(frequency) ? frequency : nil
        }
        return nil
    }
}

/// Tracks voiced audio in the selected signal, whether it is the rendered
/// mix or the validated isolated-vocal stem.
/// A real lead-envelope dip/rise can distinguish repeated syllables at the
/// same pitch. Pitch confirmation cannot fill rests or make extra taps.
struct MusicNoteRhythm {
    private var previousLead: Float = 0
    private var leadPeak: Float = 0
    private var leadFloor: Float = 0
    private var stablePitch: Float?
    private var proposedPitch: Float?
    private var stableCount = 0
    private var lastFrame: TimeInterval?
    private var lastHit: TimeInterval = -10
    private var lastAttack: TimeInterval = -10
    private var lastContour: TimeInterval = -10
    private var pitchProposedAt: TimeInterval = -10
    private(set) var contourOnsetStamp: TimeInterval?
    private(set) var articulationOnsetStamp: TimeInterval?
    private var lastVoicedAt: TimeInterval = -10
    private var leadValley: Float = 0
    private var pendingAttack: TimeInterval?
    private var hitPeak: Float = 0
    private var articulationRearmed = true

    mutating func advance(level: Float, bass: Float, pitch: Float?, now: TimeInterval,
                          melodyLevel: Float? = nil, favorsHeldContour: Bool = false,
                          recordsDetectedOnset: Bool = false) -> Float? {
        contourOnsetStamp = nil
        articulationOnsetStamp = nil
        let lead = melodyLevel ?? level
        guard level.isFinite, bass.isFinite, lead.isFinite, now.isFinite,
              level >= 0, bass >= 0, lead >= 0 else { return nil }
        if lead <= hitPeak * 0.74 { articulationRearmed = true }
        hitPeak = max(hitPeak, lead)
        let ratio = Float(max(0.008, min(0.11, now - (lastFrame ?? now - 0.096))) / 0.096)
        lastFrame = now
        let adapt: Float = 1 - pow(0.935, ratio)
        let peakDecay: Float = pow(0.89, ratio)
        defer {
            if lead < previousLead { leadValley = lead }
            previousLead = lead
            leadFloor += (lead - leadFloor) * adapt
            leadPeak = max(lead, leadPeak * peakDecay)
        }
        guard level > 0.004, lead > 0.0026 else {
            proposedPitch = nil
            stableCount = 0
            pendingAttack = nil
            // Even if the previous syllable used the same pitch, arm a real
            // restart only after the new sound crosses the envelope gate.
            if now - lastVoicedAt > 0.13 { stablePitch = nil }
            return nil
        }

        let validPitch = pitch.flatMap { $0.isFinite && (78...850).contains($0) ? $0 : nil }
        let rise = lead - previousLead
        let leftValley = previousLead <= max(0.0065, leadPeak * 0.72)
            || (previousLead - leadValley <= max(0.0015, leadFloor * 0.12)
                && lead - leadValley > max(0.0027, leadFloor * 0.24))
        let isAttack = articulationRearmed && leftValley && rise > max(0.0023, leadFloor * 0.23)
        let isGentle = articulationRearmed && leftValley && rise > max(0.0018, leadFloor * 0.18)
            && lead - leadValley > max(0.0027, leadFloor * 0.24)
        if let pendingAttack, now - pendingAttack > 0.070 { self.pendingAttack = nil }
        if isAttack && (!favorsHeldContour || pendingAttack == nil) { pendingAttack = now }

        // An unpitched impact alone isn't a sung syllable. A consonant can
        // precede its vowel; consider it only if pitch arrives promptly in a
        // still-present lead envelope. All other unvoiced frames stay quiet.
        guard let validPitch else {
            proposedPitch = nil
            stableCount = 0
            if now - lastVoicedAt > 0.13 { stablePitch = nil }
            return nil
        }
        lastVoicedAt = now
        if let proposedPitch, abs(log2(validPitch / proposedPitch)) < 0.047 {
            stableCount = min(4, stableCount + 1)
        } else {
            proposedPitch = validPitch
            pitchProposedAt = now
            stableCount = 1
        }
        let pendingVoiced = pendingAttack != nil
            && lead >= max(0.0042, leadPeak * 0.44)
            && (rise >= -max(0.0026, lead * 0.14)
                || (now - (pendingAttack ?? -.infinity) <= 0.027 && lead >= leadPeak * 0.52))
        let articulation = isAttack || isGentle || pendingVoiced
        var pitchChange = false
        if favorsHeldContour, !articulation, let stablePitch {
            // In a long authored vowel, shallow periodic wavering is not a
            // new beat. A distinct, settled lift or turn can still be real
            // when the envelope is flat or fading, so don't require rising
            // energy here. Octave-like estimates need one extra frame.
            let displacement = log2(validPitch / stablePitch)
            let closeToOctave = abs(abs(displacement) - 1) <= 0.065
            let hasPitchedLead = lead >= max(0.0045, leadPeak * 0.32, bass * 0.43)
            let distinctContour = displacement >= 0.245
                || (displacement <= -0.32 && stablePitch >= 260)
            pitchChange = stableCount >= (closeToOctave ? 4 : 3)
                && hasPitchedLead && distinctContour
                && now - lastAttack >= 0.065 && now - lastContour >= 0.105
        } else {
            if stableCount >= 2,
               lead >= max(0.0045, leadPeak * 0.45),
               rise >= -max(0.003, lead * 0.16) {
                pitchChange = stablePitch.map { abs(log2(validPitch / $0)) >= 0.075 } ?? true
            }
            if pitchChange && now - lastAttack < 0.104 {
                stablePitch = validPitch
                pitchChange = false
            }
        }
        // One transient per genuine articulated onset. Fast repeated sounds
        // may be two PCM windows apart; no clock fills in the gaps.
        let gap = articulation ? 0.047 : 0.058
        guard articulation || pitchChange else { return nil }
        guard now - lastHit >= gap else {
            if articulation { pendingAttack = nil }
            return nil
        }
        lastHit = now
        if (favorsHeldContour || recordsDetectedOnset), articulation, let onset = pendingAttack {
            // A provider word may contain several audible attacks. Keep the
            // first envelope rise when pitch confirms it a frame or two later;
            // do not synthesize phonetic timing or split by written letters.
            articulationOnsetStamp = max(now - 0.024, onset)
        }
        pendingAttack = nil
        if articulation { lastAttack = now }
        else if (favorsHeldContour || recordsDetectedOnset) && pitchChange {
            if favorsHeldContour { lastContour = now }
            // Confirmation needs several observations; retain the first
            // matching PCM pitch for musical spacing and overlap dedup.
            contourOnsetStamp = max(now - 0.036, pitchProposedAt)
        }
        hitPeak = lead
        articulationRearmed = false
        leadValley = lead
        stablePitch = validPitch
        let strength = Self.strength(pitch: validPitch)
        return isGentle && !isAttack && !pitchChange ? strength * 0.87 : strength
    }

    static func strength(pitch: Float?) -> Float {
        guard let pitch, pitch.isFinite, pitch > 0 else { return 0.35 }
        let pitchStep = min(1, max(0, log2(pitch / 95) / log2(720.0 / 95.0)))
        return 0.25 + 0.36 * pitchStep
    }
}

/// Preallocated FIFO for short real PCM windows. A long mixer callback can
/// contain several notes; retaining only its newest snapshot loses those.
struct MusicHapticWindowQueue {
    static let interval: TimeInterval = 0.012
    static let maxAge: TimeInterval = 0.18
    static let maxLead: TimeInterval = 0.14
    static let capacity = 24

    struct Window {
        var stamp: TimeInterval = 0
        var rate: Double = 0
        var level: Float = 0
        var bass: Float = 0
        var melodyLevel: Float = 0
        var sideLevel: Float = 0
        var hasPitchWindow = false
        var validSampleCount = 0
    }

    struct Snapshot {
        let samples: [Float]
        let window: Window
    }

    private var windows = [Window](repeating: Window(), count: Self.capacity)
    private var pitches = [Float](repeating: 0, count: Self.capacity * MusicPitchEstimate.window)
    private var first = 0
    private var size = 0
    private var lastStamp: TimeInterval = -.infinity

    mutating func clear() {
        first = 0
        size = 0
        lastStamp = -.infinity
    }

    mutating func push(_ window: Window, history: [Float], historyIndex: Int) {
        guard window.stamp.isFinite, window.stamp > lastStamp else { return }
        let slot = (first + size) % Self.capacity
        windows[slot] = window
        if window.hasPitchWindow {
            let n = MusicPitchEstimate.window
            let base = slot * n
            let start = (historyIndex + history.count - n) % history.count
            for i in 0..<n { pitches[base + i] = history[(start + i) % history.count] }
        }
        if size == Self.capacity { first = (first + 1) % Self.capacity }
        else { size += 1 }
        lastStamp = window.stamp
    }

    mutating func drain(now: TimeInterval) -> [Snapshot] {
        guard size > 0 else { return [] }
        var result: [Snapshot] = []
        while size > 0 {
            let slot = first
            let w = windows[slot]
            if w.stamp - now > Self.maxLead { break }
            first = (first + 1) % Self.capacity
            size -= 1
            guard now - w.stamp <= Self.maxAge else { continue }
            let n = MusicPitchEstimate.window
            let samples = w.hasPitchWindow ? Array(pitches[(slot * n)..<((slot + 1) * n)]) : []
            result.append(Snapshot(samples: samples, window: w))
        }
        return result
    }

    static func startTime(now: TimeInterval, duration: TimeInterval, hostOffset: TimeInterval?) -> TimeInterval {
        // AVAudioTime reports the output block's first frame when available.
        // A missing or implausible timestamp falls back to a completed block.
        if let hostOffset, hostOffset.isFinite,
           hostOffset >= -0.28, hostOffset <= maxLead {
            return now + hostOffset
        }
        return now - duration
    }
}

/// Preserve the real spacing of multiple onsets from the same mixer block.
/// Do not turn a backlog into simultaneous vibrations or queue far ahead.
struct MusicHapticTimeline {
    struct Note {
        let stamp: TimeInterval
        let strength: Float
        var authored = false
        var nextLyricGap: TimeInterval? = nil
        var allowsLyricDouble = true
        var accentGain: Float = 1
        var modelAligned = false
    }

    struct Scheduled {
        let time: TimeInterval
        let strength: Float
        var pairGain: Float = 1
        var authored = false
        var modelAligned = false

        func outputStrength(slider: Double) -> Float {
            MusicHapticIntensity.scaled(strength / pairGain, slider: slider, relativeGain: pairGain)
        }
    }

    private var lastTime: TimeInterval = -.infinity
    private var lastLyric: (stamp: TimeInterval, output: TimeInterval)?
    private static let maxAudioNotes = 3
    private static let maxDelay: TimeInterval = 0.12
    private static let minGap: TimeInterval = 0.046

    mutating func schedule(_ notes: [Note], now: TimeInterval,
                           lyricDoubleTap: Bool = false) -> [Scheduled] {
        let fresh = notes.filter { $0.stamp.isFinite && abs(now - $0.stamp) <= Self.maxDelay }
            .sorted { $0.stamp == $1.stamp ? $0.authored && !$1.authored : $0.stamp < $1.stamp }
        guard !fresh.isEmpty else { return [] }
        let lyrics = fresh.filter(\.authored)
        let originalLyrics = lyrics.filter(\.allowsLyricDouble)
        // Accompaniment must not move the shared syllable timing.
        let lyricShift = lyrics.first.map { max(0, now - $0.stamp) } ?? 0
        let audioShift = fresh.first(where: { !$0.authored }).map { max(0, now - $0.stamp) } ?? 0
        var result: [Scheduled] = []
        var audioCount = 0
        for note in fresh {
            var time = note.stamp + (note.authored ? lyricShift : audioShift)
            if note.authored {
                if let lastLyric {
                    let distance = note.stamp - lastLyric.stamp
                    guard distance > 0.000_001 else { continue }
                    // Preserve the real intervals in a fast phrase even
                    // when adjacent lyric notes arrive in separate polls.
                    if distance < 0.12 { time = max(time, lastLyric.output + distance) }
                }
                guard time.isFinite, time - now <= Self.maxDelay else { continue }
                lastLyric = (note.stamp, time)
            } else {
                guard audioCount < Self.maxAudioNotes,
                      time - lastTime >= Self.minGap,
                      !originalLyrics.contains(where: { abs(note.stamp - $0.stamp) < Self.minGap }) else { continue }
                audioCount += 1
            }
            guard time.isFinite, time - now <= Self.maxDelay else { continue }
            let gain = note.accentGain
            result.append(Scheduled(time: time, strength: note.strength * gain, pairGain: gain,
                                    authored: note.authored, modelAligned: note.modelAligned))
            if !note.authored || note.allowsLyricDouble { lastTime = max(lastTime, time) }
            if lyricDoubleTap && note.authored && note.allowsLyricDouble {
                // Keep the original note at its own timestamp. The lighter
                // second tap stays inside this unit even across poll batches.
                let delay = min(0.028, (note.nextLyricGap ?? 0.056) * 0.48)
                let tail = time + delay
                if delay.isFinite, delay > 0, tail > time {
                    result.append(Scheduled(time: tail, strength: note.strength * gain * 0.64,
                                            pairGain: gain * 0.64, authored: true))
                }
            }
        }
        return result.sorted { $0.time < $1.time }
    }
}

/// Separate timing, capacity and suppression for recorded voice and instruments.
struct MusicHapticLayerScheduler {
    private var vocal = MusicHapticTimeline()
    private var accompaniment = MusicHapticTimeline()
    mutating func resetVocal() { vocal = MusicHapticTimeline() }
    mutating func schedule(_ notes: [MusicHapticTimeline.Note], now: TimeInterval,
                           lyricDoubleTap: Bool) -> [MusicHapticTimeline.Scheduled] {
        let voices = vocal.schedule(notes.filter(\.authored), now: now, lyricDoubleTap: lyricDoubleTap)
        let music = accompaniment.schedule(notes.filter { !$0.authored }, now: now)
        return (voices + music).sorted { $0.time < $1.time }
    }
}

/// Beat onsets independently inferred from the low band and stereo sides.
/// Restrict to these during lyrics; the center trajectory is often the singer.
struct MusicAccompanimentRhythm {
    private var last: TimeInterval = -.infinity
    private var oldBass: Float = 0, oldSide: Float = 0
    private var bassFloor: Float = 0, sideFloor: Float = 0

    mutating func advance(_ window: MusicHapticWindowQueue.Window) -> Float? {
        let bass=window.bass, side=window.sideLevel, level=window.level
        guard bass.isFinite, side.isFinite, level.isFinite, window.stamp.isFinite,
              bass>=0, side>=0, level>=0 else { return nil }
        defer {
            oldBass=bass; oldSide=side
            bassFloor += (bass-bassFloor)*0.08; sideFloor += (side-sideFloor)*0.08
        }
        let lo=bass-oldBass, lateral=side-oldSide
        let bassAttack=bass > max(0.015,bassFloor*1.37,level*0.34) && lo > max(0.0045,bassFloor*0.28)
        let sideAttack=side > max(0.014,sideFloor*1.45,level*0.30) && lateral > max(0.0045,sideFloor*0.28)
        guard level>0.009, window.stamp-last >= 0.052, bassAttack || sideAttack else { return nil }
        last=window.stamp
        return 0.32 + min(0.23,max(lo,lateral)*2.6)
    }
}

/// A brief asynchronous hardware start is not a clock seek. Keep fresh
/// requests until ready, then expire rather than replaying a late song phrase.
struct MusicHapticEngineReadinessQueue {
    private var notes: [MusicHapticTimeline.Note] = []
    private static let grace: TimeInterval = 0.095

    mutating func clear() { notes.removeAll(keepingCapacity: true) }

    mutating func modeDidChange() { notes.removeAll { !$0.authored } }
    mutating func keepLayers(vocal: Bool, accompaniment: Bool) {
        notes.removeAll { $0.authored ? !vocal : !accompaniment }
    }

    func hasFresh(at now: TimeInterval) -> Bool { notes.contains { Self.fresh($0, now: now) } }

    mutating func append(_ value: [MusicHapticTimeline.Note], at now: TimeInterval) {
        notes.removeAll { !Self.fresh($0, now: now) }
        notes.append(contentsOf: value.filter { Self.fresh($0, now: now) })
        if notes.count > 64 { notes.removeFirst(notes.count - 64) }
    }

    mutating func drain(adding value: [MusicHapticTimeline.Note], at now: TimeInterval) -> [MusicHapticTimeline.Note] {
        append(value, at: now)
        defer { clear() }
        return notes
    }

    private static func fresh(_ note: MusicHapticTimeline.Note, now: TimeInterval) -> Bool {
        note.stamp.isFinite && now - note.stamp <= grace && note.stamp - now <= 0.12
    }
}

/// Haptics use the original provider's timed units, never onscreen segments.
struct MusicLyricHapticMark: Equatable, Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let authoredStart: TimeInterval
    /// Confirmed later onsets in the same authored unit; not display marks.
    let interiorOnsets: [TimeInterval]
    let articulationGains: [TimeInterval: Float]
    let modelAligned: Bool
    /// A word/syllable onset precedes optional interior acoustic cues in
    /// the line quota, so early ornamentation cannot consume later words.
    let primaryAnchor: Bool

    init(start: TimeInterval, end: TimeInterval, authoredStart: TimeInterval? = nil,
         interiorOnsets: [TimeInterval] = [], articulationGains: [TimeInterval: Float] = [:], modelAligned: Bool = false,
         primaryAnchor: Bool = true) {
        self.start = start
        self.end = end
        self.authoredStart = authoredStart ?? start
        self.interiorOnsets = interiorOnsets
        self.articulationGains = articulationGains
        self.modelAligned = modelAligned
        self.primaryAnchor = primaryAnchor
    }

    static func authored(in lines: [TimedLyricLine]) -> [Self] {
        let marks: [Self] = lines.flatMap { line -> [Self] in
            guard line.timingKind == .precise, line.time.isFinite, line.time >= 0,
                  let duration = line.duration, duration.isFinite, duration > 0,
                  (line.time + duration).isFinite else { return [] }
            // A provider can put singer labels inside the timed text. If the
            // lyric UI did not strip them, suppress all units touching the label.
            let label = line.text.range(of: #"^\s*(?:男声|女声|合唱|全体|男|女|合|众)\s*[:：]"#,
                                        options: .regularExpression)
            var prefixCharacters = label.map { line.text.distance(from: line.text.startIndex, to: $0.upperBound) } ?? 0
            return line.syllables.compactMap { unit in
                if prefixCharacters > 0 {
                    prefixCharacters -= unit.text.count
                    return nil
                }
                guard unit.sourceTimedStart, unit.startTime.isFinite, unit.endTime.isFinite,
                      unit.startTime >= max(0, line.time - 0.12),
                      unit.endTime > unit.startTime,
                      unit.endTime <= line.time + duration + 0.25,
                      unit.text.unicodeScalars.contains(where: {
                          CharacterSet.alphanumerics.contains($0)
                      }) else { return nil }
                return Self(start: unit.startTime, end: unit.endTime)
            }
        }.sorted { $0.start == $1.start ? $0.end > $1.end : $0.start < $1.start }
        var unique: [Self] = []
        for mark in marks where unique.last?.start != mark.start { unique.append(mark) }
        return unique
    }
}


/// Retimes a known syllable only when the same recording supplies a
/// convincing attack *inside* a detected singing region. Never creates
/// syllables or interprets a pitch change by itself as a new syllable.
enum MusicLyricOnsetCalibration {
    private static let weakVocalGain: Float = 0.90
    struct Feature {
        let time: TimeInterval
        let lead: Float
        let bass: Float
        let side: Float
    }

    struct VoiceRange {
        let start: TimeInterval
        let end: TimeInterval
    }

    static func refine(_ marks: [MusicLyricHapticMark], features: [Feature],
                       voice: [VoiceRange], voicedAttack: (TimeInterval) -> Bool) -> [MusicLyricHapticMark] {
        guard features.count > 8, !voice.isEmpty else { return marks }
        var left = 3
        var voiceIndex = 0
        return marks.enumerated().map { index, mark in
            let previousGap = index == 0 ? 1 : mark.start - marks[index - 1].start
            let followingGap = index + 1 == marks.count ? 1 : marks[index + 1].start - mark.start
            // Both adjacent onsets can move; retain at least 62% of the
            // authored gap so the existing short double tick still fits.
            let limit = min(0.065, 0.19 * min(previousGap, followingGap))
            guard limit >= 0.012 else { return mark }
            let low = mark.start - limit
            let high = min(mark.end - 0.030, mark.start + limit)
            while left < features.count - 4 && features[left].time < low { left += 1 }
            while voiceIndex < voice.count && voice[voiceIndex].end < low { voiceIndex += 1 }
            guard left < features.count - 4,
                  voiceIndex < voice.count, voice[voiceIndex].start <= high else { return mark }
            var candidates: [(time: TimeInterval, score: Float)] = []
            for k in left..<(features.count - 4) {
                let frame = features[k]
                if frame.time > high { break }
                guard voice[voiceIndex...].prefix(while: { $0.start <= frame.time })
                    .contains(where: { $0.end >= frame.time + 0.030 }) else { continue }
                let before = (features[k - 3].lead + features[k - 2].lead + features[k - 1].lead) / 3
                let after = (features[k + 1].lead + features[k + 2].lead + features[k + 3].lead) / 3
                let rise = after - before
                let bassRise = features[k + 2].bass - features[k - 2].bass
                let sideRise = features[k + 2].side - features[k - 2].side
                let strongestNeighbor = max(features[k - 1].lead - features[k - 2].lead,
                                            features[k + 1].lead - frame.lead)
                let localRise = frame.lead - features[k - 1].lead
                // Reject gradual swells/echo tails, bass-dominated hits,
                // off-center changes and an isolated single-frame transient.
                guard after > 0.006, rise >= max(0.003, before * 0.52),
                      localRise > max(0.0015, rise * 0.22),
                      localRise >= strongestNeighbor,
                      rise > max(0, bassRise) * 1.3,
                      rise > max(0, sideRise) * 1.25,
                      features[k + 4].lead >= max(before * 1.20, after * 0.55) else { continue }
                candidates.append((frame.time, localRise / max(0.003, before)))
            }
            guard let peak = candidates.max(by: { $0.score < $1.score }),
                  abs(peak.time - mark.start) >= 0.010,
                  !candidates.contains(where: {
                      abs($0.time - peak.time) > 0.018 && $0.score >= peak.score * 0.70
                  }), voicedAttack(peak.time) else { return mark }
            return .init(start: peak.time, end: mark.end, authoredStart: mark.authoredStart)
        }
    }

    /// A lyric unit can contain a short run of syllables. Add only
    /// strong new articulations supported by the exact playback recording.
    static func verifiedInteriorOnsets(_ marks: [MusicLyricHapticMark], features: [Feature],
                                       voice: [VoiceRange], voicedAttack: (TimeInterval) -> Bool)
        -> [MusicLyricHapticMark] {
        guard features.count >= 10, !voice.isEmpty else { return marks }
        var frameIndex = 4
        var voiceIndex = 0
        let minimumGap = 0.044
        return marks.enumerated().map { i, mark in
            let nextStart = i+1 < marks.count ? marks[i+1].start : Double.infinity
            let low = mark.start + minimumGap
            let high = min(mark.end - 0.038, nextStart - minimumGap)
            guard high.isFinite, high >= low else { return mark }
            while frameIndex < features.count - 4 && features[frameIndex].time < low { frameIndex += 1 }
            guard frameIndex < features.count - 4 else { return mark }
            var confirmed: [(time: TimeInterval, energy: Float)] = []
            for k in frameIndex..<(features.count - 4) {
                let f = features[k]
                if f.time > high { break }
                guard f.time >= (confirmed.last?.time ?? mark.start) + minimumGap - 0.000001 else { continue }
                while voiceIndex < voice.count && voice[voiceIndex].end < f.time { voiceIndex += 1 }
                guard voiceIndex < voice.count,
                      voice[voiceIndex...].prefix(while: { $0.start <= f.time })
                        .contains(where: { $0.end >= f.time + 0.036 }) else { continue }
                let early = (features[k-4].lead + features[k-3].lead) * 0.5
                let valley = (features[k-2].lead + features[k-1].lead) * 0.5
                let after = (features[k+1].lead + features[k+2].lead) * 0.5
                let edge = f.lead - features[k-1].lead
                let rise = after - valley
                // Seed with a real gap/release, not pitch modulation or a
                // smooth volume rise; then require voiced, sustained re-entry.
                guard after >= 0.009, valley < after * 0.50, valley <= max(0.004, early * 0.66),
                      rise >= 0.005, edge >= max(0.0025, rise * 0.27),
                      edge >= features[k+1].lead - f.lead,
                      rise > max(0, features[k+2].bass - features[k-2].bass) * 1.55,
                      rise > max(0, features[k+2].side - features[k-2].side) * 1.45,
                      features[k+3].lead >= after * 0.55, voicedAttack(f.time) else { continue }
                confirmed.append((f.time, after))
            }
            guard !confirmed.isEmpty else { return mark }
            // One common reference for the word, so pitch changes cannot
            // invert a clearly audible strong–weak–strong articulation.
            let firstEnd = min(confirmed[0].time - 0.012, mark.start + 0.055)
            let firstIndex = max(0, frameIndex - 9)
            let firstFrames = features[firstIndex...].prefix(while: { $0.time <= firstEnd })
                .filter { $0.time >= mark.start + 0.006 }
            let initial = firstFrames.isEmpty ? confirmed[0].energy
                : firstFrames.map(\.lead).reduce(0, +) / Float(firstFrames.count)
            let peak = max(initial, confirmed.map(\.energy).max() ?? 0.009)
            let levels = [(time: mark.start, energy: initial)] + confirmed
            let gains = Dictionary(uniqueKeysWithValues: levels.map {
                ($0.time, $0.energy <= peak * 0.68 ? weakVocalGain : 1)
            })
            return .init(start: mark.start, end: mark.end, authoredStart: mark.authoredStart,
                         interiorOnsets: confirmed.map(\.time), articulationGains: gains)
        }
    }

    /// If the provider already wrote three separate units, preserve the same
    /// measured strong–weak–strong relationship without adding extra taps.
    static func neighboringAccents(_ marks: [MusicLyricHapticMark], features: [Feature],
                                   voice: [VoiceRange]) -> [MusicLyricHapticMark] {
        guard marks.count >= 3, !features.isEmpty, !voice.isEmpty else { return marks }
        var frame = 0, voiceIndex = 0
        let energies = marks.map { mark -> Float in
            let lo = mark.start + 0.010
            let hi = min(mark.start + 0.045, mark.end)
            while voiceIndex < voice.count && voice[voiceIndex].end < lo { voiceIndex += 1 }
            guard voiceIndex < voice.count,
                  voice[voiceIndex...].prefix(while: { $0.start <= lo }).contains(where: { $0.end >= hi }) else { return 0 }
            while frame < features.count && features[frame].time < lo { frame += 1 }
            let sample = features[frame...].prefix { $0.time <= hi }
            guard sample.count >= 2 else { return 0 }
            return sample.reduce(0) { sum, feature in sum + max(0, feature.lead - feature.bass * 0.22 - feature.side * 0.25) }
                / Float(sample.count)
        }
        var result = marks
        for i in 1..<(marks.count-1) {
            let triple = (i-1)...(i+1)
            guard triple.allSatisfy({ marks[$0].interiorOnsets.isEmpty && result[$0].articulationGains.isEmpty }),
                  (0.048...0.31).contains(marks[i].start - marks[i-1].start),
                  (0.048...0.31).contains(marks[i+1].start - marks[i].start),
                  marks[i].start - marks[i-1].end < 0.15, marks[i+1].start - marks[i].end < 0.15,
                  energies[i] >= 0.007, energies[i] <= min(energies[i-1], energies[i+1]) * 0.68,
                  min(energies[i-1], energies[i+1]) >= max(energies[i-1], energies[i+1]) * 0.60 else { continue }
            for j in triple {
                let old = marks[j]
                result[j] = .init(start: old.start, end: old.end, authoredStart: old.authoredStart,
                                  articulationGains: [old.start: j == i ? weakVocalGain : 1])
            }
        }
        return result
    }

    static func confirmsBriefArticulation(_ time: TimeInterval, signal: [Float], rate: Double) -> Bool {
        guard time.isFinite, time >= 0, (2_000...8_000).contains(rate), signal.count > 2 else { return false }
        // Two overlapping 36 ms voiced windows fit a short syllable without
        // asking for a sustained note. Normalize rate for low vocal registers.
        let sampleRate = 3_000.0
        let size = 108
        func pitch(at begin: TimeInterval) -> Float? {
            guard (begin + Double(size) / sampleRate) * rate < Double(signal.count - 1) else { return nil }
            var samples: [Float] = []
            samples.reserveCapacity(size)
            for i in 0..<size {
                let position = (begin + Double(i) / sampleRate) * rate
                let index = Int(position)
                let fraction = Float(position - Double(index))
                samples.append(signal[index] + (signal[index+1] - signal[index]) * fraction)
            }
            return MusicPitchEstimate.frequency(samples, rate: sampleRate, windowLength: size)
        }
        guard let a = pitch(at: time + 0.004), let b = pitch(at: time + 0.015) else { return false }
        return max(a,b) <= min(a,b) * 1.18
    }

    static func confirmsVoicedAttack(_ time: TimeInterval, signal: [Float], rate: Double) -> Bool {
        guard (2_000...5_000).contains(rate), time.isFinite, time >= 0 else { return false }
        let window = MusicPitchEstimate.sustainedWindow
        func pitch(start: TimeInterval) -> Float? {
            let first = Int((start * rate).rounded())
            guard first >= 0, first + window <= signal.count else { return nil }
            return MusicPitchEstimate.frequency(Array(signal[first..<(first + window)]),
                                                rate: rate, windowLength: window)
        }
        // Spectral attacks alone (kick, snare, cymbal) cannot move a word.
        // Demand persistent voicing just after the new articulation.
        guard let first = pitch(start: time + 0.008),
              let second = pitch(start: time + 0.033) else { return false }
        return max(first, second) <= min(first, second) * 1.16
    }
}

/// The signal used for a vocal point changes independently of the other
/// haptic layers. A valid stem waiting for its analysis must NOT be mistaken
/// for a track without a stem (the latter may still use the mix estimator).
enum MusicVocalPointSource: Equatable {
    case authored, isolated, waitingForIsolated, mixed

    static func resolve(timedClock: Bool, hasIsolatedStem: Bool, analysisReady: Bool) -> Self {
        if timedClock { return .authored }
        if hasIsolatedStem { return analysisReady ? .isolated : .waitingForIsolated }
        return .mixed
    }
}

/// Acoustic-only articulation detector for the separated vocal track.
/// Pitch confirms a voiced attack and supplies touch intensity; it never
/// opens the gate. A held vowel may glide across notes or vibrato without
/// generating additional dots. Only a sufficiently deep, sustained energy
/// valley followed by a real attack (or an actual quiet restart) rearms
/// another pronunciation. This deliberately favors not inventing syllables
/// when the acoustic evidence is ambiguous and no lyrics are available.
struct MusicIsolatedVocalArticulation {
    struct Hit {
        let onset: TimeInterval
        let strength: Float
    }

    private var armed = true
    private var restartFromSilence = true
    private var peak: Float = 0
    private var previousLevel: Float = 0
    private var valleyStart: TimeInterval?
    private var valleyMinimum: Float = 0
    private var pendingOnset: TimeInterval?
    private var lastHit: TimeInterval = -.infinity
    private var lastStamp: TimeInterval?

    mutating func advance(level: Float, melody: Float, pitch: Float?, stamp: TimeInterval) -> Hit? {
        guard level.isFinite, level >= 0, melody.isFinite, melody >= 0, stamp.isFinite else { return nil }
        if let previous = lastStamp, stamp <= previous || stamp - previous > 0.15 {
            self = Self()
        }
        lastStamp = stamp
        let rise = level - previousLevel
        defer { previousLevel = level }
        let quiet: Float = 0.0035
        let gate: Float = 0.004
        peak = max(level, peak * 0.996)

        if !armed {
            // Absolute full-band energy, unlike pitch-band energy, changes
            // little when a sustained vowel shifts musical note.
            let isValley = level <= max(quiet, peak * 0.36)
            if isValley {
                if valleyStart == nil { valleyStart = stamp; valleyMinimum = level }
                valleyMinimum = min(valleyMinimum, level)
                // A single quiet window or ordinary envelope ripples are
                // insufficient. Require an independent articulation valley.
                if let start = valleyStart, stamp - start >= 0.022 {
                    armed = true
                    restartFromSilence = level <= quiet
                    pendingOnset = nil
                }
            } else {
                valleyStart = nil
            }
            return nil
        }

        if level <= quiet {
            restartFromSilence = true
            valleyMinimum = level
            pendingOnset = nil
            return nil
        }
        if pendingOnset == nil {
            let genuineRise = level >= valleyMinimum + max(0.003, peak * 0.10)
                && rise >= max(0.0018, peak * 0.04)
            guard level > gate,
                  (restartFromSilence && rise > 0) || genuineRise else { return nil }
            pendingOnset = stamp
        }
        guard let onset = pendingOnset else { return nil }
        if stamp - onset > 0.095 {
            // Unpitched attacks without an ensuing vowel are not counted.
            // Do not let a later pitch change in the same held sound retry.
            pendingOnset = nil
            armed = false
            valleyStart = nil
            return nil
        }
        guard let pitch, pitch.isFinite, (78...850).contains(pitch),
              level > gate, melody > 0.0026, stamp - lastHit >= 0.046 else { return nil }
        armed = false
        restartFromSilence = false
        pendingOnset = nil
        valleyStart = nil
        peak = level
        lastHit = stamp
        return .init(onset: onset, strength: MusicNoteRhythm.strength(pitch: pitch))
    }
}

/// The complete, validated Kim vocal CAF is sampled once on a cancellable
/// utility worker. Neither the audio callback nor a UI frame opens the file,
/// runs inference or calculates a pitch for this analysis. Media times here
/// are recording times, not lyric timestamps; silence produces no dots.
struct MusicIsolatedVocalAnalysis: Sendable {
    struct Feature: Sendable {
        let pitch: Float?
        let level: Float
        let bass: Float
        let melody: Float
        static let silent = Self(pitch: nil, level: 0, bass: 0, melody: 0)
    }
    struct Point: Sendable {
        let time: TimeInterval
        let strength: Float
        let gain: Float
    }

    let features: [Feature]
    let points: [Point]
    let interval: TimeInterval
    let duration: TimeInterval

    static func analyze(_ pcm: MusicSingingPCM) -> Self? {
        var result: Self?
        pcm.withVocalSamples { samples in
            result = analyzeInterleavedStereo(samples, frames: pcm.frames, rate: MusicSingingPCM.rate)
        }
        return result
    }

    static func analyzeInterleavedStereo(_ samples: UnsafePointer<Float>, frames: Int, rate: Double) -> Self? {
        guard frames > 0, rate.isFinite, (8_000...192_000).contains(rate),
              Double(frames) / rate <= 7200 else { return nil }
        let stride = max(1, Int(rate / 3_000))
        let decimatedRate = rate / Double(stride)
        let hop = max(1, Int((decimatedRate * MusicHapticWindowQueue.interval).rounded()))
        let interval = Double(hop * stride) / rate
        let highAlpha = Float(1 - exp(-2 * .pi * 870 / decimatedRate))
        let lowAlpha = Float(1 - exp(-2 * .pi * 115 / decimatedRate))
        let count = MusicPitchEstimate.window
        var history = [Float](repeating: 0, count: count)
        var linear = history
        var index = 0, validCount = 0, measured = 0
        var spectral: Float = 0, low: Float = 0
        var energy: Float = 0, lowEnergy: Float = 0, leadEnergy: Float = 0
        var peak: Float = 0
        var detector = MusicIsolatedVocalArticulation()
        var features: [Feature] = []
        var points: [Point] = []
        features.reserveCapacity(min(600_000, frames / (hop * stride) + 1))

        var frame = 0
        while frame < frames {
            if measured == 0, Task.isCancelled { return nil }
            // Average the decimation interval before pitch analysis. For
            // ordinary stereo voices retain both channels rather than using
            // only one side of the isolated signal.
            let end = min(frames, frame + stride)
            var center: Float = 0, absoluteLevel: Float = 0
            for i in frame..<end {
                let a = samples[i * 2], b = samples[i * 2 + 1]
                let l = a.isFinite ? a : 0, r = b.isFinite ? b : 0
                center += l * 0.60 + r * 0.40
                absoluteLevel += (abs(l) + abs(r)) * 0.5
            }
            let inverse = 1 / Float(end - frame)
            spectral += (center * inverse - spectral) * highAlpha
            low += (spectral - low) * lowAlpha
            let lead = spectral - low * 0.74
            history[index] = lead
            index = (index + 1) % count
            validCount = min(validCount + 1, count)
            energy += absoluteLevel * inverse
            lowEnergy += abs(low)
            leadEnergy += abs(lead)
            measured += 1
            frame = end

            guard measured == hop || frame == frames else { continue }
            let scale = 1 / Float(measured)
            let level = energy * scale, bass = lowEnergy * scale, melody = leadEnergy * scale
            let stamp = Double(frame) / rate
            let pitch: Float?
            if level > 0.004, melody > 0.0026, validCount >= MusicPitchEstimate.articulationWindow {
                for i in 0..<count { linear[i] = history[(index + i) % count] }
                pitch = MusicPitchEstimate.voicedFrequency(linear, rate: decimatedRate, validCount: validCount)
            } else { pitch = nil }
            features.append(.init(pitch: pitch, level: level, bass: bass, melody: melody))
            // Pitch is an intensity input, not a pronunciation boundary.
            // The vocal-only envelope/restart gate supplies the taps;
            // relative envelope gain preserves weak/strong articulation.
            peak = max(level, peak * 0.996)
            if let hit = detector.advance(level: level, melody: melody, pitch: pitch, stamp: stamp) {
                let gain = 0.90 + 0.10 * min(1, level / max(0.004, peak))
                // Backdating uses the detector's actual observed onset,
                // never an invented interval or earlier pre-attack sample.
                let time = max((points.last?.time ?? -.infinity) + 0.000001, hit.onset)
                points.append(.init(time: time, strength: hit.strength, gain: gain))
            }
            energy = 0; lowEnergy = 0; leadEnergy = 0; measured = 0
        }
        guard !Task.isCancelled else { return nil }
        return .init(features: features, points: points, interval: interval, duration: Double(frames) / rate)
    }

    func feature(at mediaTime: TimeInterval) -> Feature {
        guard mediaTime.isFinite, mediaTime >= 0, mediaTime <= duration, !features.isEmpty else { return .silent }
        // Each feature summarizes the preceding hop, ending at its index's
        // timestamp. Use the containing hop, not an adjacent mix buffer.
        let i = min(features.count - 1, max(0, Int(mediaTime / interval)))
        return features[i]
    }
}

/// Project the isolated events onto fresh rendered PCM using the same deck
/// clock as lyrics. Never use lyric offset, never double a timed lyric, never
/// emit a model-alignment badge, and never replay skipped positions.
struct MusicIsolatedVocalPointCursor {
    private var next: Int?
    private var previous: (media: MusicLyricHapticCursor.Media, stamp: TimeInterval)?

    mutating func reset() { next = nil; previous = nil }

    mutating func advance(_ analysis: MusicIsolatedVocalAnalysis, media: MusicLyricHapticCursor.Media?,
                          stamp: TimeInterval, now: TimeInterval,
                          notBefore: TimeInterval = -.infinity) -> MusicHapticTimeline.Note? {
        guard let media, media.time.isFinite, media.time >= 0, media.rate.isFinite,
              (0.25...4).contains(media.rate), stamp.isFinite, now.isFinite else { reset(); return nil }
        if let old = previous {
            let elapsed = stamp - old.stamp
            if elapsed < 0 || elapsed > 0.15 || media.rate != old.media.rate ||
                abs(media.time - (old.media.time + elapsed * old.media.rate)) > 0.12 { reset() }
        }
        previous = (media, stamp)
        let points = analysis.points
        if next == nil {
            let earliest = media.time - 0.014 * media.rate
            var lo = 0, hi = points.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if points[mid].time < earliest { lo = mid + 1 } else { hi = mid }
            }
            next = lo
        }
        guard var i = next else { return nil }
        while i < points.count {
            let point = points[i]
            let age = (media.time - point.time) / media.rate
            if age < -0.024 { break }
            i += 1
            next = i
            let target = stamp - age
            guard age <= 0.055, now - target <= 0.095, target >= notBefore else { continue }
            return .init(stamp: target, strength: point.strength, authored: true,
                         allowsLyricDouble: false, accentGain: point.gain, modelAligned: false)
        }
        next = i
        return nil
    }
}

/// A fallback without a separated stem may spend only the remaining lyric
/// units of the active line. Seeking never replays the leading units.
struct MusicLyricFallbackQuota {
    private var index: Int?
    private var used = 0
    private var lastMedia: Double?
    mutating func reset() { self = .init() }
    mutating func claim(row: Int, start: Double, end: Double, quota: Int,
                        reserved: Int, media: Double) -> Bool {
        guard media.isFinite, end > start, start <= media, media < end else { return false }
        let available = max(0, quota - reserved)
        guard available > 0 else { return false }
        let backwards = lastMedia.map({ media < $0 - 0.05 }) == true
        if index != row || backwards {
            // A normal next-row transition gets the full budget even when
            // the singer enters late. Only a discontinuity conservatively
            // reserves the part of the row preceding the new position.
            let enteringMidRow = index == nil || backwards
            index = row
            let fraction = enteringMidRow ? max(0, min(1, (media - start) / (end - start))) : 0
            used = min(available, Int(Double(available) * fraction))
        }
        lastMedia = media
        guard used < available else { return false }
        used += 1
        return true
    }
}

/// Bridges the deck's current rendered-frame media clock to PCM host time.
/// It can absorb a small mixer-buffer sampling discrepancy, but never walks
/// through a seek as if the skipped lyric units had actually played.
struct MusicLyricHapticCursor {
    struct Media: Equatable {
        let time: TimeInterval
        let rate: Double
    }

    private struct Point {
        let start: TimeInterval
        let authoredStart: TimeInterval
        let primary: Bool
        let accent: Float?
        let modelAligned: Bool
    }

    private(set) var marks: [MusicLyricHapticMark] = []
    private var points: [Point] = []
    private var lastConsumedMedia = -Double.infinity
    private var offset = 0.0
    private var next: Int?
    private var anchor: (stamp: TimeInterval, media: Media)?
    private var lastRawProgress: (time: TimeInterval, firstStamp: TimeInterval)?
    var clockAvailable: Bool { anchor != nil }
    private var lastAccepted = -Double.infinity

    /// Recording clock without user lyric offset. Only available when the
    /// real playback projection passed the freshness and seek checks.
    func recordingMedia(at stamp: TimeInterval) -> Media? {
        guard let anchor, stamp.isFinite else { return nil }
        return .init(time: anchor.media.time + (stamp - anchor.stamp) * anchor.media.rate,
                     rate: anchor.media.rate)
    }

    @discardableResult
    mutating func replace(_ value: [MusicLyricHapticMark], offset: TimeInterval) -> Bool {
        let offset = offset.isFinite ? offset : 0
        guard marks != value || self.offset != offset else { return false }
        marks = value
        rebuildPoints()
        self.offset = offset
        reset()
        return true
    }

    mutating func replaceFutureStarts(_ value: [MusicLyricHapticMark], after cutoff: TimeInterval) {
        guard cutoff.isFinite else { return }
        // Late audio calibration may coexist with model marks whose word
        // count is different. Match uniquely on provider anchor, not index.
        let byAuthored = Dictionary(grouping: value, by: \.authoredStart)
        // Keep the clock and cursor. Nothing queued or about to play is
        // replayed or dropped when the analysis worker returns.
        for index in marks.indices {
            let old = marks[index]
            guard !old.modelAligned, let options = byAuthored[old.authoredStart], options.count == 1,
                  let new = options.first, !new.modelAligned else { continue }
            let keepOldStart = min(old.start, new.start) <= cutoff
            let start = keepOldStart ? old.start : new.start
            let previousStart = index > 0 ? marks[index - 1].start : -.infinity
            let nextStart = index + 1 < marks.count ? marks[index + 1].start : .infinity
            guard start >= previousStart, start <= nextStart, new.end > start else { continue }
            let extras = old.interiorOnsets.filter { $0 <= cutoff } + new.interiorOnsets.filter { $0 > cutoff }
            var accents: [TimeInterval: Float] = [:]
            accents[start] = keepOldStart ? old.articulationGains[start] : new.articulationGains[start]
            for time in extras { accents[time] = time <= cutoff ? old.articulationGains[time] : new.articulationGains[time] }
            marks[index] = .init(start: start, end: new.end, authoredStart: new.authoredStart,
                                 interiorOnsets: extras, articulationGains: accents, modelAligned: false)
        }
        let hadCursor = next != nil
        rebuildPoints()
        if hadCursor { next = lowerBound(lastConsumedMedia + 0.000001) }
    }

    /// Model output may contain more syllables than the provider timing.
    /// Keep the consumed prefix and playback clock when the new list arrives.
    mutating func replaceFutureModelMarks(_ value: [MusicLyricHapticMark], after cutoff: TimeInterval) {
        guard cutoff.isFinite else { return }
        let boundary = max(cutoff, lastConsumedMedia)
        let prior = marks.filter { $0.start <= boundary }
        let future = value.filter { $0.start > boundary }
        marks = prior + future
        let hadCursor = next != nil
        rebuildPoints()
        if hadCursor { next = lowerBound(lastConsumedMedia + 0.000001) }
    }

    /// Never spend more than the line quota across a late source/analysis
    /// handoff. Consumed/near-future points are immutable; only the remaining
    /// budget can be replaced. The clock itself does not reset.
    mutating func replaceFutureConstrainedMarks(_ value: [MusicLyricHapticMark],
                                                rows: [MusicLyricVocalPlan.Row], after cutoff: TimeInterval) {
        guard cutoff.isFinite else { return }
        let boundary = max(cutoff, lastConsumedMedia)
        let prior = marks.filter { $0.start <= boundary }
        var used = Array(repeating: 0, count: rows.count)
        func rowIndex(_ time: Double) -> Int? {
            var low = 0, high = rows.count
            while low < high {
                let mid = (low + high) / 2
                if rows[mid].start <= time { low = mid + 1 } else { high = mid }
            }
            let previous=low-1
            if previous >= 0, time < rows[previous].end { return previous }
            if low < rows.count, rows[low].start-time <= 0.35 { return low }
            if previous >= 0, time-rows[previous].end <= 0.15 { return previous }
            return nil
        }
        for mark in prior {
            if let i = rowIndex(mark.authoredStart) { used[i] += 1 }
        }
        var future: [MusicLyricHapticMark] = []
        for mark in value where mark.start > boundary {
            guard let i = rowIndex(mark.authoredStart), used[i] < rows[i].quota else { continue }
            used[i] += 1
            future.append(mark)
        }
        marks = prior + future
        let hadCursor = next != nil
        rebuildPoints()
        if hadCursor { next = lowerBound(lastConsumedMedia + 0.000001) }
    }

    private mutating func rebuildPoints() {
        points = marks.enumerated().flatMap { i, mark -> [Point] in
            let limit = min(mark.end, i+1 < marks.count ? marks[i+1].start : Double.infinity)
            var result = [Point(start: mark.start, authoredStart: mark.authoredStart, primary: true,
                                accent: mark.articulationGains[mark.start], modelAligned: mark.modelAligned)]
            for time in mark.interiorOnsets where time.isFinite && time > mark.start && time < limit {
                guard let last = result.last, time - last.start > 0.000001 else { continue }
                result.append(.init(start: time, authoredStart: time, primary: false, accent: mark.articulationGains[time], modelAligned: mark.modelAligned))
            }
            return result
        }
    }

    private func lowerBound(_ time: TimeInterval) -> Int {
        var lower = 0, upper = points.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if points[mid].start < time { lower = mid + 1 } else { upper = mid }
        }
        return lower
    }

    mutating func reset() {
        invalidateProjection()
        lastRawProgress = nil
        lastAccepted = -.infinity
    }

    private mutating func invalidateProjection() {
        next = nil
        lastConsumedMedia = -.infinity
        anchor = nil
    }

    mutating func align(_ media: Media?, newestPCM: TimeInterval, now: TimeInterval) {
        guard let media, media.time.isFinite, media.time >= 0,
              media.rate.isFinite, (0.25...4).contains(media.rate), newestPCM.isFinite,
              now.isFinite, now - newestPCM <= 0.115, newestPCM - now <= 0.12 else {
            invalidateProjection()
            lastRawProgress = nil
            return
        }
        if let raw = lastRawProgress, abs(media.time - raw.time) <= 0.001 {
            // Mixer callbacks alone are not proof that the media clock is
            // advancing (e.g. a deck returns the same progress repeatedly).
            if newestPCM - raw.firstStamp > 0.09 {
                invalidateProjection()
                return
            }
        } else {
            lastRawProgress = (media.time, newestPCM)
        }
        if let old = anchor {
            let estimate = old.media.time + (newestPCM - old.stamp) * old.media.rate
            let drift = media.time - estimate
            if abs(drift) > 0.12 || media.rate != old.media.rate || newestPCM < old.stamp {
                invalidateProjection()
                lastAccepted = -.infinity
            } else {
                let correction = min(0.006, max(-0.006, drift * 0.22))
                anchor = (newestPCM, Media(time: estimate + correction, rate: media.rate))
                return
            }
        }
        anchor = (newestPCM, media)
    }

    func hasTimedVocal(at stamp: TimeInterval) -> Bool {
        guard let anchor, stamp.isFinite, !marks.isEmpty else { return false }
        let media = anchor.media.time + (stamp - anchor.stamp) * anchor.media.rate + offset
        var lo = 0, hi = marks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if marks[mid].start <= media + 0.028 { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return false }
        return media <= marks[lo - 1].end + 0.020
    }

    /// A held contour is additional mix evidence, never a subdivision of
    /// authored timing. Use the same media projection as that lyric cursor.
    func isInsideHeldWord(at stamp: TimeInterval) -> Bool {
        guard let anchor, stamp.isFinite, !marks.isEmpty else { return false }
        let media = anchor.media.time + (stamp - anchor.stamp) * anchor.media.rate + offset
        var lower = 0, upper = marks.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if marks[mid].start <= media { lower = mid + 1 }
            else { upper = mid }
        }
        guard lower > 0 else { return false }
        let word = marks[lower - 1]
        return (word.end - word.start >= 0.16) && (media - word.start >= 0.048 * anchor.media.rate)
            && media <= word.end
    }

    /// Reserve only the immediate motor-spacing neighborhood for a lyric.
    /// The musical detector remains active outside of that neighborhood.
    func conflictsWithAuthoredMark(at stamp: TimeInterval) -> Bool {
        guard let anchor, stamp.isFinite, !marks.isEmpty else { return false }
        let media = anchor.media.time + (stamp - anchor.stamp) * anchor.media.rate + offset
        let tolerance = 0.047 * anchor.media.rate
        var lower = 0, upper = marks.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if marks[mid].start < media - tolerance { lower = mid + 1 } else { upper = mid }
        }
        return lower < marks.count && marks[lower].start <= media + tolerance
    }

    func matchesInteriorOnset(at stamp: TimeInterval) -> Bool {
        guard let anchor, stamp.isFinite else { return false }
        let media = anchor.media.time + (stamp - anchor.stamp) * anchor.media.rate + offset
        let window = 0.020 * anchor.media.rate
        var i = lowerBound(media - window)
        while i < points.count && points[i].start <= media + window {
            if !points[i].primary { return true }
            i += 1
        }
        return false
    }

    mutating func advance(stamp: TimeInterval, pitch: Float?, level: Float, bass: Float,
                          melody: Float, now: TimeInterval) -> MusicHapticTimeline.Note? {
        guard let anchor, !marks.isEmpty, stamp.isFinite, now.isFinite else { return nil }
        let media = anchor.media.time + (stamp - anchor.stamp) * anchor.media.rate + offset
        // On initial load, resume or seek, never replay a word already passed.
        if next == nil { next = lowerBound(media - 0.014 * anchor.media.rate) }
        guard var index = next else { return nil }
        while index < points.count {
            let mark = points[index]
            let age = (media - mark.start) / anchor.media.rate
            // A short lookahead fits the existing 24ms poll and avoids
            // turning the intended 50ms cadence into polling jitter.
            if age < -0.024 { break }
            lastConsumedMedia = mark.start
            let target = stamp - age
            if age > 0.055 || now - target > 0.095 || target - lastAccepted <= 0.000_001 {
                index += 1
                continue
            }
            next = index
            // Authored timing sets the rhythm even on quiet/obscured words.
            // The mix can color the transient; it never vetoes the word.
            let notePitch = level > 0.004 && melody > max(0.0026, bass * 0.33) ? pitch : nil
            next = index + 1
            lastAccepted = target
            let nextGap = points.indices.contains(index + 1)
                ? (points[index + 1].authoredStart - mark.authoredStart) / anchor.media.rate : nil
            let strength = MusicNoteRhythm.strength(pitch: mark.accent == nil ? notePitch : nil)
            return .init(stamp: target, strength: strength, authored: true, nextLyricGap: nextGap,
                         allowsLyricDouble: mark.primary, accentGain: mark.accent ?? 1, modelAligned: mark.modelAligned)
        }
        next = index
        return nil
    }
}

/// Use authored words plus real audio attacks outside their motor-spacing
/// neighborhood. A clock outage uses real attacks instead of old lyric marks;
/// bail out on duplicates at the handoff when a clock disappears or resumes.
struct MusicHapticSourceArbiter {
    enum Mode: String { case authored, audioBetweenLyrics, audioWithoutLyrics, audioClockFallback }
    private var last: (stamp: TimeInterval, mode: Mode)?

    mutating func select(authored: MusicHapticTimeline.Note?, audio: MusicHapticTimeline.Note?,
                         clockAvailable: Bool, nearAuthored: Bool, now: TimeInterval,
                         hapticMode: MusicHapticMode = .fullMix) -> (Mode, MusicHapticTimeline.Note?) {
        if !clockAvailable { return (.audioClockFallback, take(audio, mode: .audioClockFallback, now: now)) }
        if let authored { return (.authored, take(authored, mode: .authored, now: now)) }
        if let audio, hapticMode.includesAudio(clockAvailable: true, nearAuthored: nearAuthored) {
            return (.audioBetweenLyrics, take(audio, mode: .audioBetweenLyrics, now: now))
        }
        return (.authored, nil)
    }

    mutating func take(_ candidate: MusicHapticTimeline.Note?, mode: Mode,
                       now: TimeInterval) -> MusicHapticTimeline.Note? {
        guard let candidate, candidate.stamp.isFinite, now - candidate.stamp <= 0.095 else { return nil }
        if let last {
            let clockBoundary = (last.mode == .audioClockFallback) != (mode == .audioClockFallback)
            let minimum = clockBoundary ? 0.065 : 0.046
            if mode == .authored {
                // Inferred notes and the old motor-spacing rule must not
                // discard distinct, provider-authored lyric timestamps.
                if last.mode == .authored, candidate.stamp - last.stamp <= 0.000_001 { return nil }
            } else {
                guard candidate.stamp - last.stamp >= minimum else { return nil }
            }
        }
        last = (candidate.stamp, mode)
        return candidate
    }
}

// A background-capable audio session may still be running when Core Haptics
// stops. Do not confuse a recoverable haptic error with iOS suspension.
struct MusicHapticBackgroundRecovery {
    enum Stop: Sendable { case idle, suspended, transient }
    enum Action: Equatable { case noteDriven, retry(TimeInterval), waitForForeground }
    private var backgroundFailures = 0
    private var foregroundFailures = 0

    mutating func foreground() { backgroundFailures = 0; foregroundFailures = 0 }
    mutating func didOutput() { foregroundFailures = 0 }

    mutating func after(_ reason: Stop, foreground: Bool) -> Action {
        switch reason {
        case .idle: return .noteDriven
        case .suspended: return foreground ? .retry(0.5) : .waitForForeground
        case .transient:
            if foreground {
                foregroundFailures = min(foregroundFailures + 1, 3)
                return .retry(foregroundFailures == 1 ? 0.5 : foregroundFailures == 2 ? 1.5 : 4)
            }
            backgroundFailures += 1
            switch backgroundFailures {
            case 1: return .retry(0.5)
            case 2: return .retry(1.5)
            default: return .waitForForeground
            }
        }
    }
}

/// Never reopen haptics for a paused, buffering, or seeking deck.
struct MusicHapticForegroundRecovery {
    private var pending = false
    mutating func enteredForeground() { pending = true }
    mutating func leftForeground() { pending = false }
    mutating func consume(playing: Bool, active: Bool) -> Bool {
        guard pending, playing, active else { return false }
        pending = false
        return true
    }
}

// Reconcile a foreground Play request only after the deck confirms playback.
struct MusicHapticManualResumeRecovery {
    private var requested = false
    private var lostEngine = false

    mutating func request(foreground: Bool) { requested = foreground }
    mutating func cancelRequest() { requested = false }
    mutating func engineLost() { lostEngine = true }
    mutating func engineStarted() { lostEngine = false }

    mutating func confirm(playing: Bool, foreground: Bool, gated: Bool) -> Bool {
        guard requested && playing else { return false }
        requested = false
        return foreground && (gated || lostEngine)
    }
}

import AVFoundation
import Combine
import CoreHaptics
import Darwin
import UIKit
import os
import SoundAnalysis

/// Apple's on-device sound classifier supplies coarse singing ranges; local
/// PCM envelopes supply short attack candidates. Neither is stem separation.
enum MusicLyricOnsetFileAnalysis {
    private final class Observer: NSObject, SNResultsObserving {
        private let lock = NSLock()
        private let labels: [String]
        private var ranges: [MusicLyricOnsetCalibration.VoiceRange] = []

        init(labels: [String]) { self.labels = labels }

        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let result = result as? SNClassificationResult,
                  labels.contains(where: {
                      (result.classification(forIdentifier: $0)?.confidence ?? 0) >= 0.72
                  }) else { return }
            let start = result.timeRange.start.seconds
            let end = CMTimeRangeGetEnd(result.timeRange).seconds
            guard start.isFinite, end.isFinite, end > start else { return }
            lock.lock()
            ranges.append(.init(start: start, end: end))
            lock.unlock()
        }

        func snapshot() -> [MusicLyricOnsetCalibration.VoiceRange] {
            lock.lock()
            defer { lock.unlock() }
            return ranges.sorted { $0.start < $1.start }
        }
    }

    private final class AnalyzerHandle: @unchecked Sendable {
        let analyzer: SNAudioFileAnalyzer
        init(_ analyzer: SNAudioFileAnalyzer) { self.analyzer = analyzer }
    }

    static func analyze(_ url: URL, marks: [MusicLyricHapticMark],
                        adjustExisting: Bool = true) async -> [MusicLyricHapticMark] {
        guard url.isFileURL, !marks.isEmpty, !Task.isCancelled,
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              let request = try? SNClassifySoundRequest(classifierIdentifier: .version1),
              let analyzer = try? SNAudioFileAnalyzer(url: url) else { return marks }
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        // Experimental: bounded cost and fallback for unsupported files or
        // unusually long recordings, without touching the playback decoder.
        guard rate >= 8_000, rate <= 192_000, (1...2).contains(channels),
              file.length > 0, Double(file.length) / rate <= 600,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { return marks }
        let labels = request.knownClassifications.filter {
            let label = $0.lowercased()
            return label == "singing" || label == "choir" || label == "rapping"
        }
        guard !labels.isEmpty else { return marks }
        request.overlapFactor = 0.50
        let observer = Observer(labels: labels)
        guard (try? analyzer.add(request, withObserver: observer)) != nil else { return marks }
        // SNAudioFileAnalyzer.analyze() blocks only this utility worker.
        // Cancel this system read when the recording or lyric input changes.
        let handle = AnalyzerHandle(analyzer)
        await withTaskCancellationHandler {
            if !Task.isCancelled { handle.analyzer.analyze() }
        } onCancel: {
            handle.analyzer.cancelAnalysis()
        }
        let voice = observer.snapshot()
        guard !voice.isEmpty, !Task.isCancelled else { return marks }

        // Use anti-aliased decimation before evaluating the voice-band
        // envelope; this keeps cost reasonable even for hi-res files.
        let stride = max(1, Int(rate / 8_000))
        let analysisRate = rate / Double(stride)
        let hop = max(1, Int(analysisRate * 0.010))
        let fast = Float(1 - exp(-2 * .pi * 2450 / analysisRate))
        let slow = Float(1 - exp(-2 * .pi * 360 / analysisRate))
        let voiceHigh = Float(1 - exp(-2 * .pi * 1_450 / analysisRate))
        let voiceLow = Float(1 - exp(-2 * .pi * 74 / analysisRate))
        var voiceTop: Float = 0, voiceBottom: Float = 0
        let pitchRate = analysisRate / 2
        var pitchSignal: [Float] = []
        pitchSignal.reserveCapacity(Int(Double(file.length) / rate * pitchRate))
        var firstPitchSample = true
        var fastCenter: Float = 0, slowCenter: Float = 0
        var fastSide: Float = 0, slowSide: Float = 0
        var decimatedCenter: Float = 0, decimatedSide: Float = 0
        var lead: Float = 0, bass: Float = 0, side: Float = 0
        var decimation = 0, inHop = 0, firstFrame = 0
        var features: [MusicLyricOnsetCalibration.Feature] = []
        features.reserveCapacity(Int(Double(file.length) / rate * 100))
        do {
            while !Task.isCancelled && file.framePosition < file.length {
                try file.read(into: buffer)
                guard buffer.frameLength > 0, let samples = buffer.floatChannelData else { break }
                let l = samples[0], r = channels == 2 ? samples[1] : samples[0]
                for j in 0..<Int(buffer.frameLength) {
                    decimatedCenter += (l[j] + r[j]) * 0.5
                    decimatedSide += (l[j] - r[j]) * 0.5
                    decimation += 1
                    guard decimation == stride else { continue }
                    let centerSample = decimatedCenter / Float(stride)
                    let sideSample = decimatedSide / Float(stride)
                    decimatedCenter = 0
                    decimatedSide = 0
                    decimation = 0
                    voiceTop += voiceHigh * (centerSample - voiceTop)
                    voiceBottom += voiceLow * (centerSample - voiceBottom)
                    if firstPitchSample { pitchSignal.append(voiceTop - voiceBottom) }
                    firstPitchSample.toggle()
                    fastCenter += fast * (centerSample - fastCenter)
                    slowCenter += slow * (centerSample - slowCenter)
                    fastSide += fast * (sideSample - fastSide)
                    slowSide += slow * (sideSample - slowSide)
                    let band = fastCenter - slowCenter
                    let sideBand = fastSide - slowSide
                    lead += band * band
                    bass += slowCenter * slowCenter
                    side += sideBand * sideBand
                    inHop += 1
                    guard inHop == hop else { continue }
                    features.append(.init(time: (Double(firstFrame) + Double(hop) * 0.5) / analysisRate,
                                          lead: sqrt(lead / Float(hop)), bass: sqrt(bass / Float(hop)),
                                          side: sqrt(side / Float(hop))))
                    firstFrame += hop
                    inHop = 0
                    lead = 0
                    bass = 0
                    side = 0
                }
            }
        } catch { return marks }
        guard !Task.isCancelled else { return marks }
        let voiced: (TimeInterval) -> Bool = {
            !Task.isCancelled && MusicLyricOnsetCalibration.confirmsVoicedAttack($0, signal: pitchSignal, rate: pitchRate)
        }
        let aligned = adjustExisting
            ? MusicLyricOnsetCalibration.refine(marks, features: features, voice: voice, voicedAttack: voiced)
            : marks
        let articulated = MusicLyricOnsetCalibration.verifiedInteriorOnsets(aligned, features: features,
                                                                             voice: voice) {
            !Task.isCancelled && MusicLyricOnsetCalibration.confirmsBriefArticulation($0, signal: pitchSignal, rate: pitchRate)
        }
        return MusicLyricOnsetCalibration.neighboringAccents(articulated, features: features, voice: voice)
    }
}


/// Both real playback and the isolated sample use the same continuous event.
enum MusicHapticBedPattern {
    static let baseSharpness: Float = 0.34

    static func event(duration: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous, parameters: [
            .init(parameterID: .hapticIntensity, value: MusicHapticBed.hardwareCap),
            .init(parameterID: .hapticSharpness, value: baseSharpness),
            .init(parameterID: .sustained, value: 1)
        ], relativeTime: 0, duration: duration)
    }
}

/// Explicit short preview, no song playback, recordings, log, or export.
@MainActor
final class MusicHapticBedPreview: ObservableObject {
    enum Failure: Error { case unsupported, inactive, muted }
    private var engine: CHHapticEngine?
    private var player: (any CHHapticAdvancedPatternPlayer)?
    private var cleanup: Task<Void, Never>?

    func play(strength: Double) throws {
        stop()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { throw Failure.unsupported }
        guard UIApplication.shared.applicationState == .active else { throw Failure.inactive }
        let gain = Float(MusicHapticBed.clampedStrength(strength))
        guard gain > 0 else { throw Failure.muted }
        let engine = try CHHapticEngine()
        self.engine = engine
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        do {
            try engine.start()
            let duration: TimeInterval = 1.0
            let wave: [(TimeInterval, Float)] = [
                (0, 0), (0.048, 0.59), (0.20, 0.87), (0.317, 0.61), (0.441, 0.96),
                (0.566, 0.60), (0.717, 0.84), (0.848, 0.58), (duration, 0)
            ]
            let curve = CHHapticParameterCurve(parameterID: .hapticIntensityControl,
                controlPoints: wave.map { .init(relativeTime: $0.0, value: gain * $0.1) }, relativeTime: 0)
            let pattern = try CHHapticPattern(events: [MusicHapticBedPattern.event(duration: duration)],
                                              parameterCurves: [curve])
            let player = try engine.makeAdvancedPlayer(with: pattern)
            self.player = player
            try player.start(atTime: CHHapticTimeImmediate)
            cleanup = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1080))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        cleanup?.cancel()
        cleanup = nil
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        engine?.stop(completionHandler: nil)
        engine = nil
    }
}

/// Receives the rendered stereo signal (no microphone). The audio callback
/// fills a fixed queue without allocating; pitch estimation runs off the tap.
private final class MusicHapticPCM: @unchecked Sendable {
    private struct SampleState {
        var enabled = false
        var history = [Float](repeating: 0, count: MusicPitchEstimate.window)
        var queue = MusicHapticWindowQueue()
        var index = 0
        var sampleCount = 0
        var phase = 0
        var sampleRate: Double = 0
        var decimatedRate: Double = 0
        var stride = 1
        var windowSize = 36
        var spectral: Float = 0
        var low: Float = 0
        var highAlpha: Float = 0.25
        var lowAlpha: Float = 0.1
        var energy: Float = 0
        var lowEnergy: Float = 0
        var leadEnergy: Float = 0
        var sideEnergy: Float = 0
        var measured = 0
        var lastBufferEnd: TimeInterval?

        mutating func clearAnalysis() {
            index = 0; sampleCount = 0; phase = 0
            spectral = 0; low = 0
            energy = 0; lowEnergy = 0; leadEnergy = 0; sideEnergy = 0; measured = 0
            lastBufferEnd = nil
            queue.clear()
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: SampleState())

    func setEnabled(_ enabled: Bool) {
        state.withLock { s in
            guard s.enabled != enabled else { return }
            s.enabled = enabled
            s.clearAnalysis()
        }
    }

    func ingest(_ buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        state.withLockIfAvailable { s in
            guard s.enabled, buffer.frameLength > 0,
                  let left = buffer.floatChannelData?[0] else { return }
            let rate = buffer.format.sampleRate
            let channels = Int(buffer.format.channelCount)
            guard rate.isFinite, rate >= 2_000, rate <= 768_000, channels > 0 else { return }
            let interleaved = buffer.format.isInterleaved
            let right = channels > 1 && !interleaved ? buffer.floatChannelData?[1] : nil
            if s.sampleRate != rate {
                s.clearAnalysis()
                s.sampleRate = rate
                s.stride = max(1, Int(rate / 3_000))
                s.decimatedRate = rate / Double(s.stride)
                s.windowSize = max(1, Int((s.decimatedRate * MusicHapticWindowQueue.interval).rounded()))
                s.highAlpha = Float(1 - exp(-2 * .pi * 870 / s.decimatedRate))
                s.lowAlpha = Float(1 - exp(-2 * .pi * 115 / s.decimatedRate))
            }
            let count = Int(buffer.frameLength)
            let now = ProcessInfo.processInfo.systemUptime
            let duration = TimeInterval(count) / rate
            var hostOffset: TimeInterval?
            if when.isHostTimeValid {
                let hostNow = mach_absolute_time()
                hostOffset = when.hostTime >= hostNow
                    ? AVAudioTime.seconds(forHostTime: when.hostTime - hostNow)
                    : -AVAudioTime.seconds(forHostTime: hostNow - when.hostTime)
            }
            var start = MusicHapticWindowQueue.startTime(now: now, duration: duration, hostOffset: hostOffset)
            if let precedingEnd = s.lastBufferEnd {
                // Small callback latency variations must not compress or
                // duplicate adjacent samples, nor masquerade as note tempo.
                let gap = start - precedingEnd
                if abs(gap) <= 0.045 { start = precedingEnd }
                else if gap < 0 || gap > 0.15 { s.clearAnalysis() }
            }
            s.lastBufferEnd = start + duration
            var frame = s.phase
            while frame < count {
                let idx = interleaved ? frame * channels : frame
                let a = left[idx]
                let b = channels < 2 ? a : (interleaved ? left[idx + 1] : (right?[frame] ?? a))
                let l = a.isFinite ? a : 0
                let r = b.isFinite ? b : 0
                s.spectral += (l * 0.60 + r * 0.40 - s.spectral) * s.highAlpha
                s.low += (s.spectral - s.low) * s.lowAlpha
                let lead = s.spectral - s.low * 0.74
                s.history[s.index] = lead
                s.index = (s.index + 1) % s.history.count
                s.sampleCount = min(s.sampleCount + 1, s.history.count)
                s.energy += (abs(l) + abs(r)) * 0.5
                s.lowEnergy += abs(s.low)
                s.leadEnergy += abs(lead)
                s.sideEnergy += abs(l-r) * 0.5
                s.measured += 1
                if s.measured >= s.windowSize {
                    let scale = 1 / Float(s.measured)
                    let level = s.energy * scale
                    let stamp = start + TimeInterval(frame) / rate
                    s.queue.push(.init(stamp: stamp, rate: s.decimatedRate,
                                       level: level, bass: s.lowEnergy * scale,
                                       melodyLevel: s.leadEnergy * scale, sideLevel: s.sideEnergy * scale,
                                       hasPitchWindow: level > 0.004 && s.sampleCount >= MusicPitchEstimate.articulationWindow,
                                       validSampleCount: s.sampleCount),
                                 history: s.history, historyIndex: s.index)
                    s.energy = 0; s.lowEnergy = 0; s.leadEnergy = 0; s.sideEnergy = 0; s.measured = 0
                }
                frame += s.stride
            }
            s.phase = frame - count
        }
    }

    func snapshots(now: TimeInterval) -> [MusicHapticWindowQueue.Snapshot] {
        state.withLock { s in
            guard s.enabled else { return [] }
            return s.queue.drain(now: now)
        }
    }
}

/// Plays short note-synchronized haptics beside the existing audio session.
/// Follows existing playback without a new background mode, audio task, or
/// route. A suspended app has no haptic work; a recoverable stop can retry
/// from fresh audio while iOS still lets background playback execute.
@MainActor
final class MusicReactiveHaptics {
    private static let lifecycleLog = Logger(subsystem: "com.lubao.musichapticspreview", category: "MusicHapticsLifecycle")
    private let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var enabled = false
    private var intensity = MusicHapticIntensity.defaultStrength
    private var lyricDoubleTap = false
    private var instrumentalTrack = false
    private var hapticMode = MusicHapticModeState()
    private var playing = false
    private var interrupted = false
    private var routeRecoveryPending = false
    private var waitForForeground = false
    private var consumer: MusicHapticPCM?
    private var engine: CHHapticEngine?
    private var engineID = UUID()
    private var preparingEngineID:UUID?
    private var engineReady = false
    private var startDeadline: TimeInterval?
    private var foregroundRecovery = MusicHapticForegroundRecovery()
    private var ticker: Task<Void, Never>?
    private var retryAfter: TimeInterval = 0
    private var backgroundRecovery = MusicHapticBackgroundRecovery()
    private var manualResumeRecovery = MusicHapticManualResumeRecovery()
    private struct PointPlayback {
        let player: any CHHapticPatternPlayer
        let ends: TimeInterval
        let authored: Bool
    }
    private var voices: [PointPlayback] = []
    private var waitingForEngine = MusicHapticEngineReadinessQueue()
    private var bed = MusicHapticBed()
    private var bedStrength = MusicHapticBed.defaultStrength
    private struct BedPlayback {
        let player: any CHHapticAdvancedPatternPlayer
        let start: TimeInterval
        var end: TimeInterval { start + MusicHapticBedClock.duration }
    }
    private var bedPlayer: BedPlayback?
    private var nextBedPlayer: BedPlayback?
    private var bedRetryAfter: TimeInterval = 0
    private var bedQuietSince: TimeInterval?
    private var timeline = MusicHapticLayerScheduler()
    private var rhythm = MusicNoteRhythm()
    private var accompanimentRhythm = MusicAccompanimentRhythm()
    private var lyricCursor = MusicLyricHapticCursor()
    private var noteSource = MusicHapticSourceArbiter()
    private var mediaClock: (() -> MusicLyricHapticCursor.Media?)?
    private var lastSample: TimeInterval = 0
    private var isolatedVocalPCM: MusicSingingPCM?
    private var isolatedVocalAnalysis: MusicIsolatedVocalAnalysis?
    private var isolatedVocalJob: Task<Void, Never>?
    private var isolatedVocalGeneration = UUID()
    private var isolatedVocalAnalysisStarted = false
    private var isolatedVocalReadyAfter: TimeInterval = -.infinity
    private var isolatedVocalCursor = MusicIsolatedVocalPointCursor()
    // Lyric text owns the count; PCM is acoustic positioning evidence only.
    private var vocalLyricLines: [TimedLyricLine] = []
    private var vocalLyricDuration: Double = 0
    private var vocalDictionaryURL: URL?
    private var lyricSourceMarks: [MusicLyricHapticMark] = []
    private var vocalLyricOffset: Double = 0
    private var vocalLyricRows: [MusicLyricVocalPlan.Row] = []
    private var vocalLyricRowsUseOriginalGroups = true
    private var vocalLyricReserved: [Int] = []
    private var vocalLyricJob: Task<Void, Never>?
    private var vocalLyricGeneration = UUID()
    private var mixedVocalQuota = MusicLyricFallbackQuota()
    private var mixedVocalArticulation = MusicIsolatedVocalArticulation()

    private var hasVocalLyrics: Bool { !vocalLyricLines.isEmpty }

    private func rowIndex(at time: Double, tolerant: Bool = false) -> Int? {
        guard time.isFinite else { return nil }
        var low = 0, high = vocalLyricRows.count
        while low < high {
            let mid = (low + high) / 2
            if vocalLyricRows[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        let previous=low-1
        if previous>=0,time<vocalLyricRows[previous].end { return previous }
        if tolerant, low<vocalLyricRows.count, vocalLyricRows[low].start-time<=0.35 { return low }
        if tolerant, previous>=0,time-vocalLyricRows[previous].end<=0.15 { return previous }
        return nil
    }

    private func retireVocalPoints() {
        for voice in voices where voice.authored { try? voice.player.stop(atTime: CHHapticTimeImmediate) }
        voices.removeAll { $0.authored }
        waitingForEngine.keepLayers(vocal: false, accompaniment: true)
        timeline.resetVocal()
        isolatedVocalCursor.reset()
        mixedVocalQuota.reset()
        mixedVocalArticulation = MusicIsolatedVocalArticulation()
        noteSource = MusicHapticSourceArbiter()
    }

    /// Called only when the recording/lyrics are published, never per frame.
    /// Until a new plan arrives, a lyric-bearing recording cannot enter the
    /// unconstrained no-lyrics isolated/mixed point path.
    func setVocalLyricLines(_ lines: [TimedLyricLine], duration: Double, dictionaryURL: URL?) {
        let body = lines.filter { line in
            !LyricsParser.isCredit(line.text) &&
            line.text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        }
        let span = duration.isFinite && duration > 0 ? duration : 7200
        guard body != vocalLyricLines || span != vocalLyricDuration || dictionaryURL != vocalDictionaryURL else { return }
        vocalLyricJob?.cancel()
        vocalLyricJob = nil
        vocalLyricGeneration = UUID()
        vocalLyricLines = body
        vocalLyricDuration = span
        vocalDictionaryURL = dictionaryURL
        lyricSourceMarks = []
        vocalLyricRows = []
        vocalLyricReserved = []
        _ = lyricCursor.replace([], offset: vocalLyricOffset)
        retireVocalPoints()
        rebuildVocalLyricPlan()
    }

    private func rebuildVocalLyricPlan(after cutoff: Double? = nil) {
        vocalLyricJob?.cancel()
        vocalLyricJob = nil
        let token = UUID()
        vocalLyricGeneration = token
        guard hasVocalLyrics, !instrumentalTrack else { return }
        let lines = vocalLyricLines, duration = vocalLyricDuration
        let raw = lyricSourceMarks, analysis = isolatedVocalAnalysis
        // Model-produced observed voice times remain authoritative when
        // present. Original group subdivision is only for provider timing.
        let useOriginalGroups = !raw.contains { $0.modelAligned }
        let cached = useOriginalGroups == vocalLyricRowsUseOriginalGroups ? vocalLyricRows : []
        let file = vocalDictionaryURL
        let worker = Task.detached(priority: .utility) { () -> ([MusicLyricVocalPlan.Row], [MusicLyricHapticMark])? in
            let rows: [MusicLyricVocalPlan.Row]
            if !cached.isEmpty { rows = cached }
            else {
                var dictionary: [String: [String]] = [:]
                // Dictionary is optional. It is checked only on the worker,
                // never on the main actor or the audio callback.
                if let file, lines.contains(where: { $0.text.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) } }),
                   (try? MusicModelAssets.verify(url: file, bytes: MusicEnglishPronunciation.expectedBytes,
                                                sha: MusicEnglishPronunciation.expectedSHA)) == true,
                   let text = try? String(contentsOf: file, encoding: .utf8), !Task.isCancelled {
                    dictionary = MusicEnglishPronunciation.parseDictionary(text)
                }
                rows = MusicLyricVocalPlan.rows(lines: lines, duration: duration, dictionary: dictionary,
                                                allowOriginalGroups: useOriginalGroups)
            }
            guard !Task.isCancelled else { return nil }
            let marks = MusicLyricVocalPlan.constrain(rows: rows, trusted: raw, analysis: analysis)
            return Task.isCancelled ? nil : (rows, marks)
        }
        vocalLyricJob = Task { @MainActor [weak self] in
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, self.vocalLyricGeneration == token, let (rows, marks) = result else { return }
            self.vocalLyricJob = nil
            self.vocalLyricRows = rows
            self.vocalLyricRowsUseOriginalGroups = useOriginalGroups
            if self.playing, let media = self.mediaClock?() {
                let boundary = max(cutoff ?? -.infinity, media.time + self.vocalLyricOffset + 0.035)
                self.lyricCursor.replaceFutureConstrainedMarks(marks, rows: rows, after: boundary)
            } else {
                _ = self.lyricCursor.replace(marks, offset: self.vocalLyricOffset)
            }
            self.vocalLyricReserved = Array(repeating: 0, count: rows.count)
            for mark in self.lyricCursor.marks {
                if let i = self.rowIndex(at: mark.authoredStart,tolerant:true) { self.vocalLyricReserved[i] += 1 }
            }
        }
    }

    func makeSampleSink(mediaClock: @escaping () -> MusicLyricHapticCursor.Media?)
        -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        detach()
        self.mediaClock = mediaClock
        let tap = MusicHapticPCM()
        consumer = tap
        refresh()
        return { buffer, when in tap.ingest(buffer, when: when) }
    }

    func detach() {
        setPlaying(false)
        consumer?.setEnabled(false)
        consumer = nil
        mediaClock = nil
        setIsolatedVocalPCM(nil)
    }

    /// PlayerService installs only the same Kim pair that passed recording
    /// fingerprint, model identity, file layout and duration checks. The
    /// analysis is independent of singing-slider gain and persists through
    /// pauses/seeks; another deck cancels it and cannot receive stale notes.
    func setIsolatedVocalPCM(_ next: MusicSingingPCM?) {
        guard isolatedVocalPCM !== next else { return }
        isolatedVocalJob?.cancel()
        isolatedVocalJob = nil
        isolatedVocalGeneration = UUID()
        isolatedVocalPCM = next
        isolatedVocalAnalysis = nil
        isolatedVocalAnalysisStarted = false
        isolatedVocalReadyAfter = -.infinity
        isolatedVocalCursor.reset()
        // If precise timings are active, the same lyric timestamps continue
        // unchanged. Otherwise retire pending mixer-inferred vocal points
        // without touching accompaniment, rhythm-bed or the audio session.
        if lyricCursor.marks.isEmpty || !lyricCursor.clockAvailable {
            for voice in voices where voice.authored { try? voice.player.stop(atTime: CHHapticTimeImmediate) }
            voices.removeAll { $0.authored }
            waitingForEngine.keepLayers(vocal: false, accompaniment: true)
            timeline.resetVocal()
            noteSource = MusicHapticSourceArbiter()
        }
        // While the verified stem is pending, retain only already verified
        // lyric anchors; never use the mix as a substitute for isolated voice.
        rebuildVocalLyricPlan()
        ensureIsolatedVocalAnalysis()
    }

    private func ensureIsolatedVocalAnalysis() {
        guard supported, enabled, hapticMode.mode.vocalPoints, let pcm = isolatedVocalPCM,
              !isolatedVocalAnalysisStarted else { return }
        isolatedVocalAnalysisStarted = true
        let generation = isolatedVocalGeneration
        let worker = Task.detached(priority: .utility) { MusicIsolatedVocalAnalysis.analyze(pcm) }
        isolatedVocalJob = Task { @MainActor [weak self] in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.isolatedVocalGeneration == generation,
                  self.isolatedVocalPCM === pcm else { return }
            self.isolatedVocalJob = nil
            self.isolatedVocalAnalysis = result
            self.isolatedVocalReadyAfter = ProcessInfo.processInfo.systemUptime
            self.isolatedVocalCursor.reset()
            self.rebuildVocalLyricPlan()
        }
    }

    func setCalibratedLyricMarks(_ marks: [MusicLyricHapticMark], after cutoff: TimeInterval) {
        guard !instrumentalTrack else { return }
        if hasVocalLyrics {
            guard lyricSourceMarks != marks else { return }
            lyricSourceMarks = marks
            rebuildVocalLyricPlan(after: cutoff)
        } else { lyricCursor.replaceFutureStarts(marks, after: cutoff) }
    }

    var onVerifiedModelPointScheduled: (() -> Void)?

    func setModelLyricMarks(_ marks: [MusicLyricHapticMark], offset: TimeInterval, after cutoff: TimeInterval?) {
        guard !instrumentalTrack else { return }
        if hasVocalLyrics {
            let changed = lyricSourceMarks != marks
            lyricSourceMarks = marks
            if vocalLyricOffset != offset {
                vocalLyricOffset = offset
                _ = lyricCursor.replace(lyricCursor.marks, offset: offset)
                retireVocalPoints()
            }
            if changed { rebuildVocalLyricPlan(after: cutoff) }
        } else if let cutoff { lyricCursor.replaceFutureModelMarks(marks, after: cutoff) }
        else { _ = lyricCursor.replace(marks, offset: offset) }
    }

    func setLyricMarks(_ marks: [MusicLyricHapticMark], offset: TimeInterval, instrumental: Bool) {
        let policyChanged = instrumentalTrack != instrumental
        instrumentalTrack = instrumental
        if hasVocalLyrics && !instrumental {
            let changed = lyricSourceMarks != marks
            lyricSourceMarks = marks
            let offsetChanged = vocalLyricOffset != offset
            if offsetChanged {
                vocalLyricOffset = offset
                _ = lyricCursor.replace(lyricCursor.marks, offset: offset)
                retireVocalPoints()
            }
            if changed || policyChanged || (vocalLyricRows.isEmpty && vocalLyricJob == nil) {
                rebuildVocalLyricPlan()
            }
            return
        }
        vocalLyricOffset = offset
        let marksChanged = lyricCursor.replace(instrumental ? [] : marks, offset: offset)
        guard policyChanged || marksChanged else { return }
        stopHapticNote()
        rhythm = MusicNoteRhythm()
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        if value { ensureIsolatedVocalAnalysis() }
        if !value { cancelForegroundManualResume() }
        refresh()
    }

    func setIntensity(_ value: Double) {
        let newValue = MusicHapticIntensity.clampedStrength(value)
        guard newValue != intensity else { return }
        intensity = newValue
        guard intensity == 0 else { return }
        // Stop queued point players only. Keep the independently controlled bed.
        waitingForEngine.clear()
        for voice in voices { try? voice.player.stop(atTime: CHHapticTimeImmediate) }
        voices.removeAll(keepingCapacity: true)
    }

    func setLyricDoubleTap(_ value: Bool) {
        guard lyricDoubleTap != value else { return }
        lyricDoubleTap = value
        // Cancel already queued haptics on a live toggle, not the audio.
        stopHapticNote()
    }

    func setMode(_ value: MusicHapticMode) {
        let old = hapticMode.mode
        guard hapticMode.change(to: value, at: ProcessInfo.processInfo.systemUptime) else { return }
        func keep(_ voice: PointPlayback) -> Bool { voice.authored ? value.vocalPoints : value.accompanimentPoints }
        for voice in voices where !keep(voice) { try? voice.player.stop(atTime: CHHapticTimeImmediate) }
        voices.removeAll { !keep($0) }
        waitingForEngine.keepLayers(vocal: value.vocalPoints, accompaniment: value.accompanimentPoints)
        if old.vocalPoints != value.vocalPoints {
            isolatedVocalCursor.reset()
            mixedVocalArticulation = MusicIsolatedVocalArticulation()
        }
        if value.vocalPoints { ensureIsolatedVocalAnalysis() }
        if old.accompanimentPoints != value.accompanimentPoints {
            accompanimentRhythm = MusicAccompanimentRhythm()
        }
    }

    func prepareForegroundManualResume() {
        manualResumeRecovery.request(foreground: supported && enabled && UIApplication.shared.applicationState == .active)
    }

    func cancelForegroundManualResume() {
        manualResumeRecovery.cancelRequest()
    }

    func setPlaying(_ value: Bool) {
        let active = UIApplication.shared.applicationState == .active
        let canResume = value && supported && enabled && consumer != nil
        let returning = foregroundRecovery.consume(playing: canResume, active: active)
        let manual = manualResumeRecovery.confirm(
            playing: canResume,
            foreground: active,
            gated: interrupted || waitForForeground || routeRecoveryPending ||
                (engine == nil && ProcessInfo.processInfo.systemUptime < retryAfter))
        guard returning || manual || playing != value else { return }
        playing = value
        if returning || manual {
            // Successful manual playback can precede (or never receive) the
            // session's ended callback. Reset only haptics, not playback.
            interrupted = false
            routeRecoveryPending = false
            waitForForeground = false
            retryAfter = 0
            backgroundRecovery.foreground()
            bedRetryAfter = 0
            ticker?.cancel()
            ticker = nil
            // The first haptics after recovery must come from new rendered PCM.
            consumer?.setEnabled(false)
            discardEngine()
        }
        refresh()
    }

    func setInterrupted(_ value: Bool) {
        if value { cancelForegroundManualResume() }
        interrupted = value
        refresh()
    }

    func outputRouteDidChange(reason: UInt) {
        guard enabled else { return }
        routeRecoveryPending = true
        // The existing pause-on-unplug still runs in PlayerService. Restart
        // only after the original playback gate reports that audio is playing.
        ticker?.cancel()
        ticker = nil
        consumer?.setEnabled(false)
        discardEngine()
    }

    func recoverAfterOutputRouteIfPlaying(_ audioPlaying: Bool) {
        guard routeRecoveryPending, audioPlaying else { return }
        guard UIApplication.shared.applicationState == .active || (!interrupted && !waitForForeground) else { return }
        routeRecoveryPending = false
        interrupted = false
        waitForForeground = false
        retryAfter = 0
        refresh()
    }

    func foregroundDidResume(audioPlaying:Bool,returnedFromBackground:Bool) {
        backgroundRecovery.foreground()
        // A Control Center/Notification Center cover does not invalidate a
        // healthy engine. Restart only after a real background or fault.
        if returnedFromBackground || waitForForeground || routeRecoveryPending ||
            interrupted || (engine == nil && preparingEngineID == nil) {
            foregroundRecovery.enteredForeground()
        }
        setPlaying(audioPlaying)
    }

    private var eligible: Bool {
        supported && enabled && playing && !interrupted && !waitForForeground && consumer != nil
    }

    private func refresh() {
        guard eligible else {
            consumer?.setEnabled(false)
            ticker?.cancel()
            ticker = nil
            discardEngine()
            return
        }
        guard ticker == nil else { return }
        consumer?.setEnabled(true)
        startEngineIfPossible(now: ProcessInfo.processInfo.systemUptime)
        if waitForForeground { consumer?.setEnabled(false); return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(24))
                guard !Task.isCancelled, let self else { return }
                self.poll()
            }
        }
    }

    private func startEngineIfPossible(now: TimeInterval) {
        guard eligible,engine == nil,preparingEngineID == nil,now >= retryAfter else {return}
        let id=UUID()
        preparingEngineID=id
        Task { @MainActor [weak self] in
            // Creating a Core Haptics engine can involve synchronous hardware
            // work. Prepare it on the same isolated hardware lane as audio,
            // keeping system transition and page rendering free to proceed.
            let result:Result<CHHapticEngine,Error> = await PlaybackPreparationLane.run {
                do {
                    let engine=try CHHapticEngine(audioSession:AVAudioSession.sharedInstance())
                    engine.playsHapticsOnly=true
                    engine.isAutoShutdownEnabled=true
                    return .success(engine)
                } catch {return .failure(error)}
            }
            guard let self,self.preparingEngineID == id else {
                if case .success(let stale)=result {stale.stop(completionHandler:nil)}
                return
            }
            self.preparingEngineID=nil
            guard self.eligible else {return}
            switch result {
            case .failure: self.registerStop(.transient)
            case .success(let engine): self.installPreparedEngine(engine,id:id)
            }
        }
    }

    private func installPreparedEngine(_ engine:CHHapticEngine,id:UUID) {
            engineID=id
            self.engine=engine
            startDeadline=ProcessInfo.processInfo.systemUptime+2
            engine.stoppedHandler = { [weak self] reason in
                let stop: MusicHapticBackgroundRecovery.Stop =
                    reason == .idleTimeout ? .idle : reason == .applicationSuspended ? .suspended : .transient
                let reasonName = String(describing: reason)
                let reasonCode = reason.rawValue
                let sessionInterrupted = reason == .audioSessionInterrupt
                Task { @MainActor [weak self] in
                    guard let self, self.engineID == id else { return }
                    if sessionInterrupted { self.manualResumeRecovery.engineLost() }
                    let active = UIApplication.shared.applicationState == .active
                    Self.lifecycleLog.notice("Stopped: \(reasonName, privacy: .public) (\(reasonCode, privacy: .public)), foreground=\(active, privacy: .public)")
                    self.engineWasStopped(id: id, reason: stop)
                }
            }
            engine.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.engineID == id else { return }
                    self.manualResumeRecovery.engineLost()
                    self.engineWasStopped(id: id)
                }
            }
            engine.start { [weak self] error in
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, self.engineID == id else { return }
                    if failed {
                        self.engineWasStopped(id: id)
                    } else {
                        self.engineReady = true
                        self.startDeadline = nil
                        self.manualResumeRecovery.engineStarted()
                    }
                }
            }
    }

    private func engineWasStopped(id: UUID, reason: MusicHapticBackgroundRecovery.Stop = .transient) {
        guard engineID == id else { return }
        discardEngine()
        registerStop(reason)
        if waitForForeground { refresh() }
    }

    private func registerStop(_ reason: MusicHapticBackgroundRecovery.Stop) {
        let foreground = UIApplication.shared.applicationState == .active
        switch backgroundRecovery.after(reason, foreground: foreground) {
        case .noteDriven:
            break
        case .retry(let delay):
            retryAfter = ProcessInfo.processInfo.systemUptime + delay
        case .waitForForeground:
            waitForForeground = true
        }
    }

    private func discardEngine() {
        preparingEngineID=nil
        stopHapticNote()
        let previous = engine
        engine = nil
        engineReady = false
        startDeadline = nil
        lastSample = 0
        rhythm = MusicNoteRhythm()
        engineID = UUID()
        previous?.stop(completionHandler: nil)
    }

    private func stopHapticNote() {
        stopBed()
        for voice in voices { try? voice.player.stop(atTime: CHHapticTimeImmediate) }
        voices.removeAll(keepingCapacity: true)
        waitingForEngine.clear()
        timeline = MusicHapticLayerScheduler()
        accompanimentRhythm = MusicAccompanimentRhythm()
        lyricCursor.reset()
        isolatedVocalCursor.reset()
        mixedVocalQuota.reset()
        mixedVocalArticulation = MusicIsolatedVocalArticulation()
        noteSource = MusicHapticSourceArbiter()
    }

    private func stopBed(resetEnvelope: Bool = true) {
        if let bedPlayer { try? bedPlayer.player.stop(atTime: CHHapticTimeImmediate) }
        if let nextBedPlayer { try? nextBedPlayer.player.stop(atTime: CHHapticTimeImmediate) }
        bedPlayer = nil
        nextBedPlayer = nil
        bedQuietSince = nil
        if resetEnvelope { bed = MusicHapticBed() }
    }

    func suspendMusicBed() {
        foregroundRecovery.leftForeground()
        stopBed()
    }

    func setMusicBedStrength(_ value: Double) {
        let value = MusicHapticBed.clampedStrength(value)
        guard bedStrength != value else { return }
        bedStrength = value
        if value == 0 {
            stopBed()
        }
    }

    private func outputBed(_ texture: MusicHapticBed.Texture, now: TimeInterval, engine: CHHapticEngine) {
        guard now >= bedRetryAfter else { return }
        if texture.intensity <= 0 {
            if bedQuietSince == nil { bedQuietSince = now }
            guard bedPlayer != nil, now - (bedQuietSince ?? now) < 0.085 else {
                if bedPlayer != nil { stopBed(resetEnvelope: false) }
                return
            }
        } else {
            bedQuietSince = nil
        }

        let factor = min(1, max(0, texture.intensity / MusicHapticBed.hardwareCap))
        let parameters: [CHHapticDynamicParameter] = [
            .init(parameterID: .hapticIntensityControl, value: factor, relativeTime: 0),
            .init(parameterID: .hapticSharpnessControl, value: texture.sharpness - MusicHapticBedPattern.baseSharpness, relativeTime: 0)
        ]
        let time = engine.currentTime
        if let nextBedPlayer, time >= nextBedPlayer.start {
            bedPlayer = nextBedPlayer
            self.nextBedPlayer = nil
        }
        if let bedPlayer, time >= bedPlayer.end { self.bedPlayer = nil }
        do {
            if let bedPlayer, time >= bedPlayer.start {
                try bedPlayer.player.sendParameters(parameters, atTime: CHHapticTimeImmediate)
            }
            guard texture.intensity > 0, nextBedPlayer == nil,
                  let start = MusicHapticBedClock.nextStart(now: time, currentEnd: bedPlayer?.end) else { return }
            let event = MusicHapticBedPattern.event(duration: MusicHapticBedClock.duration)
            let pattern = try CHHapticPattern(events: [event], parameters: parameters)
            let player = try engine.makeAdvancedPlayer(with: pattern)
            try player.start(atTime: start)
            let segment = BedPlayback(player: player, start: start)
            if bedPlayer == nil { bedPlayer = segment } else { nextBedPlayer = segment }
            backgroundRecovery.didOutput()
        } catch {
            if Self.isEngineFailure(error) { engineWasStopped(id: engineID) }
            else {
                stopBed()
                bedRetryAfter = now + 2
                // Layer-specific parameter errors never cancel lyric dots.
            }
        }
    }

    private static func isEngineFailure(_ error: Error) -> Bool {
        guard let failure = error as? CHHapticError else { return false }
        switch failure.code {
        case .engineNotRunning, .engineStartTimeout, .serverInitFailed, .serverInterrupted,
             .invalidPatternPlayer, .invalidAudioSession: return true
        default: return false
        }
    }

    private func poll() {
        guard eligible, let consumer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let deadline = startDeadline, now >= deadline {
            Self.lifecycleLog.notice("Haptic start completion timed out")
            engineWasStopped(id: engineID)
            return
        }
        let visibility: MusicHapticBed.PlaybackVisibility
        switch UIApplication.shared.applicationState {
        case .active: visibility = .active
        case .inactive: visibility = .transition
        case .background: visibility = .background
        @unknown default: visibility = .background
        }
        let windows = consumer.snapshots(now: now)
        voices.removeAll { $0.ends < now }
        guard !windows.isEmpty else {
            if bedPlayer != nil && (now - lastSample > 0.080 || !visibility.permitsBed) {
                stopBed()
            }
            if lastSample > 0 && now - lastSample > 0.20 {
                stopHapticNote()
                rhythm = MusicNoteRhythm()
                lastSample = 0
            }
            return
        }
        guard let latestWindow = windows.last?.window else { return }
        let usesLyrics = !instrumentalTrack && (hasVocalLyrics || !lyricCursor.marks.isEmpty)
        let usesIsolatedClock = !instrumentalTrack && isolatedVocalPCM != nil
        let mode = MusicInstrumentalHapticPolicy.effectiveMode(hapticMode.mode, instrumental: instrumentalTrack)
        // Keep only the newest contiguous render segment for timed lyrics.
        // Fresh state after a gap may never spend old lyric pulses.
        let lastBreak = windows.indices.dropFirst().last(where: {
            windows[$0].window.stamp - windows[$0 - 1].window.stamp > 0.15
        }) ?? windows.startIndex
        if usesLyrics {
            if lastBreak > 0 || (lastSample > 0 && windows[lastBreak].window.stamp - lastSample > 0.16) {
                stopHapticNote()
                rhythm = MusicNoteRhythm()
                lastSample = 0
            }
            lyricCursor.align(mediaClock?(), newestPCM: latestWindow.stamp, now: now)
        } else if usesIsolatedClock {
            let firstFreshStamp = windows[lastBreak].window.stamp
            if lastBreak > 0 || (lastSample > 0 &&
                (firstFreshStamp - lastSample > 0.15 || firstFreshStamp < lastSample)) {
                // Same contiguous-segment rule as timed lyrics, but do not
                // change the mixed companion/bed windows. Only reset the
                // independent voice projection before aligning to the
                // newest actual PCM segment.
                lyricCursor.reset()
                isolatedVocalCursor.reset()
                for voice in voices where voice.authored { try? voice.player.stop(atTime: CHHapticTimeImmediate) }
                voices.removeAll { $0.authored }
                waitingForEngine.keepLayers(vocal: false, accompaniment: true)
                timeline.resetVocal()
            }
            lyricCursor.align(mediaClock?(), newestPCM: latestWindow.stamp, now: now)
        }
        let allowsBed = MusicHapticBed.acceptsPlaybackWindow(visibility: visibility, strength: bedStrength,
                                                            now: now, stamp: latestWindow.stamp)
        var bedTexture: MusicHapticBed.Texture?
        var notes: [MusicHapticTimeline.Note] = []
        func appendNote(_ choice: (MusicHapticSourceArbiter.Mode, MusicHapticTimeline.Note?)) {
            if let note = choice.1 {
                notes.append(note)
            }
        }
        for snapshot in windows[(usesLyrics ? lastBreak : windows.startIndex)...] {
            let window = snapshot.window
            let freshForMode = hapticMode.accepts(stamp: window.stamp)
            if lastSample > 0 && (window.stamp < lastSample || window.stamp - lastSample > 0.16) {
                stopHapticNote()
                rhythm = MusicNoteRhythm()
                if !usesLyrics && usesIsolatedClock {
                    lyricCursor.align(mediaClock?(), newestPCM: latestWindow.stamp, now: now)
                }
            }
            lastSample = window.stamp
            let pitch = window.melodyLevel <= 0.0026 || snapshot.samples.isEmpty ? nil
                : MusicPitchEstimate.voicedFrequency(snapshot.samples, rate: window.rate, validCount: window.validSampleCount)
            if allowsBed, MusicHapticBed.acceptsPlaybackWindow(visibility: visibility, strength: bedStrength,
                                                               now: now, stamp: window.stamp) {
                bedTexture = bed.update(level: window.level, bass: window.bass, lead: window.melodyLevel,
                                        strength: bedStrength, enabled: true, pitch: pitch, stamp: window.stamp)
            }
            let tracked = usesLyrics && !lyricCursor.marks.isEmpty && lyricCursor.clockAvailable
            let voicedLead = MusicHapticMode.vocal.acceptsAudioDetail(pitch: pitch, level: window.level,
                                                                     bass: window.bass, lead: window.melodyLevel)
            let nearVoice = !instrumentalTrack && (tracked ? lyricCursor.hasTimedVocal(at: window.stamp) : voicedLead)
            let heldContour = nearVoice && usesLyrics && lyricCursor.isInsideHeldWord(at: window.stamp)
            let leadNote = freshForMode ? rhythm.advance(level: window.level, bass: window.bass, pitch: pitch,
                now: window.stamp, melodyLevel: window.melodyLevel, favorsHeldContour: heldContour) : nil
            let leadStamp = rhythm.articulationOnsetStamp ?? rhythm.contourOnsetStamp ?? window.stamp
            let vocalSource = MusicVocalPointSource.resolve(timedClock: tracked,
                hasIsolatedStem: isolatedVocalPCM != nil, analysisReady: isolatedVocalAnalysis != nil)
            switch vocalSource {
            case .authored:
                isolatedVocalCursor.reset()
                // Authored/SOFA timing remains authoritative. If the stem
                // exists, pitch/energy come only from that recording's vocal
                // signal (neutral strength while its worker is pending).
                let feature: MusicIsolatedVocalAnalysis.Feature
                if isolatedVocalPCM != nil {
                    feature = lyricCursor.recordingMedia(at: window.stamp)
                        .flatMap { isolatedVocalAnalysis?.feature(at: $0.time) } ?? .silent
                } else {
                    feature = .init(pitch: pitch, level: window.level, bass: window.bass, melody: window.melodyLevel)
                }
                while let candidate = lyricCursor.advance(stamp: window.stamp, pitch: feature.pitch, level: feature.level,
                                                           bass: feature.bass, melody: feature.melody, now: now) {
                    // Advance the cursor even when muted, so enabling vocals
                    // never replays an early, already-passed lyric point.
                    guard mode.vocalPoints, freshForMode else { continue }
                    if hasVocalLyrics {
                        // The constrained plan emits exactly one tap per
                        // accepted pronunciation, not an additional double tap.
                        var single = candidate
                        single.allowsLyricDouble = false
                        notes.append(single)
                    } else if candidate.allowsLyricDouble {
                        appendNote(noteSource.select(authored: candidate, audio: nil, clockAvailable: true,
                                                     nearAuthored: false, now: now, hapticMode: mode))
                    } else { notes.append(candidate) }
                }
            case .isolated:
                if !hasVocalLyrics, !instrumentalTrack, window.stamp >= windows[lastBreak].window.stamp,
                   let analysis = isolatedVocalAnalysis {
                    while let candidate = isolatedVocalCursor.advance(analysis,
                        media: lyricCursor.recordingMedia(at: window.stamp), stamp: window.stamp,
                        now: now, notBefore: isolatedVocalReadyAfter) {
                        guard mode.vocalPoints, freshForMode, hapticMode.accepts(stamp: candidate.stamp) else { continue }
                        notes.append(candidate)
                    }
                }
            case .waitingForIsolated:
                // A known good vocal track has no inferred points until its
                // own worker is ready. Silence must not trigger the mix fallback.
                break
            case .mixed:
                // No separated track: still use only an articulated onset,
                // not an arbitrary pitch change in the mixed signal.
                if !hasVocalLyrics, mode.vocalPoints, !instrumentalTrack, freshForMode,
                   let hit = mixedVocalArticulation.advance(level: window.level, melody: window.melodyLevel,
                       pitch: voicedLead ? pitch : nil, stamp: window.stamp),
                   hapticMode.accepts(stamp: hit.onset) {
                    notes.append(.init(stamp: hit.onset, strength: hit.strength, authored: true, allowsLyricDouble: false))
                }
            }
            // Before a Kim stem exists, a lyric-bearing recording can still
            // use a conservative mix-based fallback, but only in the active
            // lyric row and only for units not reserved by reliable times.
            if hasVocalLyrics, isolatedVocalPCM == nil, !instrumentalTrack, mode.vocalPoints, freshForMode {
                if let hit = mixedVocalArticulation.advance(level: window.level, melody: window.melodyLevel,
                    pitch: voicedLead ? pitch : nil, stamp: window.stamp),
                   hapticMode.accepts(stamp: hit.onset),
                   let media = lyricCursor.recordingMedia(at: hit.onset),
                   let i = rowIndex(at: media.time + vocalLyricOffset),
                   vocalLyricReserved.indices.contains(i),
                   !lyricCursor.conflictsWithAuthoredMark(at: hit.onset),
                   (!lyricCursor.hasTimedVocal(at: hit.onset) ||
                       vocalLyricRows[i].allowsInteriorFallback(at: media.time + vocalLyricOffset)),
                   mixedVocalQuota.claim(row: i, start: vocalLyricRows[i].start, end: vocalLyricRows[i].end,
                     quota: vocalLyricRows[i].quota, reserved: vocalLyricReserved[i], media: media.time + vocalLyricOffset) {
                    notes.append(.init(stamp: hit.onset, strength: hit.strength, authored: true, allowsLyricDouble: false))
                }
            }
            if mode.accompanimentPoints {
                let beat = accompanimentRhythm.advance(window)
                let overlapsVoice = nearVoice || (tracked && (
                    lyricCursor.conflictsWithAuthoredMark(at: leadStamp) || lyricCursor.matchesInteriorOnset(at: leadStamp)))
                if freshForMode, !overlapsVoice, let leadNote, hapticMode.accepts(stamp: leadStamp) {
                    notes.append(.init(stamp: leadStamp, strength: leadNote))
                } else if freshForMode, let beat {
                    notes.append(.init(stamp: window.stamp, strength: beat))
                }
            }
        }
        if !allowsBed && bedPlayer != nil { stopBed() }
        let bedNeedsEngine = (bedTexture?.intensity ?? 0) > 0
        guard !notes.isEmpty || waitingForEngine.hasFresh(at: now) ||
                (bedNeedsEngine && now >= bedRetryAfter) || bedPlayer != nil else { return }
        if engine == nil {
            startEngineIfPossible(now: now)
            if waitForForeground { refresh() }
        }
        guard let engine, engineReady else {
            if intensity > 0 && !waitForForeground { waitingForEngine.append(notes, at: now) }
            return
        }
        notes = waitingForEngine.drain(adding: notes, at: now)
        let moments = timeline.schedule(notes, now: now, lyricDoubleTap: lyricDoubleTap && !hasVocalLyrics)
        let activeEngineID = engineID
        if let bedTexture { outputBed(bedTexture, now: now, engine: engine) }
        guard engineReady, engineID == activeEngineID, intensity > 0, !moments.isEmpty else { return }
        // A track may have both kinds in a poll. Keep them in distinct
        // hardware players so mode switches can stop only the accompaniment.
        do {
            try playPoints(moments.filter(\.authored), authored: true, now: now, engine: engine)
        } catch {
            if Self.isEngineFailure(error) {
                engineWasStopped(id: activeEngineID)
                return
            }
        }
        do {
            try playPoints(moments.filter { !$0.authored }, authored: false, now: now, engine: engine)
        } catch {
            if Self.isEngineFailure(error) { engineWasStopped(id: activeEngineID) }
        }
    }

    private func playPoints(_ moments: [MusicHapticTimeline.Scheduled], authored: Bool,
                            now: TimeInterval, engine: CHHapticEngine) throws {
        guard let latest = moments.last else { return }
        let events = moments.map { moment in
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: moment.outputStrength(slider: intensity)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: MusicHapticIntensity.sharpness(moment.strength))
            ], relativeTime: max(0, moment.time - now))
        }
        let pattern = try CHHapticPattern(events: events, parameters: [])
        let player = try engine.makePlayer(with: pattern)
        try player.start(atTime: CHHapticTimeImmediate)
        backgroundRecovery.didOutput()
        if authored && moments.contains(where: \.modelAligned) { onVerifiedModelPointScheduled?() }
        if !authored, voices.lazy.filter({ !$0.authored }).count >= 6,
           let past = voices.firstIndex(where: { !$0.authored }) {
            try? voices.remove(at: past).player.stop(atTime: CHHapticTimeImmediate)
        }
        voices.append(.init(player: player, ends: latest.time + 0.10, authored: authored))
    }
}
