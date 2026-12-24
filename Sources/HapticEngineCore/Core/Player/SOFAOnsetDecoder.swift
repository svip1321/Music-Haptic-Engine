import Foundation

/// SOFA supplies per-frame phoneme log probabilities and onset probabilities.
/// This decoder follows the given pronunciations in order; it cannot guess
/// missing lyrics. Silence states may be skipped, spoken/sung phones may not.
/// Based on the decoding recurrence in qiuqiao/SOFA onnx_infer.py (MIT).
enum SOFAOnsetDecoder {
    struct Interval: Equatable, Sendable {
        let phoneIndex: Int
        let start: Double
        let end: Double
        var acousticallySupported: Bool = false
        var modelFrameCount: Int = 0
    }

    struct Bounds {
        let firstStartThroughFrame: Int
        let finalStartThroughFrame: Int
    }

    static func decode(phones: [Int], vocab: Int, probability: [Float], edges: [Float],
                       edgeDiff: [Float], frameSeconds: Double, requireAcousticSupport: Bool = false, bounds: Bounds? = nil, evidenceMask: [Bool]? = nil, evidenceObserver: (([Interval], Bool) -> Void)? = nil) -> [Interval]? {
        let frames = edges.count, n = phones.count
        guard vocab > 1, (2...20_000).contains(frames), (1...600).contains(n), n <= frames,
              vocab <= 512, probability.count == frames * vocab, edgeDiff.count == frames,
              evidenceMask == nil || evidenceMask?.count == probability.count,
              frameSeconds.isFinite, frameSeconds > 0, frameSeconds <= 0.05,
              phones.allSatisfy({ (0..<vocab).contains($0) }),
              edges.allSatisfy(\.isFinite), edgeDiff.allSatisfy(\.isFinite),
              probability.allSatisfy(\.isFinite) else { return nil }
        let firstVoiced = phones.firstIndex { $0 != 0 }
        let finalVoiced = phones.lastIndex { $0 != 0 }
        func canEnter(_ state: Int, at frame: Int) -> Bool {
            guard let bounds else { return true }
            if state == firstVoiced && frame > bounds.firstStartThroughFrame { return false }
            if state == finalVoiced && frame > bounds.finalStartThroughFrame { return false }
            return true
        }
        var previous = [Float](repeating: -.infinity, count: n)
        var row = previous
        var peak = previous
        var nextPeak = previous
        var back = [UInt8](repeating: 255, count: frames * n)
        previous[0] = probability[phones[0]]
        peak[0] = previous[0]
        if phones[0] == 0, n >= 2 {
            previous[1] = probability[phones[1]]
            peak[1] = previous[1]
        }
        let scale = Float(frames) / Float(n)
        for t in 1..<frames {
            if Task.isCancelled { return nil }
            let e = min(1, max(0, edges[t]))
            let stay = logf(1 - e + 0.000001), move = logf(e + 0.000001)
            let f = t * vocab
            for s in 0..<n {
                let observed = probability[f + phones[s]]
                var best = previous[s] + observed + stay
                var delta: UInt8 = 0
                let enter = canEnter(s, at: t)
                if s >= 1 && enter {
                    let candidate = previous[s-1] + probability[f + phones[s-1]] + move + peak[s-1] * scale
                    if candidate > best { best = candidate; delta = 1 }
                }
                if enter, s >= 2, phones[s-1] == 0 {
                    let candidate = previous[s-2] + probability[f + phones[s-2]] + move + peak[s-2] * scale
                    if candidate > best { best = candidate; delta = 2 }
                }
                row[s] = best
                back[t * n + s] = best.isFinite ? delta : 255
                nextPeak[s] = phones[s] == 0 ? 0 : (delta == 0 ? max(peak[s],observed) : observed)
            }
            swap(&previous, &row)
            swap(&peak, &nextPeak)
        }
        var state = n - 1
        if n >= 2, phones[state] == 0, previous[state-1] > previous[state] { state -= 1 }
        guard previous[state].isFinite else { return nil }
        var starts: [(phone: Int, frame: Int)] = []
        for t in stride(from: frames - 1, through: 1, by: -1) {
            let step = Int(back[t * n + state])
            guard step < 3, step <= state else { return nil }
            if step > 0 {
                starts.append((state, t))
                state -= step
            }
        }
        guard state == 0 || (state == 1 && phones[0] == 0) else { return nil }
        starts.append((state, 0))
        starts.reverse()
        guard starts.filter({ phones[$0.phone] != 0 }).count == phones.filter({ $0 != 0 }).count else { return nil }
        let times = starts.map { marker -> Double in
            let fractional = min(0.5, max(-0.5, Double(edgeDiff[marker.frame]) * 0.5))
            return max(0,(Double(marker.frame) + fractional) * frameSeconds)
        }
        var out: [Interval] = []
        var evidence: [Bool] = []
        for i in starts.indices where phones[starts[i].phone] != 0 {
            let end = i + 1 < starts.count ? times[i+1] : Double(frames) * frameSeconds
            guard end > times[i] else { return nil }
            var isSupported = false
            let next = i + 1 < starts.count ? starts[i + 1].frame : frames
            if requireAcousticSupport {
                let phone = phones[starts[i].phone]
                // A forced path always tries to place every target phoneme.
                // Demand actual classifier support, not just a monotone path.
                var supported = false
                for frame in starts[i].frame..<next {
                    let base = frame * vocab
                    if let evidenceMask {
                        if evidenceMask[base + phone] { supported = true; break }
                        continue
                    }
                    let target = probability[base + phone]
                    if target < probability[base] { continue }
                    let strongest = probability[base..<(base + vocab)].max() ?? target
                    if target >= strongest - 1.5 { supported = true; break }
                }
                evidence.append(supported)
                isSupported = supported
            }
            out.append(Interval(phoneIndex: starts[i].phone, start: times[i], end: end, acousticallySupported: isSupported,
                                modelFrameCount: next - starts[i].frame))
        }
        var accepted = !out.isEmpty
        if requireAcousticSupport {
            // Identical acceptance rule. Report evidence before rejection,
            // without rerunning the model or changing the decoded timing.
            let edgeCount = min(3, evidence.count)
            accepted = accepted && !evidence.isEmpty && evidence.filter({ $0 }).count * 5 >= evidence.count * 3 &&
                  evidence.prefix(edgeCount).contains(true) && evidence.suffix(edgeCount).contains(true)
        }
        evidenceObserver?(out, accepted)
        return accepted ? out : nil
    }
}

