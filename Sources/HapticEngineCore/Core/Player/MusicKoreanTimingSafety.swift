import Foundation

/// Prevent obvious forced-fit boundaries from the Korean beta replacing
/// provider timing. Passing these sanity checks isn't a claim of accuracy.
enum MusicKoreanTimingSafety {
    static let minimumOrdinaryDurationMs = 28
    static let ordinaryStartToleranceMs = 700
    static let evidenceStartToleranceMs = 1_800
    static let requiredEvidencePercent = 70
    static func minimumEvidenceDurationMs(frameMs: Int) -> Int { max(8, frameMs * 2) }

    struct PhoneEvidence: Sendable {
        let frames: Int
        let supportedPhones: Int
        let totalPhones: Int
    }

    struct Diagnostic: Codable, Sendable {
        struct Syllable: Codable, Sendable {
            let index: Int
            let text: String
            let startMs: Int
            let endMs: Int
            let durationMs: Int
            let modelFrameCount: Int?
            let totalPhones: Int?
            let supportedPhones: Int?
            let allPhonesSupported: Bool
            let flags: [String]
        }

        let gate: String
        let authoredStartMs: Int
        let firstOnsetOffsetMs: Int?
        let frameDurationMs: Double
        let ordinaryMinimumMs: Int
        let evidenceMinimumMs: Int
        let ordinaryStartToleranceMs: Int
        let evidenceStartToleranceMs: Int
        let requiredEvidencePercent: Int
        let syllableCount: Int
        let fullySupportedSyllables: Int
        let firstSyllableSupported: Bool
        let lastSyllableSupported: Bool
        let blockers: [String]
        let syllables: [Syllable]
    }

    // Observation only: the existing predicates remain the only authority
    // for accepting a timing path. Values are recorded before fallback.
    static func diagnostic(_ words: [MusicAlignmentSidecar.Word], authoredStart: Int,
                           supported: Set<Int>, frameDurationMs: Double, frameMs: Int,
                           phones: [PhoneEvidence], boundary: MusicLyricAlignmentWindow.BoundaryIssue? = nil,
                           clipEndMs: Int? = nil) -> Diagnostic {
        let minEvidence = minimumEvidenceDurationMs(frameMs: frameMs)
        let boundaryMinimum = max(10, Int(ceil(frameDurationMs * 2)))
        let offset = words.first.map { $0.startMs - authoredStart }
        let firstOK = supported.contains(0)
        let lastOK = supported.contains(words.count - 1)
        var blockers: [String] = []
        if let boundary {
            blockers.append(boundary.rawValue)
        } else {
            if (offset ?? Int.max) > evidenceStartToleranceMs { blockers.append("firstOnsetBeyondEvidenceTolerance") }
            if !firstOK { blockers.append("firstSyllableLacksEvidence") }
            if !lastOK { blockers.append("lastSyllableLacksEvidence") }
            if supported.count * 100 < words.count * requiredEvidencePercent { blockers.append("lineEvidenceBelow70Percent") }
        }
        var syllables: [Diagnostic.Syllable] = []
        var groupBlockers = Set<String>()
        for (i, word) in words.enumerated() {
            let duration = word.endMs - word.startMs
            let evidenced = supported.contains(i)
            var flags: [String] = []
            if duration < minimumOrdinaryDurationMs { flags.append("under28ms") }
            if boundary == nil {
                if duration < minimumOrdinaryDurationMs {
                    if duration < minEvidence { flags.append("belowEvidenceDuration"); groupBlockers.insert("syllableBelowEvidenceDuration") }
                    if !evidenced { flags.append("shortSyllableLacksEvidence"); groupBlockers.insert("shortSyllableLacksEvidence") }
                }
                if i > 0 && word.startMs < words[i - 1].endMs {
                    flags.append("overlapsPreviousSyllable"); groupBlockers.insert("syllablesOverlap")
                }
            } else if boundary == .compressedWord, duration < 18 && !(duration >= boundaryMinimum && evidenced) {
                flags.append("failsLongWindowDurationCheck")
            } else if boundary == .lateHead, i == 0 {
                flags.append("firstOnsetTooLateForWindow")
            } else if boundary == .clippedTail, i == words.count - 1, let clipEndMs, word.endMs >= clipEndMs - 40 {
                flags.append("tailClipsWindow")
            }
            let phone = phones.indices.contains(i) ? phones[i] : nil
            syllables.append(.init(index: i + 1, text: String(word.text.prefix(32)), startMs: word.startMs,
                endMs: word.endMs, durationMs: duration, modelFrameCount: phone?.frames,
                totalPhones: phone?.totalPhones, supportedPhones: phone?.supportedPhones,
                allPhonesSupported: evidenced, flags: flags))
        }
        blockers += groupBlockers.sorted()
        return .init(gate: boundary == nil ? "koreanSyllableValidation" : "longWindowValidation",
            authoredStartMs: authoredStart, firstOnsetOffsetMs: offset, frameDurationMs: frameDurationMs,
            ordinaryMinimumMs: boundary == nil ? minimumOrdinaryDurationMs : 18,
            evidenceMinimumMs: boundary == nil ? minEvidence : boundaryMinimum,
            ordinaryStartToleranceMs: boundary == nil ? ordinaryStartToleranceMs : 1300,
            evidenceStartToleranceMs: boundary == nil ? evidenceStartToleranceMs : 1300,
            requiredEvidencePercent: boundary == nil ? requiredEvidencePercent : 0,
            syllableCount: words.count, fullySupportedSyllables: supported.count,
            firstSyllableSupported: firstOK, lastSyllableSupported: lastOK, blockers: blockers,
            syllables: syllables)
    }

