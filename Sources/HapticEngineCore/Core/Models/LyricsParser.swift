import Foundation
import NaturalLanguage

/// One timed word (or short run) inside a verbatim (yrc) lyric line.
struct LyricWord: Hashable, Sendable {
    let text: String
    let start: TimeInterval
    let duration: TimeInterval
    var uniformLinear = false
    var end: TimeInterval { start + duration }
}

struct LyricLine: Identifiable, Hashable {
    let id: Int
    var time: TimeInterval
    let text: String
    var translation: String?
    var romaji: String?
    /// Base text split so each reading sits over the kanji it belongs to.
    /// Nil when there is nothing to annotate.
    var furigana: [RubySegment]?
    /// Per-word timings for karaoke highlighting; nil when only line-level
    /// (lrc) timing is available.
    var words: [LyricWord]?
    /// Provider-authored Romanization timing only. Never copy original timings
    /// onto a transliteration: the text and its syllable boundaries can differ.
    var romanizationWords: [LyricWord]? = nil
    var providerTranslationWords: [LyricWord]? = nil
    var translationWords: [LyricWord]? = nil
    var romanizationWordsAreEstimated = false
    var wordsAreLineEstimate = false

    mutating func updateSecondaryLyricPhrasing() {
        if words?.isEmpty != false, let providerTranslationWords {
            words = LyricTranslationPhrasing.estimate(text, source: providerTranslationWords)
        }
        translationWords = providerTranslationWords ?? translation.flatMap {
            LyricTranslationPhrasing.estimate($0, source: words ?? [])
        }
        if let romaji, romanizationWords == nil || romanizationWordsAreEstimated {
            romanizationWordsAreEstimated = true
            romanizationWords = LyricHighlightProjection.romanization(romaji, originals: words ?? [],
                                                                      read: RomajiTranscriber.transcribe)
                ?? LyricTranslationPhrasing.estimate(romaji, source: words ?? [])
        }
    }

    var timedTranslationLine: LyricLine? {
        guard let translation, let translationWords, !translationWords.isEmpty else { return nil }
        return LyricLine(id: id, time: time, text: translation, words: translationWords)
    }

    var timedRomanizationLine: LyricLine? {
        guard let romaji, let romanizationWords else { return nil }
        return LyricLine(id: id, time: time, text: romaji, words: romanizationWords)
    }
}

struct ParsedLyrics: Hashable {
    var lines: [LyricLine] = []
    var isInstrumental = false
    var contributor: String?
    var translationContributor: String?
    var timeline: [TimedLyricLine]?
    /// Original-only haptic input also retains LRC rows missing from a partial YRC.
    var vocalTimingTimeline: [TimedLyricLine]?
    /// True only for a complete, actually source-timed original lyric body.
    /// Display estimates, translations and model sidecars never set this flag.
    var hasCompleteAuthoredWordTiming = false

    var synchronizedLines: [TimedLyricLine] {
        timeline ?? lines.map { line in
            TimedLyricLine(id: "mhe:\(line.id)", time: line.time,
                timingKind: line.words == nil ? .lineSynchronized : .precise,
                text: line.text, syllables: (line.words ?? []).map {
                    LyricSyllable(text: $0.text, startTime: $0.start, endTime: $0.end, uniformLinear: $0.uniformLinear)
                })
        }
    }

    var isEmpty: Bool { lines.isEmpty }

    /// The playback timeline handles lyric lookup, including overlapping vocals.
    func activeIndex(at time: TimeInterval) -> Int? {
        guard time.isFinite else { return nil }
        let native = synchronizedLines
        let position = LyricPlaybackTimeline.position(at: time, in: native)
        return native.firstIndex { $0.id == position.highlightedLyricID }
    }
}

