// SPDX-License-Identifier: GPL-3.0-only
// Synchronization loop adapted from MeloX NowPlayingLyricSynchronizer.
// See ThirdPartyNotices/MeloX.md for source revision and integration changes.
import Combine
import Foundation

/// One lyric clock drives line focus, overlapping vocals and per-glyph progress.
/// Engine samples replace its anchor; neither SwiftUI nor the scrubber owns time.
@MainActor
final class LyricsCursor: ObservableObject {
    @Published var activeIndex: Int?
    @Published private(set) var activeIndices: Set<Int> = []
    @Published var seekRevision: UInt = 0 {
        didSet { restartTransitions() }
    }

    // The upcoming revision belongs to a natural, same-song wrap, not a scrub.
    private(set) var naturalRepeatRevision: UInt?
    private(set) var explicitSeekRevision: UInt?

    func markUpcomingNaturalRepeat() {
        verifiedReadbackFocus = nil
        naturalRepeatRevision = seekRevision &+ 1
    }

    func markUpcomingExplicitSeek() {
        verifiedReadbackFocus = nil
        let next = seekRevision &+ 1
        if naturalRepeatRevision != next { explicitSeekRevision = next }
    }

    private var clock = LyricPlaybackClock()
    private var lyrics: ParsedLyrics?
    /// The caller's lyrics revision; when given, it replaces comparing the
    /// whole lyrics on every clock sample.
    private var lyricsRevision: UInt?
    private var focusRevision: UInt?
    private var authoredLead: TimeInterval = 0
    private var lines: [TimedLyricLine] = []
    private var indicesByID: [String: Int] = [:]
    private var rate: Double = 0
    private var duration: TimeInterval = 0
    private var advanceTime: TimeInterval = 0
    private var timeOffset: TimeInterval = 0
    private var transition: Task<Void, Never>?
    private var lastSample = Date.distantPast

    private struct VerifiedReadbackFocus {
        let index: Int
        let active: Set<Int>
        let until: TimeInterval
    }

    private var verifiedReadbackFocus: VerifiedReadbackFocus?

    /// Larger differences are seeks or stalls and take effect at once.
    private static let slewLimit: TimeInterval = 0.12

    var playbackTime: TimeInterval { clock.position(duration: duration) + timeOffset }

    private var heldVisualTime: TimeInterval?
    var visualPlaybackTime: TimeInterval { heldVisualTime ?? playbackTime }

    func holdVisualTime() {
        if heldVisualTime == nil { heldVisualTime = playbackTime }
    }

    func releaseVisualTime() { heldVisualTime = nil }

    func timeUntilFocus(at lyricTime: TimeInterval) -> TimeInterval? {
        guard rate > 0 else { return nil }
        return (lyricTime - (playbackTime + advanceTime)) / rate
    }