    /// Only repair internally connected short groups with a usable clock on
    /// both sides. Weak line starts/ends are not a license to invent an anchor.
    static func smoothConnected(_ words: [MusicAlignmentSidecar.Word], authoredStart: Int,
                                supported: Set<Int>, frameMs: Int, vocalPoints: () throws -> [Int]) rethrows
    -> [MusicAlignmentSidecar.Word]? {
        guard words.count >= 3, words[0].startMs <= authoredStart + evidenceStartToleranceMs,
              supported.contains(0), supported.contains(words.count - 1),
              supported.count * 100 >= words.count * requiredEvidencePercent,
              zip(words, words.dropFirst()).allSatisfy({ $0.endMs <= $1.startMs }) else { return nil }
        let minimum = minimumEvidenceDurationMs(frameMs: frameMs)
        let doubtful = words.indices.filter {
            let length = words[$0].endMs - words[$0].startMs
            return length < minimumOrdinaryDurationMs && (length < minimum || !supported.contains($0))
        }
        guard !doubtful.isEmpty else { return nil }
        var runs: [ClosedRange<Int>] = []
        for i in doubtful {
            if let last = runs.last, last.upperBound + 1 == i {
                runs[runs.count - 1] = last.lowerBound...i
            } else { runs.append(i...i) }
        }
        var changes: [(range: Range<Int>, start: Int, end: Int)] = []
        for run in runs {
            let a = run.lowerBound - 1
            let b = run.upperBound + 1
            guard a >= 0, b < words.count, b - a <= 4,
                  supported.contains(a), supported.contains(b),
                  words[a].endMs - words[a].startMs >= minimumOrdinaryDurationMs,
                  words[b].endMs - words[b].startMs >= minimumOrdinaryDurationMs,
                  (changes.last?.range.upperBound ?? 0) <= a else { return nil }
            // Never sweep through a real pause between the words.
            guard (a..<b).allSatisfy({ words[$0 + 1].startMs - words[$0].endMs <= 45 }) else { return nil }
            let start = words[a].startMs, end = words[b].startMs
            guard (b - a) * minimumOrdinaryDurationMs <= end - start, end - start <= 2400 else { return nil }
            changes.append((a..<b, start, end))
        }
        let heard = try vocalPoints()
        var output = words
        for change in changes {
            for (i, index) in change.range.enumerated() {
                let span = change.end - change.start
                let start = change.start + span * i / change.range.count
                let end = change.start + span * (i + 1) / change.range.count
                output[index] = .init(text: words[index].text, startMs: start, endMs: end,
                    joinsPriorDisplayWord: words[index].joinsPriorDisplayWord,
                    separatedVocalPointsMs: heard.filter { start <= $0 && $0 < end })
            }
        }
        return output
    }

