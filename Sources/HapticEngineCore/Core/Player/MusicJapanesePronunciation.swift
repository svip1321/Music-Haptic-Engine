import Foundation

/// Kana occurrences are grouped by mora; a kanji block keeps its display text
/// intact and exposes extra mora attacks separately. Phone labels match the
/// dictionary of the akm_ja_v0.0.1 SOFA checkpoint.
enum MusicJapanesePronunciation {
    struct Unit: Equatable, Sendable {
        var text: String
        var phones: [String]
        var moraStartPhoneOffsets: [Int]
    }

    static func units(_ text: String) -> [Unit]? {
        guard !text.isEmpty, text.count <= 180 else { return nil }
        let pieces = alignmentSegments(text)
        guard pieces.map(\.text).joined() == text else { return nil }
        var groups: [Unit] = []
        var prefix = ""
        var canExtend = false
        for piece in pieces {
            if let reading = piece.ruby {
                var spoken: [Unit] = []
                var unused = ""
                var extend = false
                guard Kana.isKanaOnly(reading),
                      appendKana(reading, to: &spoken, prefix: &unused, canExtend: &extend),
                      !spoken.isEmpty, unused.isEmpty else { return nil }
                var phones: [String] = []
                var onsets: [Int] = []
                for mora in spoken {
                    onsets.append(contentsOf: mora.moraStartPhoneOffsets.map { phones.count + $0 })
                    phones.append(contentsOf: mora.phones)
                }
                // r190 bounded inference accepts at most 12 model phones per visible group.
                guard (1...12).contains(phones.count) else { return nil }
                groups.append(.init(text: prefix + piece.text, phones: phones, moraStartPhoneOffsets: onsets))
                prefix = ""
                canExtend = extend
            } else {
                guard appendKana(piece.text, to: &groups, prefix: &prefix, canExtend: &canExtend) else { return nil }
            }
        }
        guard !groups.isEmpty, groups.count <= 90, prefix.isEmpty,
              groups.reduce(0, { $0 + $1.phones.count }) <= 240,
              groups.map(\.text).joined() == text else { return nil }
        return groups
    }

    private static let quoteMarks = Set<Character>("「」『』｢｣〝〞〟“”‘’«»＂＇")

