import Foundation
import Testing
@testable import HapticEngineCore

struct MultilingualAuthoredLyricsTests {
    @Test func originalUnitsAndHapticStartsAreIndependentOfWritingSystem() throws {
        let units = ["because ", "あ", "り", "が", "とう ", "사", "랑", "해 ", "cafe\u{301} ", "حُب"]
        let starts = units.indices.map { 2000 + 200 * $0 }
        let expected = starts.map { Double($0) / 1000 }
        let yrc = "[2000,2000]" + zip(units, starts).map { "(\($0.1),200,0)\($0.0)" }.joined()
        let qrc = "[2000,2000]" + zip(units, starts).map { "\($0.0)(\($0.1),200)" }.joined()
        let lrc = "[00:02.00]" + zip(units, starts).map {
            "<00:\(String(format: "%.2f", Double($0.1) / 1000))>\($0.0)"
        }.joined() + "<00:04.00>\n[00:06.00]line only"
        for lines in [TimedLyricParser.parseYRC(yrc),
                      TimedLyricParser.parseYRC(QRCLyricNormalizer.normalize(qrc)),
                      TimedLyricParser.parseLRC(lrc)] {
            let line = try #require(lines.first)
            #expect(line.text == units.joined())
            #expect(line.syllables.map(\.text) == units)
            #expect(line.duration == 2)
            #expect(line.syllables.allSatisfy(\.sourceTimedStart))
            #expect(MusicLyricHapticMark.authored(in: lines).map(\.start) == expected)
        }
    }

    @Test func incompleteOrOutOfOrderLRCDoesNotClaimAuthoredWordTiming() throws {
        for source in ["[00:02.00]사랑해",
                       "[00:02.00]<00:02.00>because",
                       "[00:02.00]<00:02.20>あ<00:02.10>り<00:04.00>"] {
            let lines = TimedLyricParser.parseLRC(source)
            let line = try #require(lines.first)
            #expect(line.timingKind == .lineSynchronized)
            #expect(MusicLyricHapticMark.authored(in: lines).isEmpty)
        }
    }

    @MainActor @Test func accentedLatinGraphemesUseTheSameVisualWordEffect() {
        for text in ["café", "cafe\u{301}", "mañana", "hello"] {
            let result = TimedLyricTextBuilder.attributes(from: [.init(text: text, startTime: 2, endTime: 3)])
            #expect(result.count == text.count)
            #expect(result.allSatisfy(\.usesWordTimingForLongTone))
        }
        for text in ["かな", "한글", "中文", "سلام"] {
            let result = TimedLyricTextBuilder.attributes(from: [.init(text: text, startTime: 2, endTime: 3)])
            #expect(result.count == text.count)
            #expect(!result.contains(where: \.usesWordTimingForLongTone))
        }
    }
}
