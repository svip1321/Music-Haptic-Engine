import Foundation

/// Bounded out-of-dictionary sung syllables, not a general English G2P.
/// Only a repeated, fully segmentable open syllable sequence may use this
/// route. Normal dictionary words always retain their English pronunciation.
enum MusicRomanVocalization {
    struct Unit: Equatable {
        var text:String
        let phones:[String]
        let language:String
        let joinsPriorDisplayWord:Bool
        let generated:Bool
    }
    private static let tokens=try! NSRegularExpression(pattern:"['’]?[A-Za-z]+(?:['’][A-Za-z]+)*")
    private static let onsets=["ch","sh","ts","th","b","d","f","g","h","j","k","l","m","n","p","r","s","t","v","w","y","z",""]
    private static let vowels=Set("aeiou")
    static func syllables(_ spelling:String)->[String]? {
        let letters=spelling.lowercased()
        guard !letters.isEmpty,letters.count<=120,letters.allSatisfy({$0.isASCII && $0.isLetter}) else{return nil}
        var rest=letters[...],result:[String]=[]
        while !rest.isEmpty {
            guard let onset=onsets.first(where:{o in rest.hasPrefix(o) && rest.dropFirst(o.count).first.map(vowels.contains)==true}) else{return nil}
            let size=onset.count+1
            result.append(String(rest.prefix(size)));rest=rest.dropFirst(size)
            guard result.count<=45 else{return nil}
        }
        return result
    }
    static func permits(_ syllables:[String],occurrences:Int)->Bool {
        guard !syllables.isEmpty else{return false}
        // Require repeated acoustic-like spelling, not a plausible name
        // or an arbitrary unknown Latin word.
        return (syllables.count>=3 && Set(syllables).count<syllables.count) ||
               (occurrences>=2 && syllables.count==1)
    }
    static func phones(_ syllable:String,language:String)->[String]? {
        guard let vowel=syllable.last,vowels.contains(vowel) else{return nil}
        let c=String(syllable.dropLast()),v=String(vowel)
        switch language {
        case "zh":
            return MusicMandarinPronunciation.romanVocalizationPhones(syllable)
        case "ko":
            let initial=["":11,"g":0,"k":15,"n":2,"d":3,"t":16,"r":5,"l":5,"m":6,"b":7,"p":17,"s":9,"j":12,"ch":14,"h":18]
            let medial=["a":0,"e":5,"i":20,"o":8,"u":13]
            guard let i=initial[c],let m=medial[v],let scalar=Unicode.Scalar(0xAC00+i*588+m*28) else{return nil}
            return MusicKoreanPronunciation.units(String(scalar))?.first?.phones
        case "ja":
            let rows=["":"あえいおう","k":"かけきこく","g":"がげぎごぐ","s":"させしそす","z":"ざぜじぞず","t":"たててとと","d":"だででどど","n":"なねにのぬ","h":"はへひほふ","b":"ばべびぼぶ","p":"ぱぺぴぽぷ","m":"まめみもむ","r":"られりろる","l":"られりろる"]
            let special=["ti":"てぃ","tu":"とぅ","di":"でぃ","du":"どぅ","fa":"ふぁ","fi":"ふぃ","fu":"ふ","fe":"ふぇ","fo":"ふぉ","shi":"し","chi":"ち","tsu":"つ","ja":"じゃ","ju":"じゅ","jo":"じょ","ya":"や","yu":"ゆ","yo":"よ","wa":"わ"]
            let kana:String
            if let match=special[syllable] {kana=match}
            else if let row=rows[c],let idx=Array("aeiou").firstIndex(of:vowel) {kana=String(Array(row)[idx])}
            else{return nil}
            return MusicJapanesePronunciation.units(kana)?.flatMap(\.phones)
        case "en":
            let initial=["":"", "b":"b","d":"d","f":"f","g":"g","h":"hh","j":"jh","k":"k","l":"l","m":"m","n":"n","p":"p","r":"r","s":"s","t":"t","v":"v","w":"w","y":"y","z":"z","ch":"ch","sh":"sh","th":"th","ts":"t"]
            let medial=["a":"aa","e":"eh","i":"iy","o":"ow","u":"uw"]
            guard let i=initial[c],let m=medial[v] else{return nil}
            return i.isEmpty ? [m]:[i,m]
        default:return nil
        }
    }

    static func units(_ text:String,primary:String,english:[String:[String]],vocabulary:(String,[String])->Bool,allowTypoRepair:Bool=false)->[Unit]? {
        guard !text.isEmpty,text.count<=280 else{return nil}
        let matches=tokens.matches(in:text,range:NSRange(text.startIndex..<text.endIndex,in:text))
        let spans=matches.compactMap{Range($0.range,in:text)}
        guard spans.count==matches.count,!spans.isEmpty else{return nil}
        let spellings=spans.map{String(text[$0]).lowercased()}
        let counts=Dictionary(grouping:spellings,by:{$0}).mapValues(\.count)
        var cursor=text.startIndex,prefix="",result:[Unit]=[]
        func attach(_ gap:Substring)->Bool {
            guard gap.unicodeScalars.allSatisfy({CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.punctuationCharacters.contains($0)}) else{return false}
            if result.isEmpty {prefix+=gap}else{result[result.count-1].text+=gap};return true
        }
        for span in spans {
            guard attach(text[cursor..<span.lowerBound]) else{return nil}
            let word=String(text[span])
            if let normal=MusicEnglishPronunciation.units(word,dictionary:english) {
                for unit in normal {
                    result.append(.init(text:prefix+unit.text,phones:unit.phones,language:"en",joinsPriorDisplayWord:unit.joinsPriorDisplayWord,generated:false))
                    prefix=""
                }
            } else if let pieces=syllables(word),permits(pieces,occurrences:counts[word.lowercased()] ?? 0) {
                let prepared=pieces.compactMap{phones($0,language:primary)}
                guard prepared.count==pieces.count,prepared.allSatisfy({!$0.isEmpty && $0.count<=12 && vocabulary(primary,$0)}) else{return nil}
                var remaining=word[...]
                for (i,part) in pieces.enumerated() {
                    let original=String(remaining.prefix(part.count));remaining=remaining.dropFirst(part.count)
                    result.append(.init(text:prefix+original,phones:prepared[i],language:primary,joinsPriorDisplayWord:i>0,generated:true))
                    prefix=""
                }
            } else if allowTypoRepair,let repaired=MusicEnglishPronunciation.units(word,dictionary:english,allowTypoRepair:true),
                      repaired.allSatisfy({vocabulary("en",$0.phones)}) {
                for unit in repaired {
                    result.append(.init(text:prefix+unit.text,phones:unit.phones,language:"en",joinsPriorDisplayWord:unit.joinsPriorDisplayWord,generated:true))
                    prefix=""
                }
            } else {return nil}
            guard result.count<=90 else{return nil}
            cursor=span.upperBound
        }
        guard attach(text[cursor...]),result.contains(where:{$0.generated}),result.map(\.text).joined()==text,
              result.reduce(0,{$0+$1.phones.count})<=240 else{return nil}
        return result
    }
}