// The timed lyric parser handles parsing and annotation alignment.
// This adapter retains the inherited API response and Japanese-reading models.
/// A precise line duration alone is not word timing. Inspect original source
/// syllables, and require coverage of every sung line (including LRC-only
/// rows that a partially supplied YRC payload would omit from the display).
enum MusicAuthoredLyricCoverage {
    private static func bodyKey(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }

    private static func lyricBody(_ raw: [TimedLyricLine], lrc: String, track: Track?) -> [TimedLyricLine] {
        let lines = LyricDuetParser.apply(lrc: lrc, to: raw)
        let credits = LyricsParser.creditIndices(lines.map { ($0.time, $0.text) })
        return lines.enumerated().compactMap { index, line in
            guard !credits.contains(index), !bodyKey(line.text).isEmpty,
                  !["纯音乐，请欣赏", "没有填词的纯音乐"].contains(where: line.text.contains),
                  !(index == 0 && track.map { LyricsParser.isTitleHeader(line.text, track: $0) } == true)
            else { return nil }
            return line
        }
    }

    /// The visual parser continues to prefer YRC. For vocal quotas only,
    /// retain genuinely missing original LRC rows, without duplicating a
    /// corresponding timed row or interpreting translated/romanized tracks.
    static func originalHapticTimeline(displayed: [TimedLyricLine], originalLRC: [TimedLyricLine],
                                       lrc: String, track: Track?) -> [TimedLyricLine] {
        let ordinary = lyricBody(originalLRC, lrc: lrc, track: track)
        guard !displayed.isEmpty, !ordinary.isEmpty else { return displayed.isEmpty ? ordinary : displayed }
        let byText = Dictionary(grouping: displayed, by: { bodyKey($0.text) })
        let starts = displayed.map(\.time).sorted()
        func hasNearbyStart(_ start: Double) -> Bool {
            var low=0, high=starts.count
            while low < high {
                let mid=(low+high)/2
                if starts[mid] < start - 0.20 { low=mid+1 } else { high=mid }
            }
            return low < starts.count && starts[low] <= start + 0.20
        }
        let extra = ordinary.filter { row in
            guard !hasNearbyStart(row.time) else { return false }
            return !(byText[bodyKey(row.text)]?.contains { abs($0.time - row.time) <= 1.0 } ?? false)
        }
        return (displayed + extra).sorted { $0.time < $1.time }
    }

    /// A provider may explicitly attach the closed Japanese consonant to the
    /// following voiced unit at the same time. This is not a missing word and
    /// does not create a separate acoustic anchor.
    static func isZeroDurationAttachment(_ text: String) -> Bool {
        let key = bodyKey(text)
        return key == "っ" || key == "ッ"
    }

    static func fullyTimed(_ line: TimedLyricLine, allowsSingleShortGroup: Bool = false) -> Bool {
        guard line.timingKind == .precise, line.time.isFinite, line.time >= 0,
              let duration = line.duration, duration.isFinite, duration > 0,
              (line.time + duration).isFinite, !line.syllables.isEmpty,
              !bodyKey(line.text).isEmpty,
              bodyKey(line.syllables.map(\.text).joined()) == bodyKey(line.text) else { return false }
        let sung = line.syllables.filter { !bodyKey($0.text).isEmpty }
        guard !sung.isEmpty else { return false }
        var lastStart = -Double.infinity
        var positiveSpans = 0
        for (index, word) in sung.enumerated() {
            guard word.sourceTimedStart, word.startTime.isFinite, word.endTime.isFinite,
                  word.startTime >= max(0, line.time - 0.12),
                  word.startTime > lastStart, word.endTime >= word.startTime,
                  word.endTime <= line.time + duration + 0.25 else { return false }
            if word.endTime == word.startTime {
                // Only an explicitly timed closed consonant sharing the
                // following positive span is an admissible zero-length unit.
                // Arbitrary missing timestamps, reversed times and duplicate
                // independent sung anchors still invalidate coverage.
                guard isZeroDurationAttachment(word.text), index + 1 < sung.count,
                      sung[index + 1].sourceTimedStart,
                      sung[index + 1].startTime == word.startTime,
                      sung[index + 1].endTime > sung[index + 1].startTime else { return false }
                continue
            }
            lastStart = word.startTime
            positiveSpans += 1
        }
        guard positiveSpans > 0 else { return false }
        // Recognize an explicitly timed short phrase in an otherwise
        // demonstrably word-timed source. A collection of single whole-line
        // spans must not be mistaken for genuine multi-unit timing.
        if positiveSpans == 1 {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = line.text
            let maxWords = allowsSingleShortGroup && bodyKey(line.text).count <= 20 ? 3 : 1
            var count = 0
            tokenizer.enumerateTokens(in: line.text.startIndex..<line.text.endIndex) { range, _ in
                if !bodyKey(String(line.text[range])).isEmpty { count += 1 }
                return count <= maxWords
            }
            guard count <= maxWords else { return false }
        }
        return true
    }

