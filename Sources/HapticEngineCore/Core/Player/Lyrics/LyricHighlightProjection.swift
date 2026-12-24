import Foundation

/// Display data only. The renderer, row identity and playback clock stay unchanged.
enum LyricHighlightProjection {
    struct Anchor: Equatable, Sendable {
        let original: TimeInterval
        let refined: TimeInterval
    }

    static func project(_ words: [LyricWord], using anchors: [TimeInterval: TimeInterval],
                        freezeUntil: TimeInterval) -> [LyricWord] {
        guard let first = words.first, first.start > freezeUntil else { return words }
        var output = words
        var previousStart = -Double.infinity
        for (index, word) in words.enumerated() {
            let start = anchors[word.start] ?? word.start
            guard start.isFinite, abs(start - word.start) <= 0.065001, start > freezeUntil,
                  start >= previousStart, word.end > start else { return words }
            previousStart = start
            output[index] = LyricWord(text: word.text, start: start, duration: word.end - start)
        }
        return output
    }

    /// Preserve provider romanization. Create matching timing only when every
    /// source part has an independently verified exact spelling in the row.
    static func romanization(_ renderedText: String, originals: [LyricWord],
                            read: (String) -> String?) -> [LyricWord]? {
        let normalized = renderedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !originals.isEmpty else { return nil }
        var rest = normalized[...]
        var result: [LyricWord] = []
        for (index, original) in originals.enumerated() {
            let raw = original.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let part = (read(raw) ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty, let end = rest.index(rest.startIndex, offsetBy: part.count, limitedBy: rest.endIndex),
                  String(rest[..<end]).compare(part, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
            else { return nil }
            var spaceEnd = end
            while spaceEnd < rest.endIndex && rest[spaceEnd].isWhitespace { rest.formIndex(after: &spaceEnd) }
            let text = String(rest[..<spaceEnd])
            guard index == 0 || !text.isEmpty else { return nil }
            result.append(LyricWord(text: text, start: original.start, duration: original.duration))
            rest = rest[spaceEnd...]
        }
        return rest.isEmpty && result.map(\.text).joined() == normalized ? result : nil
    }
}
