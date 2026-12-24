import Foundation

/// The exact tgm_en_v100 companion lexicon: stressless ARPAbet.
/// Unknown/mixed-language lyrics deliberately keep their original timing.
enum MusicEnglishPronunciation {
    struct Unit: Equatable, Sendable {
        var text: String
        let phones: [String]
        let joinsPriorDisplayWord: Bool
    }

    static let filename = "SOFA-en-dictionary.txt"
    static let expectedBytes = 3_377_531
    static let expectedSHA = "1b2a52ac559169196cb7cdfd3edcfe3947d37ec6a28a6ec281abac838331439c"

    /// Caller verifies the exact file once per alignment job off the main actor.
    /// Primary pronunciations win; alternatives are not guessed.
    static func parseDictionary(_ source: String) -> [String: [String]] {
        var result: [String: [String]] = [:]
        result.reserveCapacity(125_000)
        for line in source.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", maxSplits: 1)
            guard fields.count == 2, !fields[0].hasSuffix(")"),
                  fields[0].count <= 128 else { continue }
            let key = String(fields[0])
            guard result[key] == nil else { continue }
            let phones = fields[1].split(whereSeparator: \.isWhitespace).map(String.init)
            guard (1...48).contains(phones.count), phones.allSatisfy({ vocabulary.contains($0) }) else { continue }
            result[key] = phones
        }
        return result
    }

    private static let vowels: Set<String> =
        ["aa", "ae", "ah", "ao", "aw", "ay", "eh", "er", "ey", "ih", "iy", "ow", "oy", "uh", "uw"]

    private static let vocabulary = vowels.union(
        ["b", "ch", "d", "dh", "dr", "dx", "f", "g", "hh", "jh", "k", "l", "m", "n",
         "ng", "p", "r", "s", "sh", "t", "th", "tr", "v", "w", "y", "z", "zh"])

    private static let complexOnsets: Set<String> = Set([
        "p l", "p r", "p y", "b l", "b r", "b y", "t r", "t w", "t y",
        "d r", "d w", "d y", "k l", "k r", "k w", "k y", "g l", "g r", "g w",
        "f l", "f r", "f y", "v y", "th r", "th w", "sh r", "sh w", "s l",
        "s m", "s n", "s p", "s t", "s k", "s w", "s f", "s y", "h y", "hh y",
        "m y", "n y", "l y", "ch r", "s p l", "s p r", "s p y", "s t r",
        "s t y", "s k l", "s k r", "s k w", "s k y", "s tr"
    ])

    private static let words = try! NSRegularExpression(
        pattern: #"['’]?[A-Za-z]+(?:['’][A-Za-z]+)*"#)

    static func units(_ text: String, dictionary: [String: [String]],allowTypoRepair:Bool=false) -> [Unit]? {
        guard !text.isEmpty, text.count <= 280 else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var result: [Unit] = []
        var prefix = ""
        var cursor = text.startIndex
        func attach(_ gap: Substring) -> Bool {
            guard gap.unicodeScalars.allSatisfy({
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.punctuationCharacters.contains($0)
            }) else { return false }
            if result.isEmpty { prefix += gap }
            else { result[result.count - 1].text += gap }
            return true
        }

        for match in words.matches(in: text, range: range) {
            guard let span = Range(match.range, in: text), attach(text[cursor..<span.lowerBound]) else { return nil }
            let word = String(text[span])
            let normalized = word.lowercased().replacingOccurrences(of: "’", with: "'")
            var key = normalized
            if dictionary[key] == nil, key.hasPrefix("'") {
                // Curly opening quotes may have been matched as a contraction.
                key.removeFirst()
            }
            guard let phones = dictionary[key] ?? (allowTypoRepair ? correctedPhones(key,dictionary:dictionary):nil), let parts = syllables(phones),
                  let spelling = splitSpelling(word, count: parts.count),
                  result.count + parts.count <= 90 else { return nil }
            for index in parts.indices {
                result.append(Unit(text: prefix + spelling[index], phones: parts[index],
                                   joinsPriorDisplayWord: index > 0))
                prefix = ""
            }
            cursor = span.upperBound
        }
        guard !result.isEmpty, attach(text[cursor...]), result.map(\.text).joined() == text else { return nil }
        return result
    }

    /// Only one bounded edit and a unique pronunciation from the verified
    /// dictionary. Never guess among competing spoken forms.
    static func correctedPhones(_ key:String,dictionary:[String:[String]])->[String]? {
        if let exact=dictionary[key] {return exact}
        let chars=Array(key)
        guard (4...32).contains(chars.count),chars.allSatisfy({$0.isASCII && ($0.isLetter || $0=="'")}) else{return nil}
        var candidates=Set<String>()
        let alphabet=Array("abcdefghijklmnopqrstuvwxyz'")
        for i in chars.indices {
            var deleted=chars;deleted.remove(at:i);candidates.insert(String(deleted))
            if i+1<chars.count {var swapped=chars;swapped.swapAt(i,i+1);candidates.insert(String(swapped))}
            for c in alphabet where c != chars[i] {var changed=chars;changed[i]=c;candidates.insert(String(changed))}
        }
        for i in 0...chars.count {for c in alphabet {var inserted=chars;inserted.insert(c,at:i);candidates.insert(String(inserted))}}
        let pronunciations=Set(candidates.compactMap{dictionary[$0]}.filter{syllables($0) != nil})
        return pronunciations.count==1 ? pronunciations.first:nil
    }

    private static func syllables(_ phones: [String]) -> [[String]]? {
        guard (1...48).contains(phones.count), phones.allSatisfy({ vocabulary.contains($0) }) else { return nil }
        let nuclei = phones.indices.filter { vowels.contains(phones[$0]) }
        guard !nuclei.isEmpty else { return nil }
        var boundaries = [0]
        for (left, right) in zip(nuclei, nuclei.dropFirst()) {
            let cluster = phones[(left + 1)..<right]
            var onset = 0
            // Postvocalic ng normally closes a syllable; don't invent an /ŋ/
            // initial merely because a vowel follows in "singing."
            if let last = cluster.last, last != "ng" { onset = 1 }
            if cluster.count >= 2 {
                for length in stride(from: min(3, cluster.count), through: 2, by: -1) {
                    if complexOnsets.contains(cluster.suffix(length).joined(separator: " ")) {
                        onset = length
                        break
                    }
                }
            }
            boundaries.append(right - onset)
        }
        boundaries.append(phones.count)
        return zip(boundaries, boundaries.dropFirst()).map { Array(phones[$0..<$1]) }
    }

    /// Spelling is independent of timing: the phonemes own the syllable
    /// boundary. This merely partitions unchanged graphemes for the sidecar.
    /// Consumers can merge sibling units into a whole displayed word.
    private static func splitSpelling(_ word: String, count: Int) -> [String]? {
        let letters = Array(word)
        if count == 1 { return [word] }
        guard (2...letters.count).contains(count) else { return nil }
        let heads = letters.indices.filter { index in
            let isVowel = "aeiouy".contains(letters[index].lowercased())
            return isVowel && (index == 0 || !"aeiouy".contains(letters[index - 1].lowercased()))
        }
        var cuts = [0]
        for part in 1..<count {
            let cut: Int
            if heads.count == count {
                let right = heads[part], previous = heads[part - 1]
                cut = right > previous + 1 && letters[right - 1] != "'" && letters[right - 1] != "’"
                    ? right - 1 : right
            } else {
                cut = part * letters.count / count
            }
            cuts.append(min(letters.count - (count - part), max(cuts.last! + 1, cut)))
        }
        cuts.append(letters.count)
        return zip(cuts, cuts.dropFirst()).map { String(letters[$0..<$1]) }
    }
}