    static func complete(response: LyricResponse, track: Track? = nil) -> Bool {
        guard !MusicInstrumentalHapticPolicy.isInstrumental(title: track?.name ?? "",
                    hasLyricsInstrumentalMarker: response.pureMusic == true) else { return false }
        let lrc = LyricsParser.removingCredits(fromLRC: response.lrc?.lyric ?? "")
        let yrc = (response.yrc?.lyric ?? "").components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }.joined(separator: "\n")
        return complete(lrc: lrc, yrc: yrc, yrcLines: TimedLyricParser.parseYRC(yrc),
                        lrcLines: TimedLyricParser.parseLRC(lrc), track: track)
    }

    /// Playback passes the already parsed original tracks and filtered body;
    /// no second source parse or translated/romanized text processing.
    static func complete(lrc: String, yrc: String, yrcLines: [TimedLyricLine],
                         lrcLines: [TimedLyricLine], track: Track?,
                         displayedOriginal: [TimedLyricLine]? = nil) -> Bool {
        let sourceLines = yrcLines.isEmpty ? lrcLines : yrcLines
        let markers = ["纯音乐，请欣赏", "没有填词的纯音乐"]
        guard !MusicInstrumentalHapticPolicy.isInstrumental(title: track?.name ?? ""),
              !(sourceLines.count <= 10 && sourceLines.contains { line in markers.contains(where: line.text.contains) })
        else { return false }
        let original = displayedOriginal.map { $0.filter { !bodyKey($0.text).isEmpty } } ?? lyricBody(sourceLines, lrc: lrc, track: track)
        let hasIndependentWordSpans = original.contains { line in
            line.syllables.filter { unit in unit.sourceTimedStart && unit.endTime > unit.startTime &&
                !bodyKey(unit.text).isEmpty }.count > 1 && fullyTimed(line)
        }
        guard !original.isEmpty, original.allSatisfy({
            fullyTimed($0, allowsSingleShortGroup: hasIndependentWordSpans)
        }) else { return false }
        let precise = yrcLines.isEmpty ? [] : original
        let ordinary = yrcLines.isEmpty ? [] : lyricBody(lrcLines, lrc: lrc, track: track)
        // If an explicit word-timing track exists, every normal LRC row must
        // have a corresponding original timed row, not just a translation.
        // Use a one-use match for repeated chorus lines; minor provider offsets
        // are accepted only inside a tight, text-equal time window.
        if !precise.isEmpty {
            var consumed = Set<Int>()
            let candidates = Dictionary(grouping: precise.indices, by: { bodyKey(precise[$0].text) })
            for line in ordinary {
                let key = bodyKey(line.text)
                guard let match = candidates[key]?.filter({ !consumed.contains($0) &&
                    abs(precise[$0].time - line.time) <= 1.0
                }).min(by: { abs(precise[$0].time - line.time) < abs(precise[$1].time - line.time) })
                else { return false }
                consumed.insert(match)
            }
            // A parser can drop untimed text before the first YRC word marker.
            // Do not label such an original payload as fully synchronized.
            let prefixPattern = #"^\s*\[[^\]]+\]([^\(]*)\(\d+,\d+"#
            for raw in yrc.components(separatedBy: .newlines) {
                guard let match = raw.range(of: prefixPattern, options: .regularExpression),
                      let bracket = raw[match].firstIndex(of: "]"),
                      let marker = raw[match].lastIndex(of: "("), bracket < marker
                else { continue }
                if !bodyKey(String(raw[raw.index(after: bracket)..<marker])).isEmpty { return false }
            }
        }
        return true
    }
}

