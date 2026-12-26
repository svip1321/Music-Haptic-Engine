// SPDX-License-Identifier: GPL-3.0-only
// Adapted from youshen2/MeloX, commit a41ea0e1e1fa69fb543d827b853fe3aff5420951.
// Source: MeloX/Core/Lyrics/LyricParser.swift
// Adapted for integration with Coda. See ThirdPartyNotices/MeloX.md.
import Foundation

enum TimedLyricParser {
    static func parse(
        yrc: String,
        lrc: String,
        translatedYRC: String = "",
        translatedLRC: String = "",
        romanizedYRC: String = "",
        romanizedLRC: String = "",
        duetLRC: String? = nil,
        inspectOriginals: (([TimedLyricLine], [TimedLyricLine]) -> Void)? = nil
    ) -> [TimedLyricLine] {
        let synchronizedLines = parseYRC(yrc)
        let lineSynchronizedLines = parseLRC(lrc)
        inspectOriginals?(synchronizedLines, lineSynchronizedLines)
        let lines = synchronizedLines.isEmpty ? lineSynchronizedLines : synchronizedLines
        guard !lines.isEmpty else { return [] }

        let translatedLines = attachSecondaryLyrics(
            synchronizedSource: translatedYRC,
            lineSynchronizedSource: translatedLRC,
            synchronizedOriginalLines: synchronizedLines,
            lineSynchronizedOriginalLines: lineSynchronizedLines,
            to: lines,
            kind: .translation
        )
        let romanizedLines = attachSecondaryLyrics(
            synchronizedSource: romanizedYRC,
            lineSynchronizedSource: romanizedLRC,
            synchronizedOriginalLines: synchronizedLines,
            lineSynchronizedOriginalLines: lineSynchronizedLines,
            to: translatedLines,
            kind: .romanization
        )
        let annotatedLines = attachRomanizationTimings(
            parseYRC(romanizedYRC),
            to: romanizedLines
        )
        return LyricDuetParser.apply(
            lrc: duetLRC ?? lrc,
            to: annotatedLines
        )
    }

    static func parseLRC(_ source: String) -> [TimedLyricLine] {
        let lines = source
            .split(whereSeparator: \Character.isNewline)
            .flatMap { parseLRCLines($0) }
            .sorted { $0.time < $1.time }
        return inferringDurations(
            in: assigningStableIDs(to: lines, kind: "lrc")
        )
    }

    static func parseYRC(_ source: String) -> [TimedLyricLine] {
        let lines = source
            .split(whereSeparator: \Character.isNewline)
            .compactMap { rawLine in
                let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                if line.first == "{" {
                    return parseYRCCredits(line)
                }
                return parseYRCSyllableLine(line)
            }
            .sorted { $0.time < $1.time }
        return assigningStableIDs(to: reconcilingWordEnds(in: lines), kind: "yrc")
    }

