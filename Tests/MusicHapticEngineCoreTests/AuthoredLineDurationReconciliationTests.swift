import XCTest
@testable import HapticEngineCore

/// Synthetic original text only. Absolute source word times outrank a
/// provider's under-reported line header when the next row corroborates it.
final class AuthoredLineDurationReconciliationTests: XCTestCase {
    private func response(lrc: String, yrc: String) -> LyricResponse {
        .init(lrc: .init(lyric:lrc), tlyric:nil, romalrc:nil,
              yrc:.init(lyric:yrc), ytlrc:nil, yromalrc:nil,
              lyricUser:nil, transUser:nil, nolyric:nil, uncollected:nil)
    }

    func testUnderReportedLineDurationPreservesAllOriginalTimesAndGreenCoverage() {
        // Header durations omit silent inter-word gaps. Words have genuine,
        // monotonically increasing absolute times and end at the next row.
        let lrc = "[00:01.00]甲乙丙\n[00:03.00]丁戊己\n[00:05.00]庚辛壬"
        let yrc = "[1000,1650](1000,500,0)甲(1700,500,0)乙(2500,500,0)丙\n" +
            "[3000,1680](3000,480,0)丁(3500,500,0)戊(4300,700,0)己\n" +
            "[5000,1500](5000,500,0)庚(5500,500,0)辛(6000,500,0)壬"
        let input=response(lrc:lrc,yrc:yrc)
        let raw=TimedLyricParser.parseYRC(yrc)
        XCTAssertEqual(raw.count,3)
        XCTAssertEqual(raw[0].duration ?? 0,2,accuracy:0.000001)
        XCTAssertEqual(raw[1].duration ?? 0,2,accuracy:0.000001)
        XCTAssertEqual(raw[2].duration ?? 0,1.5,accuracy:0.000001)
        XCTAssertEqual(raw[0].syllables.map(\.startTime),[1,1.7,2.5])
        XCTAssertEqual(raw[0].syllables.map(\.endTime),[1.5,2.2,3])
        XCTAssertTrue(MusicAuthoredLyricCoverage.complete(response:input))
        let parsed=LyricsParser.parse(input)
        XCTAssertTrue(parsed.hasCompleteAuthoredWordTiming)
        XCTAssertEqual(MusicLyricHapticMark.authored(in: parsed.vocalTimingTimeline ?? []).count,9)
    }

    func testDurationRepairRejectsUncorroboratedOrMalformedTiming() {
        let lrc = "[00:01.00]甲乙\n[00:03.00]丙丁"
        let tail = "[3000,1000](3000,500,0)丙(3500,500,0)丁"
        let malformed = [
            // The claimed word crosses the next original lyric row.
            "[1000,1500](1000,500,0)甲(2600,900,0)乙",
            // Duplicate independent positive-duration word starts.
            "[1000,1500](2400,600,0)甲(2400,600,0)乙",
            // A zero-length ordinary sung unit is not a valid closure.
            "[1000,1500](1000,0,0)甲(2400,600,0)乙",
            // A missing timed unit / whole-line placeholder is not repaired.
            "[1000,1500]甲乙",
        ]
        for first in malformed {
            let yrc=first+"\n"+tail
            let input=response(lrc:lrc,yrc:yrc)
            XCTAssertEqual(TimedLyricParser.parseYRC(yrc).first?.duration,1.5)
            XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response:input))
            XCTAssertFalse(LyricsParser.parse(input).hasCompleteAuthoredWordTiming)
        }
        // No following original row can corroborate a large terminal
        // overrun; preserve the ordinary strict validation behavior.
        let terminal=response(lrc:"[00:01.00]甲乙",yrc:"[1000,1500](1000,500,0)甲(2500,500,0)乙")
        XCTAssertFalse(MusicAuthoredLyricCoverage.complete(response:terminal))
    }
}