enum LyricsParser {
    static func parseLRC(_ source: String) -> [(time: TimeInterval, text: String)] {
        TimedLyricParser.parseLRC(source).map { ($0.time, $0.text) }
    }

    static func parseYRC(_ source: String) -> [LyricLine] {
        TimedLyricParser.parseYRC(source).enumerated().map { index, line in
            adapt(line, id: index, wordTiming: true)
        }
    }

    private static func adapt(_ line: TimedLyricLine, id: Int, wordTiming: Bool) -> LyricLine {
        LyricLine(id: id, time: line.time, text: line.text,
            translation: line.translation, romaji: line.romanization,
            words: wordTiming && !line.syllables.isEmpty ? line.syllables.map {
                LyricWord(text: $0.text, start: $0.startTime, duration: $0.endTime - $0.startTime)
            } : nil,
            romanizationWords: validatedRomanizationWords(line))
    }

    private static func validatedRomanizationWords(_ line: TimedLyricLine) -> [LyricWord]? {
        let syllables = line.romanizationSyllables
        guard let romanization = line.romanization, !syllables.isEmpty,
              syllables.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == romanization else {
            return nil
        }
        var previousStart = line.time - 0.011
        let upperBound = line.duration.map { line.time + $0 + 0.25 }
        for syllable in syllables {
            guard !syllable.text.isEmpty, syllable.startTime.isFinite, syllable.endTime.isFinite,
                  syllable.startTime >= previousStart, syllable.endTime > syllable.startTime,
                  upperBound.map({ syllable.endTime <= $0 }) ?? true else { return nil }
            previousStart = syllable.startTime
        }
        return syllables.map { LyricWord(text: $0.text, start: $0.startTime, duration: $0.endTime - $0.startTime) }
    }

