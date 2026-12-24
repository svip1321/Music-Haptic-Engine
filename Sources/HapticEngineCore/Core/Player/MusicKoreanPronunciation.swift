import Foundation

/// Hangul syllables to the Korean SOFA v0.0.1 Beta (Kor-SVS DiffSinger) phones.
/// Display text is never transliterated or rewritten. Mixed scripts fall back.
enum MusicKoreanPronunciation {
    struct Unit: Equatable, Sendable {
        var text: String
        let phones: [String]
    }

    private struct Syllable {
        var text: String
        var onset: Int
        let vowel: Int
        var coda: Int
        var connectedToNext = false
    }

    // Unicode's Hangul compose order. A syllable-initial ㅇ has no sound.
    private static let onsets = ["g","kk","n","d","tt","r","m","b","pp","s","ss","","j","jj","ch","k","t","p","h"]
    private static let vowels = [
        ["a"],["e"],["y","a"],["y","e"],["eo"],["e"],["y","eo"],["y","e"],
        ["o"],["w","a"],["w","e"],["w","e"],["y","o"],["u"],["w","eo"],
        ["w","e"],["w","i"],["y","u"],["eu"],["eu","i"],["i"]
    ]
    // A cluster is (initial surviving batchim, second consonant entering the
    // next syllable when ㅇ follows). ㅇ never moves into an onset.
    private static let liaison: [Int:(Int,Int)] = [
        1:(0,0), 2:(0,1), 3:(1,10), 4:(0,2), 5:(4,12), 6:(0,2),
        7:(0,3), 8:(0,5), 9:(8,0), 10:(8,6), 11:(8,7), 12:(8,10),
        13:(8,16), 14:(8,17), 15:(0,5), 16:(0,6), 17:(0,7), 18:(17,10),
        19:(0,9), 20:(0,10), 22:(0,12), 23:(0,14), 24:(0,15),
        25:(0,16), 26:(0,17)
    ]
    // Normalized codas: 0, ㄱ, ㄴ, ㄷ, ㄹ, ㅁ, ㅂ, ㅇ.
    private static let neutral = [
        0,1,1,1,4,4,4,7,8,1,16,8,8,8,17,8,16,17,17,7,7,21,7,7,1,7,17,7
    ]
    private static let codaPhones: [Int:String] = [1:"K",4:"N",7:"T",8:"L",16:"M",17:"P",21:"NG"]
    private static let tense = [0:1, 3:4, 7:8, 9:10, 12:13]
    private static let aspirated = [0:15, 3:16, 7:17, 12:14]
    private static let aspiratedAfterCoda = [1:15, 7:16, 17:17]
    // Conservative lexical exceptions for reduction of ㄼ/ㄺ in a closed syllable.
    private static let rieulBeforeK: Set<Character> = ["읽","맑","늙","묽","밝","굵","긁","얽"]

    static func units(_ text: String) -> [Unit]? {
        guard !text.isEmpty, text.count <= 180 else { return nil }
        var syllables: [Syllable] = []
        var prefix = ""
        var uninterrupted = false
        for ch in text {
            let normalized = String(ch).precomposedStringWithCanonicalMapping
            if normalized.unicodeScalars.count == 1, let scalar = normalized.unicodeScalars.first,
               (0xAC00...0xD7A3).contains(scalar.value) {
                let value = Int(scalar.value - 0xAC00)
                if uninterrupted, !syllables.isEmpty { syllables[syllables.count - 1].connectedToNext = true }
                syllables.append(.init(text: prefix + String(ch), onset: value / 588,
                                       vowel: (value / 28) % 21, coda: value % 28))
                prefix = ""
                uninterrupted = true
            } else if ch.unicodeScalars.allSatisfy({
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.punctuationCharacters.contains($0)
            }) {
                if syllables.isEmpty { prefix.append(ch) }
                else { syllables[syllables.count - 1].text.append(ch) }
                uninterrupted = false
            } else {
                return nil
            }
        }
        guard (1...90).contains(syllables.count) else { return nil }

        // Stable word boundaries: do not assume liaison across whitespace or a
        // punctuation mark. A sung phrase may intentionally separate words.
        var lateralOnsets = Set<Int>()
        for i in syllables.indices {
            var tail = syllables[i].coda
            guard tail != 0 else { continue }
            let connected = syllables[i].connectedToNext && i + 1 < syllables.count
            let lastCharacter = syllables[i].text.first
            guard connected else {
                syllables[i].coda = tail == 11 && lastCharacter == "밟" ? 17 : neutral[tail]
                continue
            }
            var lead = syllables[i + 1].onset
            let vowel = syllables[i + 1].vowel
            if lead == 11 {
                if tail == 27 { tail = 0 }
                else if let (kept, moved) = liaison[tail] {
                    // ㄷ/ㅌ followed by 이: 굳이→구지, 같이→가치.
                    lead = vowel == 20 && moved == 3 ? 12 : (vowel == 20 && moved == 16 ? 14 : moved)
                    tail = kept
                }
            } else {
                if tail == 27 || tail == 6 || tail == 15 {
                    if let changed = aspirated[lead] {
                        lead = changed
                        tail = tail == 6 ? 4 : (tail == 15 ? 8 : 0)
                    } else if lead == 9 {
                        lead = 10
                        tail = tail == 6 ? 4 : (tail == 15 ? 8 : 0)
                    }
                }
                if lead == 18 {
                    if tail == 9 || tail == 14 || tail == 11 {
                        lead = tail == 9 ? 15 : 17
                        tail = 8
                    } else if let changed = aspiratedAfterCoda[neutral[tail]] {
                        lead = neutral[tail] == 7 && vowel == 20 ? 14 : changed
                        tail = 0
                    }
                }
                if tail == 9, lead == 0, let lastCharacter, rieulBeforeK.contains(lastCharacter) {
                    tail = 8
                    lead = 1
                } else if tail == 11, lastCharacter == "밟" { tail = 17 }
                else { tail = neutral[tail] }

                if lead == 2 || lead == 6 || lead == 5 {
                    if lead == 5 && (tail == 4 || tail == 8) {
                        tail = 8
                        lateralOnsets.insert(i + 1)
                    } else if lead == 2 && tail == 8 {
                        lead = 5
                        lateralOnsets.insert(i + 1)
                    } else {
                        if tail == 1 { tail = 21 }
                        if tail == 7 { tail = 4 }
                        if tail == 17 { tail = 16 }
                        if lead == 5, tail == 16 || tail == 21 { lead = 2 }
                    }
                } else if tail == 1 || tail == 7 || tail == 17 {
                    lead = tense[lead] ?? lead
                }
            }
            syllables[i].coda = tail
            syllables[i + 1].onset = lead
        }
        return syllables.enumerated().map { i, syllable in
            let onset = lateralOnsets.contains(i) ? "l" : onsets[syllable.onset]
            var phones = vowels[syllable.vowel]
            if !onset.isEmpty { phones.insert(onset, at: 0) }
            if let coda = codaPhones[syllable.coda] { phones.append(coda) }
            return Unit(text: syllable.text, phones: phones)
        }
    }
}

