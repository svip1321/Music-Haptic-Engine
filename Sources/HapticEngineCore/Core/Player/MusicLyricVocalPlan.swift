import Foundation

/// A text-derived ceiling on discrete vocal haptics. It never creates or
/// edits the displayed lyric timeline, and never claims a model alignment.
/// The isolated stem supplies observable onsets; text supplies only how many
/// pronounced units are expected within each original lyric row.
enum MusicLyricVocalPlan {
    struct Row: Equatable, Sendable {
        let start: Double
        let end: Double
        let quota: Int
        // Genuine timed groups may contain more than one pronunciation.
        // This only opens acoustically verified interior positions, not
        // arbitrary subdivisions of a sustained single vowel.
        var interiorFallbackRanges: [Range<Double>] = []

        func allowsInteriorFallback(at media: Double) -> Bool {
            interiorFallbackRanges.contains { $0.contains(media) }
        }
    }

    private static let maximumQuota = 256
    private static let maximumRows = 16_384
    private static let sourceDeduplication: Double = 0.018
    private static let generatedSpacing: Double = 0.052
    private static let latinWords = try! NSRegularExpression(pattern: #"\p{Latin}+(?:['’]\p{Latin}+)*"#)

    static func rows(lines: [TimedLyricLine], duration: Double,
                     dictionary: [String: [String]] = [:],
                     allowOriginalGroups: Bool = true) -> [Row] {
        guard duration.isFinite, duration > 0, duration <= 7200 else { return [] }
        let sorted = lines.prefix(maximumRows).filter {
            $0.time.isFinite && $0.time >= 0 && $0.time < duration
        }.sorted { $0.time < $1.time }
        let primary = MusicSongModelAligner.language(for: sorted.prefix(300).enumerated().map { i, line in
            .init(id: i, startMs: 0, text: line.text)
        })
        // Simultaneous primary rows share one acoustic interval. Identical
        // duplicate rows do not count the same text twice.
        var groups: [(start: Double, endHint: Double?, precise: Bool, quota: Int, seen: Set<String>, original: TimedLyricLine?)] = []
        for line in sorted {
            if Task.isCancelled { return [] }
            let text = removingRole(line.text)
            let count = pronunciationQuota(text, primary: primary, dictionary: dictionary)
            let validEnd = line.duration.flatMap { d -> Double? in
                guard d.isFinite, d > 0, (line.time + d).isFinite else { return nil }
                return min(duration, line.time + d)
            }
            let precise = line.timingKind == .precise && validEnd != nil
            if !groups.isEmpty, abs(groups[groups.count-1].start-line.time) < 0.000_001 {
                let i = groups.count-1
                if count > 0, groups[i].seen.insert(text).inserted {
                    groups[i].quota = min(maximumQuota, groups[i].quota + count)
                }
                if let validEnd { groups[i].endHint = max(groups[i].endHint ?? validEnd, validEnd) }
                groups[i].precise = groups[i].precise && precise
                // Do not split simultaneous duet/duplicated source rows.
                groups[i].original = nil
            } else {
                groups.append((line.time, validEnd, precise, count, count > 0 ? [text] : [], line))
            }
        }
        let planned: [[Row]] = groups.enumerated().compactMap { index, group in
            guard group.quota > 0 else { return nil }
            let nextStart = index + 1 < groups.count ? groups[index+1].start : duration
            // An LRC line starts at its authored timestamp and owns the
            // interval to the next line. Its final-row duration is only a
            // search boundary, never evidence for a fabricated vibration.
            let upper = group.precise || index == groups.count-1
                ? min(nextStart, group.endHint ?? nextStart) : nextStart
            guard upper.isFinite, upper > group.start else { return nil }
            let whole = Row(start: group.start, end: upper, quota: group.quota)
            guard allowOriginalGroups, let line = group.original,
                  MusicAuthoredLyricCoverage.fullyTimed(line, allowsSingleShortGroup: true) else { return [whole] }
            let words = line.syllables.filter { unit in
                unit.sourceTimedStart && unit.endTime > unit.startTime &&
                unit.text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
            }
            let segmentRows: [Row] = words.enumerated().compactMap { i, word in
                let start = max(group.start, word.startTime)
                let next = i + 1 < words.count ? words[i + 1].startTime : upper
                let end = min(upper, next, word.endTime)
                let quota = pronunciationQuota(word.text, primary: primary, dictionary: dictionary)
                guard start < end, quota > 0 else { return nil }
                return .init(start: start, end: end, quota: quota,
                             interiorFallbackRanges: quota > 1 ? [start..<end] : [])
            }
            let interior = segmentRows.flatMap(\.interiorFallbackRanges)
            // In Japanese, adjacent written glyphs sometimes represent a
            // single mora, and a kanji reading depends on its neighbors. Do
            // not switch from the whole-phrase pronunciation count unless
            // the independently counted groups agree with that count.
            if segmentRows.count == words.count, !interior.isEmpty,
               segmentRows.reduce(0, { $0 + $1.quota }) == group.quota {
                return segmentRows
            }
            var unsplit = whole
            unsplit.interiorFallbackRanges = interior
            return [unsplit]
        }
        let expanded = planned.flatMap { $0 }
        if expanded.count <= maximumRows { return expanded }
        // Do not drop the end of an unusually long lyric due to expansion.
        return groups.enumerated().compactMap { index, group in
            guard group.quota > 0 else { return nil }
            let next = index + 1 < groups.count ? groups[index+1].start : duration
            let end = group.precise || index == groups.count-1 ? min(next, group.endHint ?? next) : next
            guard end > group.start else { return nil }
            return Row(start: group.start, end: end, quota: group.quota)
        }
    }

    private static func removingRole(_ text: String) -> String {
        let normalized = text.precomposedStringWithCompatibilityMapping
        let body = normalized.replacingOccurrences(
            of: #"^\s*(?:男声|女声|合唱|全体|男|女|合|众|male|female|duet)\s*[:：]"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cross-script quota: Chinese and Korean graphemes, Japanese phonetic
    /// mora from the same pronunciation utility as SOFA, and English syllables
    /// from the optional verified lexicon. Unknown English words get a bounded
    /// vowel-nucleus estimate rather than one pulse for every letter.
    private static func pronunciationQuota(_ text: String, primary: MusicSOFALanguage,
                                           dictionary: [String: [String]]) -> Int {
        guard !text.isEmpty, text.count <= 1024, !LyricsParser.isCredit(text) else { return 0 }
        let numberCount = text.filter { $0.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) } }.count
        let spans = MusicSongModelAligner.languageSpans(text, primary: primary)
        var count = numberCount
        for span in spans {
            switch span.language {
            case .zh:
                count += span.text.filter { script($0) == .han }.count
            case .ko:
                count += span.text.filter { script($0) == .hangul }.count
            case .ja:
                // Digits and other scripts are counted separately. Keep
                // original delimiters for explicit reading/ruby recognition.
                let japanese = String(span.text.filter {
                    script($0) == .han || script($0) == .kana || $0.isWhitespace || $0.isPunctuation
                })
                if let units = MusicJapanesePronunciation.units(japanese), !units.isEmpty {
                    count += units.reduce(0) { $0 + $1.moraStartPhoneOffsets.count }
                } else {
                    count += fallbackJapanese(japanese)
                }
            case .en:
                let range = NSRange(span.text.startIndex..<span.text.endIndex, in: span.text)
                for match in latinWords.matches(in: span.text, range: range) {
                    guard let r = Range(match.range, in: span.text) else { continue }
                    let word = String(span.text[r]).folding(options: [.diacriticInsensitive], locale: nil)
                    if let units = MusicEnglishPronunciation.units(word, dictionary: dictionary), !units.isEmpty {
                        count += units.count
                    } else { count += fallbackEnglish(word) }
                }
            }
        }
        // A string wholly written in accented Latin or another alphabetical
        // script may produce no SOFA spans. Retain a conservative word quota.
        if spans.isEmpty {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let latin = latinWords.matches(in: text, range: range)
            if !latin.isEmpty {
                count += latin.compactMap { Range($0.range, in: text).map { fallbackEnglish(String(text[$0])) } }.reduce(0,+)
            } else {
                count += text.split(whereSeparator: { !$0.isLetter }).count
            }
        }
        return min(maximumQuota, max(0, count))
    }

    private enum Script: Equatable { case han, kana, hangul, other }
    private static func script(_ character: Character) -> Script {
        for scalar in String(character).precomposedStringWithCompatibilityMapping.unicodeScalars {
            switch scalar.value {
            case 0x3041...0x30FF, 0xFF66...0xFF9F: return .kana
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3131...0x318E: return .hangul
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return .han
            default: continue
            }
        }
        return .other
    }

    private static func fallbackJapanese(_ text: String) -> Int {
        var count = 0
        var priorKana = false
        let combined = Set<Character>("ゃゅょぁぃぅぇぉゎャュョァィゥェォヮ")
        for ch in text {
            switch script(ch) {
            case .han: count += 1; priorKana = false
            case .kana:
                // A contracted kana or prolonged/closed sound does not
                // independently assert a voiced onset in this fallback.
                if ch == "ー" || ch == "っ" || ch == "ッ" {
                    priorKana = false
                    continue
                }
                if !(priorKana && combined.contains(ch)) { count += 1 }
                priorKana = true
            default: priorKana = false
            }
        }
        return count
    }

    private static func fallbackEnglish(_ text: String) -> Int {
        let letters = Array(text.folding(options:[.diacriticInsensitive],locale:nil)
            .lowercased().filter { $0.isLetter })
        guard !letters.isEmpty else { return 0 }
        let vowel = Set<Character>("aeiouy")
        var groups = 0
        for i in letters.indices {
            guard vowel.contains(letters[i]), !(i == 0 && letters[i] == "y") else { continue }
            if i == 0 || !vowel.contains(letters[i-1]) || (i == 1 && letters[0] == "y") { groups += 1 }
        }
        // A terminal silent e is usually not a second syllable, except
        // consonant-le as in "little". Dictionary proof wins if available.
        if letters.count > 2, groups > 1, letters.last == "e" {
            let consonantLE = letters[letters.count-2] == "l" && !vowel.contains(letters[letters.count-3])
            if !consonantLE { groups -= 1 }
        }
        if letters.count > 3, groups > 1, letters.suffix(2).elementsEqual("ed"),
           !Set<Character>("dt").contains(letters[letters.count-3]),
           !vowel.contains(letters[letters.count-3]) { groups -= 1 }
        return max(1, groups)
    }

    private struct Candidate {
        let time: Double
        let confidence: Double
    }

    /// Preserve genuine source/model anchors first, one haptic mark per
    /// pronounced unit. When a valid isolated stem exists, even trusted
    /// timings need nearby vocal activity rather than forcing a silent row.
    /// Missing units are filled only from recorded acoustic observations.
    static func constrain(rows: [Row], trusted: [MusicLyricHapticMark],
                          analysis: MusicIsolatedVocalAnalysis?) -> [MusicLyricHapticMark] {
        let validRows = rows.prefix(maximumRows).filter {
            $0.start.isFinite && $0.end.isFinite && $0.start >= 0 &&
                $0.end > $0.start && $0.end <= 7200 && $0.quota > 0
        }.sorted { $0.start < $1.start }
        guard !validRows.isEmpty else { return [] }
        let audio = analysis.flatMap { a -> MusicIsolatedVocalAnalysis? in
            guard a.interval.isFinite, (0.001...0.2).contains(a.interval),
                  a.duration.isFinite, a.duration > 0, a.duration <= 7200, !a.features.isEmpty
            else { return nil }
            return a
        }
        // A trusted anchor carries its real recording time; authoredStart
        // lets a modest retiming still belong to the original source row.
        var buckets = [[MusicLyricHapticMark]](repeating: [], count: validRows.count)
        for mark in trusted where mark.start.isFinite && mark.start >= 0 {
            let reference = mark.authoredStart.isFinite ? mark.authoredStart : mark.start
            if let i = rowIndex(at: reference, rows: validRows) ?? rowIndex(at: mark.start, rows: validRows) {
                guard mark.start >= validRows[i].start-0.35, mark.start < validRows[i].end+0.15 else { continue }
                buckets[i].append(mark)
            }
        }
        let points = audio.map { source in
            source.points.filter { $0.time.isFinite && $0.time >= 0 && $0.time <= source.duration }
                .sorted { $0.time < $1.time }
        } ?? []
        var result: [MusicLyricHapticMark] = []
        for (index,row) in validRows.enumerated() {
            if Task.isCancelled { return [] }
            let quota = min(maximumQuota, row.quota)
            // Model proof outranks a nearby provider/calibration duplicate.
            let preferred = buckets[index].sorted {
                if $0.primaryAnchor != $1.primaryAnchor { return $0.primaryAnchor }
                if $0.modelAligned != $1.modelAligned { return $0.modelAligned }
                return $0.start < $1.start
            }
            var accepted: [MusicLyricHapticMark] = []
            for mark in preferred {
                guard accepted.count < quota else { break }
                guard !accepted.contains(where: { abs($0.start-mark.start)<sourceDeduplication }),
                      !resultNear(mark.start, previous:result),
                      audio.map({ hasActivity(near: mark.start, in:$0) }) ?? true else { continue }
                // Keep the trusted anchor and existing accent if present;
                // interior pitch/articulation points cannot create extras.
                let end = min(row.end, mark.end.isFinite ? mark.end : row.end)
                let gain = mark.articulationGains[mark.start].flatMap {
                    $0.isFinite && $0 > 0 ? [mark.start:$0] : nil
                } ?? [:]
                accepted.append(.init(start:mark.start,end:max(mark.start+0.001,end),
                    authoredStart:min(row.end.nextDown,max(row.start,mark.authoredStart.isFinite ? mark.authoredStart : mark.start)),
                    articulationGains:gain,modelAligned:mark.modelAligned,primaryAnchor:mark.primaryAnchor))
            }
            let missing = quota-accepted.count
            if missing > 0, let audio {
                let anchors = accepted.map(\.start)
                let candidates = observations(row:row,audio:audio,points:points).filter { candidate in
                    !anchors.contains(where: { abs($0-candidate.time)<generatedSpacing }) &&
                    !resultNear(candidate.time,previous:result,spacing:generatedSpacing)
                }
                for candidate in choose(candidates, count:missing) {
                    accepted.append(.init(start:candidate.time,end:min(row.end,candidate.time+0.09),modelAligned:false))
                }
            }
            accepted.sort { $0.start<$1.start }
            result.append(contentsOf:accepted)
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func rowIndex(at t: Double, rows: [Row]) -> Int? {
        guard t.isFinite else { return nil }
        var low=0, high=rows.count
        while low<high {
            let mid=(low+high)/2
            if rows[mid].start<=t {low=mid+1} else {high=mid}
        }
        let previous=low-1
        if previous>=0, t<rows[previous].end { return previous }
        if low<rows.count, rows[low].start-t<=0.35 { return low }
        if previous>=0, t-rows[previous].end<=0.15 { return previous }
        return nil
    }

    private static func resultNear(_ time:Double, previous:[MusicLyricHapticMark],
                                   spacing: Double=sourceDeduplication) -> Bool {
        // Rows are chronological and nonoverlapping in rows(lines:duration:).
        // Only the bounded boundary tail can intersect the current row.
        for mark in previous.reversed() {
            if time-mark.start>=spacing {break}
            if abs(time-mark.start)<spacing {return true}
        }
        return false
    }

    private static func active(_ f: MusicIsolatedVocalAnalysis.Feature) -> Bool {
        f.level.isFinite && f.melody.isFinite && f.level > 0.0032 && f.melody > 0.0017
    }
    private static func voiced(_ f: MusicIsolatedVocalAnalysis.Feature) -> Bool {
        guard active(f), let pitch=f.pitch else {return false}
        return pitch.isFinite && (65...1000).contains(pitch)
    }

    private static func hasActivity(near time:Double,in audio:MusicIsolatedVocalAnalysis)->Bool {
        guard time>=0, time<=audio.duration+0.075 else {return false}
        let a=max(0,Int(max(0,time-0.045)/audio.interval))
        let b=min(audio.features.count-1,Int(max(0,time+0.075)/audio.interval))
        guard a<=b else{return false}
        return audio.features[a...b].contains(where:active)
    }

    /// A local attack requires a new envelope/voicing observation, not just
    /// a different pitch during a sustained vowel. The lookahead is used only
    /// for voiced confirmation, never to invent a timestamp.
    private static func evidence(index i:Int,audio:MusicIsolatedVocalAnalysis)->Double? {
        let frames=audio.features
        guard frames.indices.contains(i) else{return nil}
        let current=frames[i], before=i>0 ? frames[i-1]:.silent
        guard active(current) else{return nil}
        let lookahead=max(1,Int((0.055/audio.interval).rounded()))
        let future=min(frames.count-1,i+lookahead)
        guard frames[i...future].contains(where:voiced) else{return nil}
        let levelBefore=before.level.isFinite ? max(0,before.level):0
        let leadBefore=before.melody.isFinite ? max(0,before.melody):0
        let levelRise=current.level-levelBefore, leadRise=current.melody-leadBefore
        let fromRest = !active(before)
        let energyRise=levelRise>max(0.0028,levelBefore*0.24)
        let melodyRise=leadRise>max(0.0019,leadBefore*0.28)
        // A consonant may interrupt voicing while carrying energy. Require
        // the accompanying change, not a pitch-only discontinuity.
        let restart = !voiced(before) && voiced(current) &&
            (levelRise>0.0014 || leadRise>0.0012)
        guard fromRest || energyRise || melodyRise || restart else{return nil}
        let score=Double(max(0,levelRise)/max(0.008,current.level)
                        + max(0,leadRise)/max(0.004,current.melody))
        return min(3,max(0.1,score)) + (fromRest ? 2 : (restart ? 0.6 : 0))
    }

    private static func observations(row:Row,audio:MusicIsolatedVocalAnalysis,
                                     points:[MusicIsolatedVocalAnalysis.Point])->[Candidate] {
        let first=max(0,Int((row.start/audio.interval).rounded(.up)))
        let last=min(audio.features.count-1,Int((min(audio.duration,row.end)/audio.interval).rounded(.down)))
        guard first<=last else{return []}
        var candidates:[Candidate]=[]
        for i in first...last {
            let time=Double(i)*audio.interval
            if time>=row.start && time<row.end,let score=evidence(index:i,audio:audio) {
                candidates.append(.init(time:time,confidence:score))
            }
            if i%1024==0,Task.isCancelled{return []}
        }
        // The detector can include pitch contour changes; accept only an
        // observed onset corroborated by local stem evidence. Retain the
        // detector's precise recording time when it proves the same attack.
        var low=0,high=points.count
        while low<high {
            let mid=(low+high)/2
            if points[mid].time<row.start {low=mid+1}else{high=mid}
        }
        var index=low
        while index<points.count, points[index].time<row.end {
            let point=points[index]
            if point.time<=audio.duration,point.strength.isFinite,point.strength>0 {
                let center=Int(point.time/audio.interval)
                let radius=max(1,Int((0.043/audio.interval).rounded(.up)))
                let a=max(0,center-radius),b=min(audio.features.count-1,center+radius)
                if a<=b,let score=(a...b).compactMap({evidence(index:$0,audio:audio)}).max() {
                    candidates.append(.init(time:point.time,confidence:score+0.75))
                }
            }
            index+=1
        }
        // Suppress duplicate feature/detector views of the same onset while
        // preserving neighboring fast, independently observed syllables.
        let sorted=candidates.sorted {$0.time==$1.time ? $0.confidence>$1.confidence:$0.time<$1.time}
        var unique:[Candidate]=[]
        for candidate in sorted {
            if let last=unique.last,candidate.time-last.time<0.020 {
                if candidate.confidence>last.confidence {unique[unique.count-1]=candidate}
            }else{unique.append(candidate)}
        }
        return unique
    }

    /// Weighted interval selection. Choose the maximum possible number of
    /// separated observed onsets up to quota, then prefer acoustic confidence.
    /// Bounded DP prevents greedy selection of one loud event from blocking
    /// two nearby genuine syllables and avoids unbounded pathological rows.
    private static func choose(_ observations:[Candidate],count:Int)->[Candidate] {
        guard count>0,!observations.isEmpty else{return []}
        let limit=max(256,min(2048,count*16))
        var candidates=observations
        if candidates.count>limit {
            candidates=Array(candidates.sorted {$0.confidence>$1.confidence}.prefix(limit))
        }
        candidates.sort {$0.time<$1.time}
        let n=candidates.count, q=min(count,n)
        var predecessor=[Int](repeating:0,count:n)
        var p=0
        for i in 0..<n {
            while p<i, candidates[p].time<=candidates[i].time-generatedSpacing {p+=1}
            predecessor[i]=p
        }
        let width=n+1
        var best=[Double](repeating:-.infinity,count:(q+1)*width)
        var taken=[Bool](repeating:false,count:(q+1)*width)
        for j in 0...n {best[j]=0}
        var completed=0
        for k in 1...q {
            for j in 1...n {
                let index=k*width+j
                let skip=best[index-1]
                let weight=best[(k-1)*width+predecessor[j-1]]+candidates[j-1].confidence
                if weight>skip {best[index]=weight;taken[index]=true}
                else{best[index]=skip}
            }
            if best[k*width+n].isFinite {completed=k}
            else{break}
            if Task.isCancelled{return []}
        }
        var k=completed,j=n
        var result:[Candidate]=[]
        while k>0,j>0 {
            if taken[k*width+j] {
                result.append(candidates[j-1]);j=predecessor[j-1];k-=1
            }else{j-=1}
        }
        return Array(result.reversed())
    }
}