    /// Credit and notice lines ("作词：X", "Producer: Y", "Lyrics by Z",
    /// copyright notices) are not sung, so only the lyric body is shown.
    /// A colon line counts only when its label names a credit role: duet
    /// labels such as "男：" or "合：" are sung parts and stay.
    static func isCredit(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if creditNotices.contains(where: line.contains) { return true }
        if line.range(of: #"^(lyrics?|music|words|composed|written|arranged|produced|mixed|mastered|recorded)\s+by\s+\S"#,
                      options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let body = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return !body.isEmpty && isCreditRole(String(line[..<colon]))
    }

    /// Also consulted by the duet parser, so a credit label is never mistaken
    /// for a singer and stripped off, which would leave the bare name behind.
    static func isCreditRole(_ label: String) -> Bool {
        let head = label.lowercased().filter { !$0.isWhitespace }
        guard !head.isEmpty, head.count <= 24 else { return false }
        return exactCreditRoles.contains(head) || creditRoles.contains { head.contains($0) }
    }

    private static let creditNotices = ["未经许可", "未经授权", "未经著作权人", "著作权", "版权所有"]
    private static let exactCreditRoles: Set<String> = ["词", "曲", "鼓", "op", "sp"]
    private static let creditRoles = [
        "作词", "作曲", "填词", "词曲", "编曲", "编配", "编写", "制作", "监制", "出品", "混音", "缩混",
        "母带", "录音", "吉他", "贝斯", "键盘", "弦乐", "钢琴", "演奏", "发行", "宣传", "策划", "统筹",
        "经纪", "文案", "助理", "厂牌", "设计", "版权", "企划", "出版", "工程", "演唱", "歌手", "原唱",
        "配唱", "作者", "lyric", "compos", "writer", "arrang", "produc", "mix", "master", "record",
        "engineer", "publish", "label", "guitar", "bass", "drum", "keyboard", "piano", "string", "vocal", "artist",
    ]

    /// QQ Music and Kugou open with a "歌名 - 歌手" line. Only an opening line
    /// made of the track's own title and primary artist, joined by a dash,
    /// counts, so a sung line that merely mentions the title stays.
    static func isTitleHeader(_ text: String, track: Track) -> Bool {
        guard text.contains(where: { "-—–－".contains($0) }) else { return false }
        let key = LyricsMatching.normalized(text)
        let title = LyricsMatching.normalized(track.name)
        let artists = track.artists.map { LyricsMatching.normalized($0.name) }.filter { !$0.isEmpty }
        guard !title.isEmpty, let primary = artists.first,
              key.count <= title.count + artists.reduce(0, { $0 + $1.count }) + 12 else { return false }
        return (key.hasPrefix(title) && key.dropFirst(title.count).contains(primary))
            || (key.hasPrefix(primary) && key.hasSuffix(title))
    }

    /// Indices of credit lines. Besides lines `isCredit` recognises, a credit
    /// block also carries roles no keyword list can cover ("音乐总监：X",
    /// "爱尔兰风笛 : Y"). Providers write such a block as "label：name" lines a
    /// few seconds apart (Netease 1 s; QQ Music under 3 s, even in QRC), so
    /// every colon line chained to a recognised credit within that gap goes.
    /// Sung lines sit further apart, and duet labels (男, 女, 合…) stay.
    static func creditIndices(_ lines: [(time: TimeInterval, text: String)]) -> Set<Int> {
        let maximumGap: TimeInterval = 5
        func isLabelled(_ text: String) -> Bool {
            guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
            let label = text[..<colon].trimmingCharacters(in: .whitespaces)
            let body = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty, (2...24).contains(label.count) || isCreditRole(label) else { return false }
            return !["男", "女", "合", "众", "男声", "女声", "合唱", "全体"].contains(label)
        }
        var drop = Set(lines.indices.filter { isCredit(lines[$0].text) })
        for seed in drop.sorted() {
            for step in [-1, 1] {
                var previous = seed, next = seed + step
                while lines.indices.contains(next), abs(lines[next].time - lines[previous].time) <= maximumGap,
                      drop.contains(next) || isLabelled(lines[next].text) {
                    drop.insert(next)
                    previous = next
                    next += step
                }
            }
        }
        return drop
    }

    /// Credits leave the raw LRC before the duet parser runs; otherwise it
    /// reads an unknown role as a singer and leaves the bare name behind.
    static func removingCredits(fromLRC source: String) -> String {
        let lines = source.components(separatedBy: .newlines)
        let timed = lines.indices.compactMap { index -> (index: Int, time: TimeInterval, text: String)? in
            let line = lines[index]
            guard let stamp = line.range(of: #"^\s*\[\d+:\d+(\.\d+)?\]"#, options: .regularExpression) else { return nil }
            let parts = line[stamp].trimmingCharacters(in: CharacterSet(charactersIn: " []")).split(separator: ":")
            let text = line.replacingOccurrences(of: #"^(\s*\[[^\]]*\])+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]), !text.isEmpty else { return nil }
            return (index, minutes * 60 + seconds, text)
        }
        let drop = Set(creditIndices(timed.map { ($0.time, $0.text) }).map { timed[$0].index })
        return lines.indices.filter { !drop.contains($0) }.map { lines[$0] }.joined(separator: "\n")
    }

    static func parse(_ response: LyricResponse, track: Track? = nil) -> ParsedLyrics {
        let lrc = removingCredits(fromLRC: response.lrc?.lyric ?? "")
        // Netease writes only credit lines as JSON inside YRC.
        let yrc = (response.yrc?.lyric ?? "").components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }.joined(separator: "\n")
        var originalYRC: [TimedLyricLine] = []
        var originalLRC: [TimedLyricLine] = []
        var native = TimedLyricParser.parse(
            yrc: yrc, lrc: lrc,
            translatedYRC: response.ytlrc?.lyric ?? "",
            translatedLRC: response.tlyric?.lyric ?? "",
            romanizedYRC: response.yromalrc?.lyric ?? "",
            romanizedLRC: response.romalrc?.lyric ?? "",
            inspectOriginals: { originalYRC = $0; originalLRC = $1 })
        var result = ParsedLyrics()
        result.isInstrumental = response.pureMusic == true
        result.contributor = response.lyricUser?.nickname
        result.translationContributor = response.transUser?.nickname
        // Preserve the provider's instrumental designation, which is outside
        // synchronization and is used by track matching and the empty state.
        let markers = ["纯音乐，请欣赏", "没有填词的纯音乐"]
        if native.count <= 10, native.contains(where: { line in markers.contains(where: line.text.contains) }) {
            result.isInstrumental = true
            native.removeAll { line in markers.contains(where: line.text.contains)
                || line.text.range(of: #"^作(词|曲)\s*[:：]"#, options: .regularExpression) != nil }
        }
        let credits = creditIndices(native.map { ($0.time, $0.text) })
        native = native.indices.filter { !credits.contains($0) }.map { native[$0] }
        if let track, let first = native.first, isTitleHeader(first.text, track: track) {
            native.removeFirst()
        }
        result.timeline = native
        result.vocalTimingTimeline = result.isInstrumental ? [] :
            (originalYRC.isEmpty ? native : MusicAuthoredLyricCoverage.originalHapticTimeline(
                displayed: native, originalLRC: originalLRC, lrc: lrc, track: track))
        result.hasCompleteAuthoredWordTiming = !result.isInstrumental && MusicAuthoredLyricCoverage.complete(
            lrc: lrc, yrc: yrc, yrcLines: originalYRC, lrcLines: originalLRC, track: track, displayedOriginal: native)
        let timedTranslation = TimedLyricParser.parseYRC(response.ytlrc?.lyric ?? "")
        let canEstimateLines = !MusicInstrumentalHapticPolicy.isInstrumental(title: track?.name ?? "",
                                                                            hasLyricsInstrumentalMarker: result.isInstrumental)
        result.lines = native.enumerated().map { index, input in
            var line = adapt(input, id: index, wordTiming: true)
            if let translation = input.translation, !timedTranslation.isEmpty {
                line.providerTranslationWords = LyricTranslationPhrasing.authored(translation, lineTime: input.time,
                                                                                  duration: input.duration, candidates: timedTranslation)
            }
            line.updateSecondaryLyricPhrasing()
            if canEstimateLines, line.words?.isEmpty != false,
               input.timingKind == .lineSynchronized,
               let fallback = LyricTranslationPhrasing.lineProgression(line.text, start: line.time, duration: input.duration) {
                line.words = fallback
                line.wordsAreLineEstimate = true
                line.updateSecondaryLyricPhrasing()
            }
            return line
        }
        if RomajiTranscriber.isJapanese(result.lines.map(\.text)) {
            for index in result.lines.indices {
                if result.lines[index].romaji == nil {
                    result.lines[index].romaji = RomajiTranscriber.transcribe(result.lines[index].text)
                }
                result.lines[index].furigana = Furigana.segments(for: result.lines[index].text)
                result.lines[index].updateSecondaryLyricPhrasing()
            }
        }
        return result
    }
}

/// Presentation only. Source text, seek indices and karaoke word timings are unchanged.
enum LyricsLanguageMode: String, CaseIterable, Sendable {
    case chinese, foreign, bilingual, romanization
}

struct LyricsLanguageDisplayPlan: Equatable, Sendable {
    enum Source: Equatable, Sendable { case original, translation, romanization }
    struct Row: Equatable, Sendable {
        var chinese: Source?
        var foreign: Source?
        var hasRomanization: Bool
        func primary(_ mode: LyricsLanguageMode) -> Source? {
            switch mode {
            case .chinese: chinese
            case .foreign: foreign
            case .bilingual: foreign ?? chinese
            case .romanization: hasRomanization ? .romanization : nil
            }
        }
        func secondary(_ mode: LyricsLanguageMode) -> Source? {
            mode == .bilingual && foreign != nil ? chinese : nil
        }
    }

    let rows: [Row]
    let modes: [LyricsLanguageMode]

    init(lines: [LyricLine]) {
        let originalContext = Self.hint(lines.lazy.map(\.text))
        let translatedContext = Self.hint(lines.lazy.compactMap(\.translation))
        rows = lines.map { line in
            let main = Self.isChinese(line.text, hint: originalContext)
            let translation = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
            let translated = translation.flatMap { Self.isChinese($0, hint: translatedContext) }
            return Row(chinese: main == true ? .original : translated == true ? .translation : nil,
                       foreign: main == false ? .original : translated == false ? .translation : nil,
                       hasRomanization: line.romaji?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        }
        let hasChinese = rows.contains { $0.chinese != nil }
        let hasForeign = rows.contains { $0.foreign != nil }
        let languageModes: [LyricsLanguageMode] = hasChinese && hasForeign ? [.chinese, .foreign, .bilingual]
            : hasChinese ? [.chinese] : hasForeign ? [.foreign] : []
        modes = languageModes + (rows.contains(where: { $0.hasRomanization }) ? [.romanization] : [])
    }

    func effective(_ preferred: LyricsLanguageMode) -> LyricsLanguageMode {
        modes.contains(preferred) ? preferred : (modes.first ?? preferred)
    }

    func next(after current: LyricsLanguageMode) -> LyricsLanguageMode {
        guard !modes.isEmpty else { return current }
        return modes[((modes.firstIndex(of: current) ?? 0) + 1) % modes.count]
    }

    private enum ScriptHint { case chinese, japanese, korean, unknown }
    private static func script(_ text: String) -> (han: Int, other: Int, kana: Int, hangul: Int) {
        var counts = (han: 0, other: 0, kana: 0, hangul: 0)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2FA1F, 0x30000...0x323AF: counts.han += 1
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: counts.kana += 1
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: counts.hangul += 1
            default:
                if CharacterSet.letters.contains(scalar) { counts.other += 1 }
            }
        }
        return counts
    }

    private static func hint<S: Sequence>(_ lines: S) -> ScriptHint where S.Element == String {
        let sample = String(lines.prefix(80).joined(separator: "\n").prefix(1600))
        let c = script(sample)
        guard c.han > 0 else { return .unknown }
        let detector = NLLanguageRecognizer()
        detector.processString(sample)
        switch detector.dominantLanguage {
        case .japanese: return .japanese
        case .korean: return .korean
        case .simplifiedChinese, .traditionalChinese: return .chinese
        default:
            if c.kana > 0 { return .japanese }
            if c.hangul > 0 { return .korean }
            return .unknown
        }
    }

    private static func isChinese(_ text: String, hint: ScriptHint) -> Bool? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let c = script(text)
        if c.kana > 0 || c.hangul > 0 || c.han == 0 { return false }
        if hint == .japanese || hint == .korean { return false }
        if hint == .chinese { return true }
        // An all-Han line with unknown stream context usually belongs to the
        // Chinese track. Latin-led mixed lines remain foreign.
        return c.han * 2 >= c.other
    }
}