    /// Conservative attack detector, called only on Kim-separated 44.1kHz
    /// samples from this attempt. Do not use the estimated syllable edges.
    static func vocalAttacks(_ pcm: [Float], startingMs: Int) throws -> [Int] {
        let block = 441 // 10 ms
        guard pcm.count >= block * 8 else { return [] }
        var energy: [Float] = [], change: [Float] = []
        var previous: Float = 0
        for frame in 0..<(pcm.count / block) {
            if frame.isMultiple(of: 32) { try Task.checkCancellation() }
            var e: Float = 0, d: Float = 0
            for sample in pcm[(frame * block)..<((frame + 1) * block)] {
                guard sample.isFinite else { return [] }
                let diff = sample - previous
                previous = sample
                e += sample * sample
                d += diff * diff
            }
            energy.append(sqrt(e / Float(block)))
            change.append(sqrt(d / Float(block)))
        }
        let ordered = energy.sorted()
        let crest = ordered[ordered.count * 9 / 10]
        let floor = max(0.006, ordered[ordered.count / 5] * 2.3, crest * 0.12)
        var points: [Int] = []
        for f in 3..<(energy.count - 2) {
            let before = (energy[f-3] + energy[f-2] + energy[f-1]) / 3
            let after = (energy[f] + energy[f+1] + energy[f+2]) / 3
            let priorChange = (change[f-3] + change[f-2] + change[f-1]) / 3
            let newChange = max(change[f], change[f+1])
            let clearOnset = before < floor * 0.55 && after >= floor * 1.4
            let articulation = after >= max(floor, before * 1.65) &&
                newChange >= max(0.0015, priorChange * 2.3) &&
                newChange / max(after, 0.001) >= priorChange / max(before, 0.001) * 1.22
            let time = startingMs + f * 10
            if (clearOnset || articulation), after > before + floor * 0.34,
               time - (points.last ?? startingMs - 100) >= 95 {
                points.append(time)
            }
        }
        return points
    }

    static func accepts(_ words: [MusicAlignmentSidecar.Word], authoredStart: Int) -> Bool {
        guard let first = words.first, (0...7_200_000).contains(authoredStart) else { return false }
        return first.startMs <= authoredStart + 700
            && words.allSatisfy { $0.endMs >= $0.startMs && $0.endMs - $0.startMs >= 28 }
    }
    enum Rejection: String {
        case lateStart, shortSyllable
    }

    static func rejection(_ words: [MusicAlignmentSidecar.Word], authoredStart: Int) -> Rejection? {
        guard let first = words.first else { return .shortSyllable }
        if first.startMs > authoredStart + 700 { return .lateStart }
        return words.contains { $0.endMs - $0.startMs < 28 } ? .shortSyllable : nil
    }

    /// Only a second path backed by real per-group acoustic scores may rescue
    /// a shifted onset or quick syllable. Original words and order are intact.
    static func acceptsEvidence(_ words: [MusicAlignmentSidecar.Word], authoredStart: Int,
                                supported: Set<Int>, modelFrameMs: Int) -> Bool {
        guard let first = words.first, !words.isEmpty, first.startMs <= authoredStart + 1_800,
              supported.contains(0), supported.contains(words.count - 1),
              supported.count * 10 >= words.count * 7 else { return false }
        let minimumDuration = max(8, modelFrameMs * 2)
        return words.indices.allSatisfy { i in
            let word = words[i]
            let length = word.endMs - word.startMs
            return (i == 0 || word.startMs >= words[i-1].endMs) &&
                (length >= 28 || (length >= minimumDuration && supported.contains(i)))
        }
    }
}