    /// Keep delimiters outside the OS tokenizer. Only a tight, all-kana
    /// parenthesis that repeats the preceding kanji reading is silent;
    /// a different reading or a spaced backing vocal is not discarded.
    private static func alignmentSegments(_ text: String) -> [RubySegment] {
        let chars = Array(text)
        var pieces: [RubySegment] = []
        var pending = ""
        func flush() {
            guard !pending.isEmpty else { return }
            pieces += Furigana.segments(for: pending) ?? [RubySegment(pending)]
            pending = ""
        }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoteMarks.contains(c) {
                flush()
                pieces.append(RubySegment(String(c)))
            } else if let close: Character = c == "(" ? ")" : c == "（" ? "）" : nil,
                      i > 0, chars[i - 1].unicodeScalars.allSatisfy(Kana.isKanji),
                      let end = chars[(i + 1)...].firstIndex(of: close) {
                let reading = String(chars[(i + 1)..<end])
                if Kana.isKanaOnly(reading) {
                    // Tight kana reading before an immediate inflected
                    // kana suffix is explicit ruby. Keep both written forms
                    // but speak the reading once, even if the OS cannot
                    // read the isolated kanji yet.
                    let trailing=Array(pending.reversed().prefix{ch in ch.unicodeScalars.allSatisfy(Kana.isKanji)}.reversed())
                    let suffixIsKana=end+1<chars.count && Kana.isKanaOnly(String(chars[end+1]))
                    if !trailing.isEmpty,trailing.count<=4,(1...8).contains(reading.count),suffixIsKana {
                        pending.removeLast(trailing.count);flush()
                        pieces.append(RubySegment(String(trailing)+String(chars[i...end]),ruby:reading))
                        i=end+1
                        continue
                    }
                    flush()
                    if let previous = pieces.last, let ruby = previous.ruby,
                       Kana.toHiragana(ruby.precomposedStringWithCompatibilityMapping)
                         == Kana.toHiragana(reading.precomposedStringWithCompatibilityMapping) {
                        pieces[pieces.count - 1] = RubySegment(previous.text + String(chars[i...end]), ruby: ruby)
                        i = end + 1
                        continue
                    }
                }
                pending.append(c)
            } else {
                pending.append(c)
            }
            i += 1
        }
        flush()
        return pieces
    }

    /// Append original graphemes verbatim, but address the table with the
    /// normalized hiragana (including half-width katakana and combining marks).
    private static func appendKana(_ text: String, to groups: inout [Unit], prefix: inout String,
                                   canExtend: inout Bool) -> Bool {
        let input = Array(text)
        var index = 0
        while index < input.count {
            let current = input[index]
            let kana = normalized(current)
            if kana == "っ",!canExtend {
                // A quotation or lyric-space may precede a real geminate
                // onset. Attach closure to the following consonant mora
                // rather than deleting the word or failing the entire line.
                guard index+1<input.count else{return false}
                let following=normalized(input[index+1])
                var take=2;var next=table[following]
                if index+2<input.count,let joined=table[following+normalized(input[index+2])] {take=3;next=joined}
                guard let next,let onset=next.first,!["a","i","u","e","o","N","cl"].contains(onset),next.count>=2 else{return false}
                groups.append(.init(text:prefix+String(input[index..<(index+take)]),phones:["cl"]+next,moraStartPhoneOffsets:[0,1]))
                prefix="";canExtend=["a","i","u","e","o"].contains(next.last);index+=take;continue
            }
            if kana == "ー" || kana == "っ" {
                guard canExtend, !groups.isEmpty else { return false }
                let last = groups.count - 1
                groups[last].text.append(current)
                if kana == "っ" {
                    guard index + 1 < input.count, ["a","i","u","e","o"].contains(groups[last].phones.last),
                          groups[last].phones.count < 12 else { return false }
                    groups[last].phones.append("cl")
                    canExtend = false
                }
                index += 1
                continue
            }
            if quoteMarks.contains(current) || current.unicodeScalars.allSatisfy({
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.punctuationCharacters.contains($0)
            }) {
                if groups.isEmpty { prefix.append(current) }
                else { groups[groups.count - 1].text.append(current) }
                canExtend = false
                index += 1
                continue
            }

            var take = 1
            var phones = table[kana]
            if index + 1 < input.count,
               let joined = table[kana + normalized(input[index + 1])] {
                phones = joined
                take = 2
            }
            guard let phones else { return false }
            groups.append(.init(
                text: prefix + String(input[index..<(index + take)]),
                phones: phones, moraStartPhoneOffsets: [0]))
            prefix = ""
            canExtend = ["a","i","u","e","o"].contains(phones.last)
            index += take
        }
        return true
    }

    private static func normalized(_ ch: Character) -> String {
        Kana.toHiragana(String(ch).precomposedStringWithCompatibilityMapping)
    }

    private static let table: [String: [String]] = {
        var map: [String: [String]] = [:]
        let rows: [(String, [String])] = [
            ("あいうえお", ["a","i","u","e","o"]),
            ("かきくけこ", ["k a","k i","k u","k e","k o"]),
            ("がぎぐげご", ["g a","g i","g u","g e","g o"]),
            ("さしすせそ", ["s a","sh i","s u","s e","s o"]),
            ("ざじずぜぞ", ["z a","j i","z u","z e","z o"]),
            ("たちつてと", ["t a","ch i","ts u","t e","t o"]),
            ("だぢづでど", ["d a","j i","z u","d e","d o"]),
            ("なにぬねの", ["n a","n i","n u","n e","n o"]),
            ("はひふへほ", ["h a","h i","f u","h e","h o"]),
            ("ばびぶべぼ", ["b a","b i","b u","b e","b o"]),
            ("ぱぴぷぺぽ", ["p a","p i","p u","p e","p o"]),
            ("まみむめも", ["m a","m i","m u","m e","m o"]),
            ("やゆよ", ["y a","y u","y o"]),
            ("らりるれろ", ["r a","r i","r u","r e","r o"]),
            ("わをん", ["w a","o","N"])
        ]
        for (surface, readings) in rows {
            for (char, phone) in zip(surface, readings) {
                map[String(char)] = phone.split(separator: " ").map(String.init)
            }
        }
        let gloss: [(String, String)] = [
            ("き","ky"),("ぎ","gy"),("し","sh"),("じ","j"),("ち","ch"),("ぢ","j"),
            ("に","ny"),("ひ","hy"),("び","by"),("ぴ","py"),("み","my"),("り","ry")
        ]
        for (base, consonant) in gloss {
            for (small, vowel) in [("ゃ","a"),("ゅ","u"),("ょ","o")] {
                map[base+small] = [consonant, vowel]
            }
        }
        let commonLoans: [String: [String]] = [
            "しぇ":["sh","e"], "じぇ":["j","e"], "ちぇ":["ch","e"],
            "ふぁ":["f","a"], "ふぃ":["f","i"], "ふぇ":["f","e"], "ふぉ":["f","o"],
            "ふゅ":["fy","u"], "てぃ":["t","i"], "でぃ":["d","i"],
            "てゅ":["ty","u"], "でゅ":["dy","u"], "とぅ":["t","u"], "どぅ":["d","u"],
            "うぃ":["w","i"], "うぇ":["w","e"], "うぉ":["w","o"], "いぇ":["y","e"],
            "つぁ":["ts","a"], "つぃ":["ts","i"], "つぇ":["ts","e"], "つぉ":["ts","o"]
        ]
        map.merge(commonLoans, uniquingKeysWith: { current, _ in current })
        return map
    }()
}
