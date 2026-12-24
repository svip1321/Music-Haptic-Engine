import Foundation

/// Assigns verified recognition ranges to the existing lyric spelling.
/// It never subdivides an audio range or treats two similar phrases as equal.
enum LyricLineEvidenceAlignment {
    struct Span: Sendable {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let confidence: Double
    }

    static func match(_ lyric: String, start: TimeInterval, nextLine: TimeInterval,
                      spans: [Span]) -> [LyricWord]? {
        guard start.isFinite, nextLine.isFinite, nextLine - start >= 0.10 else { return nil }
        let expected = normalize(lyric)
        guard expected.count >= 2, expected.count <= 120 else { return nil }
        let low = max(0, start - 0.30), high = min(nextLine + 0.08, start + 20)
        let candidates = spans.filter { $0.start.isFinite && $0.end.isFinite &&
            $0.start >= low && $0.end <= high && $0.end > $0.start &&
            !normalize($0.text).isEmpty }.sorted { $0.start < $1.start }
        guard candidates.count > 1, candidates.count <= 96 else { return nil }
        var matches: [[Span]] = []
        for index in candidates.indices {
            let part = candidates[index]
            guard abs(part.start - start) <= 1.15 else { continue }
            var remaining = expected[...]
            var match: [Span] = []
            for span in candidates[index...] {
                let unit = normalize(span.text)
                guard span.confidence.isFinite, span.confidence >= 0.78,
                      span.start >= (match.last?.end ?? low) - 0.010,
                      span.start - (match.last?.end ?? part.start) <= 2.3,
                      remaining.hasPrefix(unit) else { break }
                remaining = remaining.dropFirst(unit.count)
                match.append(span)
                if remaining.isEmpty {
                    if match.count > 1 { matches.append(match) }
                    break
                }
            }
            if matches.count > 1 { return nil }
        }
        guard let match = matches.first else { return nil }
        // Walk original graphemes so capitalization, accents and punctuation are
        // unchanged. Keep end-of-word punctuation with the preceding wipe.
        var cursor = lyric.startIndex
        var words: [LyricWord] = []
        for span in match {
            let startOfText = cursor
            let need = normalize(span.text)
            var consumed = ""
            while cursor < lyric.endIndex && consumed.count < need.count {
                consumed += normalize(String(lyric[cursor]))
                lyric.formIndex(after: &cursor)
            }
            guard consumed == need else { return nil }
            while cursor < lyric.endIndex && normalize(String(lyric[cursor])).isEmpty {
                lyric.formIndex(after: &cursor)
            }
            words.append(.init(text: String(lyric[startOfText..<cursor]), start: span.start,
                               duration: span.end - span.start))
        }
        return cursor == lyric.endIndex ? words : nil
    }

    private static func normalize(_ value: String) -> String {
        String(value.precomposedStringWithCanonicalMapping
            .folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