    /// An upstream line duration can describe the sum of timed words,
    /// excluding inter-word gaps, while the words themselves carry absolute
    /// start and end timestamps. Use those genuine boundaries when a modest
    /// under-reported duration is corroborated by the next original row.
    /// Do not move, invent or extend any individual word, and do not let a
    /// corrupted, duplicate or far-out-of-row timestamp establish coverage.
    private static func reconcilingWordEnds(in lines: [TimedLyricLine]) -> [TimedLyricLine] {
        var result = lines
        var previousStart: Double?
        var nextDistinctStart: Double?
        for index in lines.indices.reversed() {
            let line = lines[index]
            if let previousStart, previousStart > line.time {
                nextDistinctStart = previousStart
            }
            previousStart = line.time
            guard let next = nextDistinctStart, next.isFinite, line.time.isFinite, line.time >= 0,
                  line.timingKind == .precise, let duration = line.duration,
                  duration.isFinite, duration > 0 else { continue }

            let sung = line.syllables.filter {
                $0.text.precomposedStringWithCompatibilityMapping.unicodeScalars.contains {
                    CharacterSet.alphanumerics.contains($0)
                }
            }
            guard !sung.isEmpty else { continue }
            var latestEnd = -Double.infinity
            var previousWordStart = -Double.infinity
            var valid = true
            for (i, word) in sung.enumerated() {
                guard word.sourceTimedStart, word.startTime.isFinite, word.endTime.isFinite,
                      word.startTime >= max(0, line.time - 0.12),
                      word.startTime > previousWordStart, word.endTime >= word.startTime else {
                    valid = false; break
                }
                if word.endTime == word.startTime {
                    let key = word.text.precomposedStringWithCompatibilityMapping.unicodeScalars
                        .filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
                    guard (key == "っ" || key == "ッ"), i + 1 < sung.count,
                          sung[i + 1].sourceTimedStart,
                          sung[i + 1].startTime == word.startTime,
                          sung[i + 1].endTime > sung[i + 1].startTime else { valid = false; break }
                    continue
                }
                previousWordStart = word.startTime
                latestEnd = max(latestEnd, word.endTime)
            }
            let declaredEnd = line.time + duration
            let overrun = latestEnd - declaredEnd
            // Small millisecond rounding is allowed at the next row
            // boundary. The finite, conservative cap protects against
            // malformed source times even across a long instrumental gap.
            guard valid, latestEnd.isFinite, declaredEnd.isFinite,
                  overrun > 0.0005, overrun <= max(0.75, min(2, duration * 0.5)),
                  latestEnd <= next + 0.025 else { continue }
            result[index] = TimedLyricLine(
                id: line.id, time: line.time, duration: latestEnd - line.time,
                timingKind: line.timingKind, text: line.text, syllables: line.syllables,
                romanization: line.romanization, romanizationSyllables: line.romanizationSyllables,
                translation: line.translation, agent: line.agent, backgroundVocal: line.backgroundVocal
            )
        }
        return result
    }

    private static func assigningStableIDs(
        to lines: [TimedLyricLine],
        kind: String
    ) -> [TimedLyricLine] {
        var occurrenceBySignature: [String: Int] = [:]
        return lines.map { line in
            let signature = "\(line.time.bitPattern):\(stableTextHash(line.text))"
            let occurrence = occurrenceBySignature[signature, default: 0]
            occurrenceBySignature[signature] = occurrence + 1
            return TimedLyricLine(
                id: "\(kind):\(signature):\(occurrence)",
                copying: line
            )
        }
    }

    private static func stableTextHash(_ text: String) -> String {
        TimedLyricLine.stableTextHash(text)
    }

    private static func parseLRCLines(_ rawLine: Substring) -> [TimedLyricLine] {
        let line = String(rawLine)
        let storage = line as NSString
        let matches = lrcTimestampExpression.matches(
            in: line,
            range: NSRange(line.startIndex..., in: line)
        )
        guard let lastMatch = matches.last else { return [] }

        let textStart = NSMaxRange(lastMatch.range)
        let text = storage.substring(from: textStart)
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }

