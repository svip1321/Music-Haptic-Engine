// SPDX-License-Identifier: GPL-3.0-only
// Adapted from youshen2/MeloX, commit a41ea0e1e1fa69fb543d827b853fe3aff5420951.
// Source: MeloX/Core/Lyrics/LyricPlaybackTimeline.swift
// Adapted for integration with Coda. See ThirdPartyNotices/MeloX.md.
import Foundation

struct LyricPlaybackPosition: Equatable {
    let highlightedLyricID: TimedLyricLine.ID?
    let activeLyricIDs: Set<TimedLyricLine.ID>
    let nextTransitionTime: TimeInterval?
}

enum LyricPlaybackTimeline {
    struct FocusProjection {
        let timeOrderedLines: [TimedLyricLine]
        let displayIndices: [String: Int]
    }

    /// The view keeps provider order and IDs; only lookup is time-sorted.
    /// Lyrics without a verified override retain their original focus lead.
    static func projectFocus(_ authored: [TimedLyricLine], verified: [Int: [LyricSyllable]],
                             authoredLead: TimeInterval) -> FocusProjection {
        let indexed = authored.enumerated().map { index, line -> (Int, TimedLyricLine) in
            if let words = verified[index], let first = words.first, let last = words.last,
               first.startTime.isFinite, last.endTime.isFinite, first.startTime >= 0,
               last.endTime > first.startTime {
                return (index, withFocus(line, time: first.startTime, duration: last.endTime - first.startTime,
                                         kind: .precise, words: words))
            }
            if authoredLead != 0 {
                return (index, withFocus(line, time: line.time - authoredLead, duration: line.duration,
                                         kind: line.timingKind, words: line.syllables))
            }
            return (index, line)
        }
        let sorted = indexed.sorted { a, b in
            a.1.time == b.1.time ? a.0 < b.0 : a.1.time < b.1.time
        }
        return .init(timeOrderedLines: sorted.map { $0.1 },
                     displayIndices: Dictionary(indexed.map { ($0.1.id, $0.0) }, uniquingKeysWith: { first, _ in first }))
    }

    private static func withFocus(_ line: TimedLyricLine, time: TimeInterval, duration: TimeInterval?,
                                  kind: LyricLineTimingKind, words: [LyricSyllable]) -> TimedLyricLine {
        .init(id: line.id, time: time, duration: duration, timingKind: kind, text: line.text, syllables: words,
              romanization: line.romanization, romanizationSyllables: line.romanizationSyllables,
              translation: line.translation, agent: line.agent, backgroundVocal: line.backgroundVocal)
    }

    static func position(
        at playbackTime: TimeInterval,
        in lyrics: [TimedLyricLine]
    ) -> LyricPlaybackPosition {
        guard !lyrics.isEmpty else {
            return LyricPlaybackPosition(
                highlightedLyricID: nil,
                activeLyricIDs: [],
                nextTransitionTime: nil
            )
        }

        var lowerBound = lyrics.startIndex
        var upperBound = lyrics.endIndex
        while lowerBound < upperBound {
            let middleIndex = lowerBound + (upperBound - lowerBound) / 2
            if lyrics[middleIndex].time <= playbackTime {
                lowerBound = middleIndex + 1
            } else {
                upperBound = middleIndex
            }
        }

        let latestStartedLyricID = lowerBound > lyrics.startIndex
            ? lyrics[lyrics.index(before: lowerBound)].id
            : nil
        var activeLyrics = lyrics[..<lowerBound].filter { line in
            guard line.time <= playbackTime else { return false }
            switch line.timingKind {
            case .precise:
                guard let duration = line.duration,
                      duration > 0 else {
                    return line.id == latestStartedLyricID
                }
                return playbackTime < line.time + duration
            case .lineSynchronized:
                return line.id == latestStartedLyricID
            }
        }
        if activeLyrics.isEmpty,
           let latestStartedLyricID,
           let highlightedLine = lyrics[..<lowerBound].last(where: {
               $0.id == latestStartedLyricID
           }) {
            activeLyrics = [highlightedLine]
        }
        let highlightedLyricID = activeLyrics.last(where: {
            $0.agent?.alignment != .flipped
        })?.id ?? activeLyrics.last.map {
            inheritedFocusLyricID(
                for: $0,
                in: lyrics[..<lowerBound]
            )
        } ?? latestStartedLyricID
        let activeLyricIDs = Set(activeLyrics.map(\.id))
        let nextStartTime = lowerBound < lyrics.endIndex
            ? lyrics[lowerBound].time
            : nil
        let nextEndTime = activeLyrics.compactMap { line -> TimeInterval? in
            guard line.timingKind == .precise,
                  let duration = line.duration,
                  duration > 0 else {
                return nil
            }
            let end = line.time + duration
            return end > playbackTime ? end : nil
        }.min()
        let nextTransitionTime = [nextStartTime, nextEndTime]
            .compactMap { $0 }
            .min()
        return LyricPlaybackPosition(
            highlightedLyricID: highlightedLyricID,
            activeLyricIDs: activeLyricIDs,
            nextTransitionTime: nextTransitionTime
        )
    }

    /// Apple Music keeps overlapping lines in a selected-lines collection.
    /// A secondary agent that starts while another line is selected joins
    /// that selection instead of becoming a new scroll focus when the first
    /// line finishes. A secondary line that starts alone still owns focus.
    private static func inheritedFocusLyricID(
        for target: TimedLyricLine,
        in startedLyrics: ArraySlice<TimedLyricLine>
    ) -> TimedLyricLine.ID {
        typealias FocusEntry = (
            endTime: TimeInterval,
            ownerID: TimedLyricLine.ID,
            isPrimary: Bool
        )
        var overlappingEntries: [FocusEntry] = []

        for line in startedLyrics {
            overlappingEntries.removeAll {
                $0.endTime <= line.time
            }

            let isPrimary = line.agent?.alignment != .flipped
            let ownerID: TimedLyricLine.ID
            if isPrimary {
                ownerID = line.id
            } else if let primaryEntry = overlappingEntries.last(where: {
                $0.isPrimary
            }) {
                ownerID = primaryEntry.ownerID
            } else {
                ownerID = overlappingEntries.last?.ownerID ?? line.id
            }

            if line.id == target.id {
                return ownerID
            }

            guard line.timingKind == .precise,
                  let duration = line.duration,
                  duration > 0 else {
                continue
            }
            overlappingEntries.append(
                (
                    endTime: line.time + duration,
                    ownerID: ownerID,
                    isPrimary: isPrimary
                )
            )
        }

        return target.id
    }
}