    func synchronize(lyrics: ParsedLyrics?, revision: UInt? = nil, at time: TimeInterval, playing: Bool,
                     rate: Double = 1, duration: TimeInterval = 0,
                     advanceTime: TimeInterval = 0, timeOffset: TimeInterval = 0,
                     focusRevision: UInt? = nil, verifiedFocus: [Int: [LyricSyllable]] = [:],
                     preserveFocusDuringVerifiedReadback: Bool = false,
                     sampledAt date: Date = Date()) {
        guard time.isFinite, timeOffset.isFinite else { return }
        let changed = revision.map { $0 != lyricsRevision } ?? (self.lyrics != lyrics)
        let projected = !verifiedFocus.isEmpty
        let effectiveLead = projected ? 0 : advanceTime
        let focusChanged = focusRevision != self.focusRevision || (projected && authoredLead != advanceTime)
        let nextRate = playing && rate.isFinite ? max(rate, 0) : 0
        let stateChanged = nextRate != self.rate || effectiveLead != self.advanceTime || timeOffset != self.timeOffset
        let previous = LyricPlaybackTimeline.position(
            at: clock.position(at: date, duration: self.duration) + self.timeOffset + self.advanceTime, in: lines)
        if changed || focusChanged {
            self.lyrics = lyrics
            lyricsRevision = revision
            self.focusRevision = focusRevision
            authoredLead = advanceTime
            let authored = lyrics?.synchronizedLines ?? []
            if projected {
                let focus = LyricPlaybackTimeline.projectFocus(authored, verified: verifiedFocus, authoredLead: advanceTime)
                lines = focus.timeOrderedLines
                indicesByID = focus.displayIndices
            } else {
                lines = authored
                indicesByID = Dictionary(authored.enumerated().map { ($0.element.id, $0.offset) },
                                         uniquingKeysWith: { first, _ in first })
            }
        }
        // The engine reports whole render blocks, so samples jitter around the
        // true position. Snapping to each one stutters the wipe and can bounce
        // focus back across a line boundary; slew small errors, never reversing.
        var anchor = time
        if !changed, timeOffset == self.timeOffset, effectiveLead == self.advanceTime,
           nextRate > 0, self.rate > 0 {
            let projected = clock.position(at: date, duration: self.duration)
            let drift = time - projected
            if abs(drift) < Self.slewLimit {
                let elapsed = max(date.timeIntervalSince(lastSample), 0)
                anchor = projected + max(drift * 0.08, -elapsed * self.rate * 0.5)
            }
        }
        // The authored lead may already have brought a row on screen when the
        // verified cache moves its onset a few frames later. Don't rewind the
        // display for that tiny overlap; release on the actual verified onset.
        let priorMediaTime = clock.position(at: date, duration: self.duration)
        let samePlayback = !changed && timeOffset == self.timeOffset
            && abs(time - priorMediaTime) <= 0.45
        if !samePlayback || focusChanged { verifiedReadbackFocus = nil }
        if preserveFocusDuringVerifiedReadback, samePlayback, focusChanged, nextRate > 0,
           let index = activeIndex, let onset = verifiedFocus[index]?.first?.startTime,
           onset.isFinite {
            let lookupTime = anchor + timeOffset + effectiveLead
            let newPosition = LyricPlaybackTimeline.position(at: lookupTime, in: lines)
            let newIndex = newPosition.highlightedLyricID.flatMap { indicesByID[$0] }
            if onset > lookupTime, onset - lookupTime <= 0.35, (newIndex ?? -1) < index {
                verifiedReadbackFocus = .init(index: index, active: activeIndices, until: onset)
            }
        }
        lastSample = date
        self.duration = duration
        self.advanceTime = effectiveLead
        self.timeOffset = timeOffset
        self.rate = nextRate
        clock.reanchor(to: anchor, rate: nextRate, at: date)
        let current = publishPosition(at: date)
        if changed || focusChanged || stateChanged || transition == nil
            || previous.nextTransitionTime != current.nextTransitionTime {
            restartTransitions()
        }
    }

    @discardableResult
    private func publishPosition(at date: Date = Date()) -> LyricPlaybackPosition {
        let lookupTime = clock.position(at: date, duration: duration) + timeOffset + advanceTime
        let position = LyricPlaybackTimeline.position(at: lookupTime, in: lines)
        let index = position.highlightedLyricID.flatMap { indicesByID[$0] }
        if let held = verifiedReadbackFocus {
            if lookupTime < held.until, (index ?? -1) < held.index {
                if activeIndex != held.index { activeIndex = held.index }
                if activeIndices != held.active { activeIndices = held.active }
                return .init(highlightedLyricID: position.highlightedLyricID,
                             activeLyricIDs: position.activeLyricIDs,
                             nextTransitionTime: min(position.nextTransitionTime ?? held.until, held.until))
            }
            verifiedReadbackFocus = nil
        }
        let active = Set(position.activeLyricIDs.compactMap { indicesByID[$0] })
        if activeIndex != index { activeIndex = index }
        if activeIndices != active { activeIndices = active }
        return position
    }

    private func nextTransitionDelay() -> TimeInterval? {
        let position = publishPosition()
        guard let next = position.nextTransitionTime else { return nil }
        return timeUntilFocus(at: next)
    }

    private func restartTransitions() {
        transition?.cancel()
        transition = nil
        guard rate > 0, !lines.isEmpty else { return }
        // Schedule the next authored transition, then consult the
        // projected engine clock again. A seek/pause/source change cancels it.
        transition = Task { [weak self] in
            while !Task.isCancelled {
                guard let remaining = self?.nextTransitionDelay() else { return }
                guard remaining > 0 else {
                    await Task.yield()
                    continue
                }
                do { try await Task.sleep(for: .seconds(remaining)) }
                catch { return }
            }
        }
    }

    deinit { transition?.cancel() }
}