        return matches.compactMap { match in
            guard let minutes = integer(in: match.range(at: 1), from: storage) else {
                return nil
            }
            let rawSeconds = storage.substring(with: match.range(at: 2))
                .replacingOccurrences(of: ":", with: ".")
            guard let seconds = Double(rawSeconds) else { return nil }
            let time = Double(minutes) * 60 + seconds
            if matches.count == 1, let enhanced = parseEnhancedLRC(text, at: time) {
                return enhanced
            }
            return TimedLyricLine(
                time: time,
                timingKind: .lineSynchronized,
                text: text
            )
        }
    }

    /// Enhanced LRC can carry original word/character times independently of
    /// script. Only promote a fully timed row with an explicit closing mark.
    private static func parseEnhancedLRC(_ text: String, at lineTime: TimeInterval) -> TimedLyricLine? {
        let content = text as NSString
        let matches = enhancedLRCExpression.matches(in: text, range: NSRange(location: 0, length: content.length))
        guard matches.count >= 2,
              matches.first?.range.location == 0,
              let last = matches.last, NSMaxRange(last.range) == content.length else { return nil }

        let times = matches.compactMap { mark -> TimeInterval? in
            guard let minutes = integer(in: mark.range(at: 1), from: content),
                  let seconds = Double(content.substring(with: mark.range(at: 2))),
                  seconds >= 0, seconds < 60 else { return nil }
            let time = Double(minutes) * 60 + seconds
            return time.isFinite ? time : nil
        }
        guard times.count == matches.count, let first = times.first, let end = times.last,
              first >= lineTime - 0.001, end > lineTime else { return nil }
        var units: [LyricSyllable] = []
        for index in 0..<(matches.count - 1) {
            let lower = NSMaxRange(matches[index].range)
            let upper = matches[index + 1].range.location
            let start = times[index]
            let finish = times[index + 1]
            guard upper > lower, finish >= start else { return nil }
            let unit = content.substring(with: NSRange(location: lower, length: upper - lower))
            // Retain genuine zero-width punctuation / Japanese closure
            // markers. The coverage validator checks the following anchor.
            if finish == start,
               unit.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }),
               !MusicAuthoredLyricCoverage.isZeroDurationAttachment(unit) { return nil }
            units.append(.init(text: unit, startTime: start, endTime: finish, sourceTimedStart: true))
        }
        return TimedLyricLine(time: lineTime, duration: end - lineTime, timingKind: .precise,
                              text: units.map(\.text).joined(), syllables: units)
    }

    private static let enhancedLRCExpression = try! NSRegularExpression(
        pattern: #"<([0-9]+):([0-9]+(?:\.[0-9]+)?)>"#
    )

    private static func inferringDurations(in lines: [TimedLyricLine]) -> [TimedLyricLine] {
        lines.enumerated().map { index, line in
            if line.timingKind == .precise, line.duration != nil { return line }
            let nextLineTime = index + 1 < lines.count
                ? lines[index + 1].time
                : nil
            let inferredDuration = nextLineTime.flatMap { nextTime in
                let duration = nextTime - line.time
                return duration > 0 ? duration : nil
            } ?? estimatedLastLineDuration(for: line.text)

            return TimedLyricLine(
                id: line.id,
                time: line.time,
                duration: inferredDuration,
                timingKind: line.timingKind,
                text: line.text,
                syllables: line.syllables,
                romanization: line.romanization,
                romanizationSyllables: line.romanizationSyllables,
                translation: line.translation,
                agent: line.agent,
                backgroundVocal: line.backgroundVocal
            )
        }
    }

    private static func estimatedLastLineDuration(for text: String) -> TimeInterval {
        LyricVocalDurationEstimator.estimatedDuration(for: text)
    }

    private static func parseYRCSyllableLine(_ line: String) -> TimedLyricLine? {
        guard line.first == "[",
              let closingBracket = line.firstIndex(of: "]") else { return nil }

        let lineTiming = line[line.index(after: line.startIndex)..<closingBracket]
            .split(separator: ",", omittingEmptySubsequences: false)
        guard lineTiming.count >= 2,
              let lineStartMS = Int(lineTiming[0]),
              let lineDurationMS = Int(lineTiming[1]) else { return nil }

        let content = String(line[line.index(after: closingBracket)...])
        let contentRange = NSRange(content.startIndex..., in: content)
        let matches = syllableExpression.matches(in: content, range: contentRange)
        guard !matches.isEmpty else {
            let text = content.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            return TimedLyricLine(
                time: seconds(fromMilliseconds: lineStartMS),
                duration: seconds(fromMilliseconds: lineDurationMS),
                text: text
            )
        }

        let textStorage = content as NSString
        let syllables = matches.enumerated().compactMap { index, match -> LyricSyllable? in
            guard let startMilliseconds = integer(in: match.range(at: 1), from: textStorage),
                  let durationMilliseconds = integer(in: match.range(at: 2), from: textStorage) else {
                return nil
            }

            let textStart = NSMaxRange(match.range)
            let textEnd = index + 1 < matches.count
                ? matches[index + 1].range.location
                : textStorage.length
            guard textEnd >= textStart else { return nil }

            let text = textStorage.substring(
                with: NSRange(location: textStart, length: textEnd - textStart)
            )
            guard !text.isEmpty else { return nil }

            let startTime = seconds(fromMilliseconds: startMilliseconds)
            return LyricSyllable(
                text: text,
                startTime: startTime,
                endTime: startTime + seconds(fromMilliseconds: durationMilliseconds),
                sourceTimedStart: true
            )
        }

        guard !syllables.isEmpty else { return nil }
        return TimedLyricLine(
            time: seconds(fromMilliseconds: lineStartMS),
            duration: seconds(fromMilliseconds: lineDurationMS),
            text: syllables.map(\.text).joined(),
            syllables: syllables
        )
    }

    private static func attachSecondaryLyrics(
        synchronizedSource: String,
        lineSynchronizedSource: String,
        synchronizedOriginalLines: [TimedLyricLine],
        lineSynchronizedOriginalLines: [TimedLyricLine],
        to lines: [TimedLyricLine],
        kind: SecondaryLyricKind
    ) -> [TimedLyricLine] {
        let synchronizedSecondaryLines = parseYRC(synchronizedSource)
        let synchronizedFallback = synchronizedSecondaryLines.isEmpty
            ? parseLRC(synchronizedSource)
            : synchronizedSecondaryLines
        let lineSynchronizedSecondaryLines = parseLRC(
            lineSynchronizedSource
        )

        let directlyAnnotatedLines = attachSecondaryLines(
            synchronizedFallback,
            to: lines,
            kind: kind
        )
        guard !lineSynchronizedSecondaryLines.isEmpty else {
            return directlyAnnotatedLines
        }

        if synchronizedOriginalLines.isEmpty
            || lineSynchronizedOriginalLines.isEmpty {
            return attachSecondaryLines(
                lineSynchronizedSecondaryLines,
                to: directlyAnnotatedLines,
                kind: kind
            )
        }

        let annotatedOriginalLines = attachSecondaryLines(
            lineSynchronizedSecondaryLines,
            to: lineSynchronizedOriginalLines,
            kind: kind
        )
        let canonicallyAnnotatedLines = transferSecondaryLyrics(
            from: annotatedOriginalLines,
            to: directlyAnnotatedLines,
            kind: kind
        )
        return fillMissingSecondaryLyrics(
            in: canonicallyAnnotatedLines,
            from: directlyAnnotatedLines,
            kind: kind
        )
    }

    private static func attachSecondaryLines(
        _ secondaryLines: [TimedLyricLine],
        to lines: [TimedLyricLine],
        kind: SecondaryLyricKind
    ) -> [TimedLyricLine] {
        guard !secondaryLines.isEmpty else { return lines }

        var lineIndex = 0
        var secondaryTextByLineIndex: [Int: String] = [:]
        for secondaryLine in secondaryLines {
            while lineIndex + 1 < lines.count {
                let currentDistance = abs(
                    lines[lineIndex].time - secondaryLine.time
                )
                let nextDistance = abs(
                    lines[lineIndex + 1].time - secondaryLine.time
                )
                let shouldAdvance = nextDistance < currentDistance
                    || (nextDistance == currentDistance
                        && !lines[lineIndex].isSyllableSynced
                        && lines[lineIndex + 1].isSyllableSynced)
                guard shouldAdvance else { break }
                lineIndex += 1
            }

            let line = lines[lineIndex]
            let normalizedSecondaryText = secondaryLine.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard abs(line.time - secondaryLine.time) <= annotationTolerance,
                  !normalizedSecondaryText.isEmpty,
                  normalizedSecondaryText
                    != line.text.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ),
                  secondaryTextByLineIndex[lineIndex] == nil else {
                continue
            }
            secondaryTextByLineIndex[lineIndex] = normalizedSecondaryText
        }

        return lines.enumerated().map { index, line in
            kind.attaching(
                secondaryTextByLineIndex[index] ?? kind.text(in: line),
                to: line
            )
        }
    }

    private static func attachRomanizationTimings(
        _ romanizedLines: [TimedLyricLine],
        to lines: [TimedLyricLine]
    ) -> [TimedLyricLine] {
        let timedRomanizedLines = romanizedLines.filter {
            !$0.syllables.isEmpty
        }
        guard !timedRomanizedLines.isEmpty else { return lines }

        var lineIndex = 0
        var romanizedLineByIndex: [Int: TimedLyricLine] = [:]
        for romanizedLine in timedRomanizedLines {
            while lineIndex + 1 < lines.count,
                  abs(lines[lineIndex + 1].time - romanizedLine.time)
                    < abs(lines[lineIndex].time - romanizedLine.time) {
                lineIndex += 1
            }

            guard abs(lines[lineIndex].time - romanizedLine.time)
                    <= romanizationTimingTolerance,
                  romanizedLineByIndex[lineIndex] == nil else {
                continue
            }
            romanizedLineByIndex[lineIndex] = romanizedLine
        }

        return lines.enumerated().map { index, line in
            guard let romanizedLine = romanizedLineByIndex[index] else {
                return line
            }
            return line.attachingRomanization(
                romanizedLine.text,
                romanizationSyllables: romanizedLine.syllables
            )
        }
    }

    /// Standard secondary lyrics (`tlyric` and `romalrc`) share the ordinary
    /// LRC timeline while the displayed lyric may use YRC. Match the annotated
    /// LRC back to YRC by normalized original text first, then use a narrow
    /// timestamp fallback.
    private static func transferSecondaryLyrics(
        from sourceLines: [TimedLyricLine],
        to targetLines: [TimedLyricLine],
        kind: SecondaryLyricKind
    ) -> [TimedLyricLine] {
        guard !sourceLines.isEmpty, !targetLines.isEmpty else { return targetLines }

        var minimumTargetIndex = 0
        var secondaryTextByTargetIndex: [Int: String] = [:]
        for sourceLine in sourceLines {
            guard let secondaryText = kind.text(in: sourceLine),
                  minimumTargetIndex < targetLines.count else { continue }

            let candidateRange = minimumTargetIndex..<targetLines.count
            let normalizedSource = normalizedLyricText(sourceLine.text)
            let textMatchedIndex = candidateRange
                .filter { index in
                    guard !normalizedSource.isEmpty else { return false }
                    let targetLine = targetLines[index]
                    return abs(targetLine.time - sourceLine.time) <= textMatchWindow
                        && normalizedLyricText(targetLine.text) == normalizedSource
                }
                .min { left, right in
                    abs(targetLines[left].time - sourceLine.time)
                        < abs(targetLines[right].time - sourceLine.time)
                }

            let targetIndex = textMatchedIndex ?? candidateRange
                .filter { index in
                    let targetLine = targetLines[index]
                    return targetLine.isSyllableSynced
                        && abs(targetLine.time - sourceLine.time)
                            <= annotationTolerance
                }
                .min { left, right in
                    abs(targetLines[left].time - sourceLine.time)
                        < abs(targetLines[right].time - sourceLine.time)
                }

            guard let targetIndex else { continue }
            secondaryTextByTargetIndex[targetIndex] = secondaryText
            minimumTargetIndex = targetIndex + 1
        }

        return targetLines.enumerated().map { index, line in
            kind.attaching(
                secondaryTextByTargetIndex[index] ?? kind.text(in: line),
                to: line
            )
        }
    }

    private static func fillMissingSecondaryLyrics(
        in primaryLines: [TimedLyricLine],
        from fallbackLines: [TimedLyricLine],
        kind: SecondaryLyricKind
    ) -> [TimedLyricLine] {
        guard primaryLines.count == fallbackLines.count else { return primaryLines }

        return primaryLines.indices.map { index in
            let primaryLine = primaryLines[index]
            let fallbackLine = fallbackLines[index]
            guard kind.text(in: primaryLine) == nil,
                  let fallbackText = kind.text(in: fallbackLine) else {
                return primaryLine
            }

            let normalizedFallback = normalizedLyricText(fallbackText)
            let neighboringRange = max(index - 1, 0)...min(
                index + 1,
                primaryLines.count - 1
            )
            let isDuplicateOfNeighbor = neighboringRange.contains { neighborIndex in
                guard let neighborText = kind.text(
                    in: primaryLines[neighborIndex]
                ) else {
                    return false
                }
                return normalizedLyricText(neighborText)
                    == normalizedFallback
            }
            guard !isDuplicateOfNeighbor else {
                return primaryLine
            }
            return kind.attaching(fallbackText, to: primaryLine)
        }
    }

    private static func normalizedLyricText(_ text: String) -> String {
        text
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: .current
            )
            .unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)
            .map(String.init)
            .joined()
    }

    private static func parseYRCCredits(_ line: String) -> TimedLyricLine? {
        guard let data = line.data(using: .utf8),
              let credits = try? JSONDecoder().decode(YRCCredits.self, from: data) else {
            return nil
        }

        let text = credits.items.compactMap(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return TimedLyricLine(
            time: seconds(fromMilliseconds: credits.timestamp),
            text: text
        )
    }

    private static func integer(in range: NSRange, from string: NSString) -> Int? {
        guard range.location != NSNotFound else { return nil }
        return Int(string.substring(with: range))
    }

    private static func seconds(fromMilliseconds milliseconds: Int) -> TimeInterval {
        TimeInterval(milliseconds) / 1_000
    }

    /// YRC stores `(start,duration,metadata)` while QQ QRC stores
    /// `(start,duration)`. Both timelines use absolute millisecond offsets.
    private static let syllableExpression = try! NSRegularExpression(
        pattern: #"\((\d+),(\d+)(?:,[^)]*)?\)"#
    )

    private static let lrcTimestampExpression = try! NSRegularExpression(
        pattern: #"\[(\d+):(\d+(?:[\.:]\d+)?)\]"#
    )

    /// Secondary lyric tracks occasionally differ from the YRC line header by
    /// a few hundred milliseconds. A narrow tolerance preserves alignment
    /// while avoiding reuse across neighboring lyric lines.
    private static let annotationTolerance: TimeInterval = 0.75
    /// Apple rejects transliteration lines whose authored start time does not
    /// match the primary line. Keep a tiny allowance for millisecond parsing,
    /// then fall back to a static annotation instead of inventing timings.
    private static let romanizationTimingTolerance: TimeInterval = 0.01
    private static let textMatchWindow: TimeInterval = 5
}

private enum SecondaryLyricKind {
    case translation
    case romanization

    func text(in line: TimedLyricLine) -> String? {
        switch self {
        case .translation:
            line.translation
        case .romanization:
            line.romanization
        }
    }

    func attaching(_ text: String?, to line: TimedLyricLine) -> TimedLyricLine {
        switch self {
        case .translation:
            line.attachingTranslation(text)
        case .romanization:
            line.attachingRomanization(text)
        }
    }
}

private struct YRCCredits: Decodable {
    struct Item: Decodable {
        let text: String?

        private enum CodingKeys: String, CodingKey {
            case text = "tx"
        }
    }

    let timestamp: Int
    let items: [Item]

    private enum CodingKeys: String, CodingKey {
        case timestamp = "t"
        case items = "c"
    }
}
