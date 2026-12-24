import Foundation
import NaturalLanguage

/// Translation isn't sung. Provider timing is preferred; otherwise spread
/// language-appropriate word groups over actual *sung* word windows, not over silence
/// or the next line. Estimated groups are display-only.
enum LyricTranslationPhrasing {
    static func authored(_ translated: String, lineTime: Double, duration: Double?,
                         candidates: [TimedLyricLine]) -> [LyricWord]? {
        let matched = candidates.filter { candidate in
            abs(candidate.time - lineTime) <= 0.75 && candidate.text.trimmingCharacters(in: .whitespacesAndNewlines) == translated
        }
        guard matched.count == 1, let candidate = matched.first, candidate.syllables.count > 1,
              candidate.syllables.allSatisfy(\.sourceTimedStart),
              candidate.syllables.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == translated
        else { return nil }
        var previous = max(0, lineTime - 0.25)
        var words: [LyricWord] = []
        for word in candidate.syllables {
            guard word.startTime.isFinite, word.endTime.isFinite, word.startTime >= previous,
                  word.endTime > word.startTime, duration.map({ word.endTime <= lineTime + $0 + 0.25 }) ?? true else { return nil }
            previous = word.startTime
            words.append(.init(text: word.text, start: word.startTime, duration: word.endTime - word.startTime))
        }
        return words
    }

    static func estimate(_ translated: String, source: [LyricWord]) -> [LyricWord]? {
        guard translated.count <= 150,
              translated.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
              !source.isEmpty else { return nil }
        var windows: [(start: Double, end: Double)] = []
        for word in source where word.text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
            guard word.start.isFinite, word.end.isFinite, word.start >= 0, word.end > word.start else { return nil }
            if let last = windows.last, word.start < last.start { return nil }
            if let last = windows.last, word.start <= last.end {
                windows[windows.count - 1].end = max(last.end, word.end)
            } else { windows.append((word.start, word.end)) }
        }
        let total = windows.reduce(0) { $0 + $1.end - $1.start }
        guard total.isFinite, total >= 0.20, let first = windows.first, let last = windows.last,
              last.end - first.start <= 30 else { return nil }

        let chunks = phrases(translated)
        guard chunks.count > 1, chunks.joined() == translated else { return nil }
        let weights = chunks.map { max(1, $0.filter { $0.isLetter || $0.isNumber }.count) }
        let sum = weights.reduce(0,+)
        // Coordinate excludes musical rests; the end of one group may fall
        // on the near bank of a rest while the next begins on the far bank.
        func time(_ coordinate: Double, end: Bool) -> Double {
            var distance = coordinate
            for window in windows {
                let length = window.end - window.start
                if distance < length - 0.00001 || (end && distance <= length + 0.00001) {
                    return min(window.end, window.start + max(0,distance))
                }
                distance -= length
            }
            return last.end
        }
        var offset = 0
        var result: [LyricWord] = []
        for (chunk, weight) in zip(chunks,weights) {
            let start = time(total * Double(offset) / Double(sum), end: false)
            offset += weight
            let end = time(total * Double(offset) / Double(sum), end: true)
            guard end - start > 0.045 else { return nil }
            result.append(.init(text: chunk, start: start, duration: end - start))
        }
        return result
    }

    static func lineProgression(_ text: String, start: Double, duration: Double?) -> [LyricWord]? {
        guard let duration, duration.isFinite, start.isFinite, start >= 0, duration >= 0.48,
              text.filter({ $0.isLetter || $0.isNumber }).count >= 4 else { return nil }
        let cap = min(duration, LyricVocalDurationEstimator.estimatedDuration(for: text))
        return estimate(text, source: [.init(text: text, start: start, duration: cap)])
    }

    private static func phrases(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        if let language = NLLanguageRecognizer.dominantLanguage(for: text) {
            tokenizer.setLanguage(language)
        }
        var parts: [String] = []
        var pending = ""
        var end = text.startIndex
        let boundaries: Set<Character> = Set("，。！？；：、,.!?;:…")
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            guard range.lowerBound >= end else { return true }
            let gap = text[end..<range.lowerBound]
            pending += gap
            if gap.contains(where: { boundaries.contains($0) }), pending.contains(where: \.isLetter) {
                parts.append(pending); pending = ""
            }
            pending += text[range]
            end = range.upperBound
            if pending.filter({ $0.isLetter || $0.isNumber }).count >= 3 {
                if end < text.endIndex, boundaries.contains(text[end]) {
                    pending.append(text[end]); text.formIndex(after: &end)
                }
                parts.append(pending); pending = ""
            }
            return true
        }
        pending += text[end...]
        if !pending.isEmpty {
            if pending.filter({ $0.isLetter || $0.isNumber }).count <= 1, !parts.isEmpty {
                parts[parts.count - 1] += pending
            } else { parts.append(pending) }
        }
        return parts
    }
}
