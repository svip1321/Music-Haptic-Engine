import Foundation

/// Pronunciation-only normalization. Every candidate preserves the number of
/// visible graphemes so model groups can be projected back to original text.
enum MusicPronunciationAdaptation {
    // Common Japanese modern forms of traditional kanji. This is a general
    // glyph table, never a song/word exception. Try only after original G2P.
    private static let modern:[Character:Character] = {
        let pairs="顏顔體体國国學学會会傳伝變変舊旧寫写實実讀読賣売買買圓円灣湾廣広當当對対應応氣気點点樂楽證証聲声續続畫画覺覚龜亀龜亀戀恋藝芸醫医歸帰關関觀観戰戦發発髮髪龍竜鹽塩澤沢滿満萬万乘乗處処禮礼禪禅臺台區区總総經経驗験號号號号靈霊齒歯戰戦產産歎嘆嚴厳觀観獨独獸獣壓圧燒焼鐵鉄鑛鉱鑑鑑鐵鉄鑄鋳鑛鉱斷断彈弾團団亂乱覽覧櫻桜專専藏蔵臟臓裝装將将奬奨盜盗壘塁壞壊繪絵繞繞續続維維罐缶罸罰縣県參参參参關関餘余黃黄黑黒麥麦錄録譯訳變変辯弁辨弁瓣弁靜静淨浄濟済齊斉齋斎劍剣劑剤濱浜殘残懷懐懼懼懲懲擴拡攝摂擔担據拠擇択擊撃擧挙挾挟攜携壯壮壹壱貳弐兒児榮栄營営營営榮栄勞労勵励勸勧勳勲厭厭歷歴曆暦壓圧歲歳歲歳寬寛慶慶壘塁覇覇隨随擲擲獵猟獻献犧犠獎奨獨独賴頼販販寶宝寳宝窗窓窗窓鋭鋭銳鋭鎭鎮錢銭鐘鐘鋪舗鐵鉄錄録錦錦鑛鉱鑄鋳關関閥閥險険隱隠隸隷隨随雙双雜雑靈霊顯顕頰頬頷頷頡頡頸頸驗験驛駅驅駆騷騒騰騰鬪闘鬥闘鷄鶏鳩鳩鴉鴉鵝鵝默黙黴黴齡齢齡齢齒歯齊斉齋斎聽聴聰聡聖聖職職聯聯豫予豐豊豐豊贊賛贈贈賤賎貳弐貴貴賓賓賣売讀読議議讓譲譽誉謠謡謹謹謙謙談談講講謝謝誕誕誓誓頼頼遞逓遙遥遜遜遺遺邊辺邉辺醫医醉酔釀醸醜醜釋釈釐厘鑑鑑針針釣釣鎖鎖鎧鎧關関閒間閑閑緣縁縱縦繩縄織織繼継繫繋絕絶緩緩總総纖繊纏纏纊絖綠緑絲糸紛紛紡紡紋紋級級紀紀納納糧糧粹粋穗穂穩穏稅税稻稲禍禍祕秘祿禄祈祈礙碍礦鉱礬礬礪砺碧碧硯硯硏研硫硫獄獄狀状狹狭獵猟爐炉燈灯燭燭爭争爲為爺爺牆牆牘牘牽牽犧犠濕湿濁濁瀧滝瀨瀬瀬瀬瀟瀟滯滞滅滅潛潜潔潔決決淺浅淸清淸清涼涼涇涇淵淵漲漲湧湧湯湯涌湧沸沸沒没沖沖湊湊淚涙涕涕湛湛涵涵沈沈櫃櫃欄欄欖欖欅欅樓楼槪概槇槙榿榿榮栄榎榎條条條条梟梟桟桟棧桟枩松枩松樣様標標權権機機橫横橫横檢検檜桧檔檔歐欧歡歓殼殻殿殿每毎毀毀毆殴殺殺氣気氷氷水水永永";
        var result:[Character:Character]=[:];let chars=Array(pairs)
        for i in stride(from:0,to:chars.count-1,by:2){if chars[i] != chars[i+1] && result[chars[i]]==nil {result[chars[i]]=chars[i+1]}}
        return result
    }()
    static func normalizedVariants(_ text:String,language:String)->[String] {
        var variants:[String]=[]
        func add(_ candidate:String?) {
            guard let candidate,candidate.count==text.count,candidate != text,!variants.contains(candidate) else{return}
            variants.append(candidate)
        }
        let width=String(text.map{ch in
            let converted=String(ch).precomposedStringWithCompatibilityMapping
            return converted.count==1 ? converted:String(ch)
        }.joined())
        add(width)
        switch language {
        case "ja":
            let traditional=width.applyingTransform(StringTransform("Hans-Hant"),reverse:false)
            // Try Japanese modern shapes first; traditional is useful for
            // rare readings accepted directly by the OS tokenizer.
            if let traditional {add(String(traditional.map{modern[$0] ?? $0}));add(traditional)}
            add(String(width.map{modern[$0] ?? $0}))
        case "zh":
            add(width.applyingTransform(StringTransform("Hant-Hans"),reverse:false))
            add(width.applyingTransform(StringTransform("Hans-Hant"),reverse:false))
        case "ko":
            add(width.precomposedStringWithCanonicalMapping)
        case "en":
            add(width.folding(options:[.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US")))
        default:break
        }
        return variants
    }
    static func originalPieces(_ original:String,normalizedParts:[String])->[String]? {
        guard normalizedParts.allSatisfy({!$0.isEmpty}),normalizedParts.reduce(0,{$0+$1.count})==original.count else{return nil}
        let chars=Array(original);var offset=0
        return normalizedParts.map {part in let end=offset+part.count;defer{offset=end};return String(chars[offset..<end])}
    }

    static func phraseFragments(_ text:String)->[String] {
        var result:[String]=[],pending="",afterGap=false
        for c in text {
            if c.isWhitespace {
                pending.append(c);afterGap=true
            } else {
                if afterGap,!pending.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {result.append(pending);pending=""}
                pending.append(c);afterGap=false
            }
        }
        if !pending.isEmpty {result.append(pending)}
        return result
    }
    static func hanOnly(_ text:String)->Bool {
        var seen=false
        for c in text {for scalar in c.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF,0x4E00...0x9FFF,0xF900...0xFAFF,0x20000...0x323AF:seen=true
            default:
                if !CharacterSet.whitespacesAndNewlines.contains(scalar) && !CharacterSet.punctuationCharacters.contains(scalar) {return false}
            }
        }}
        return seen
    }
    /// Reconstruct known groups with unknown fragments as pending only when
    /// their neighboring exact acoustic anchors create an actual interval.
    struct Gap:Equatable,Sendable {let at:Int;let text:String}
    static func gapBounds(at:Int,known:[(start:Int,end:Int)],previous:Int?,next:Int?)->(from:Int,through:Int)? {
        guard (0...known.count).contains(at),!known.isEmpty else{return nil}
        let from=at>0 ? known[at-1].end:previous
        let through=at<known.count ? known[at].start:next
        guard let from,let through,through>from,through-from<=6_000 else{return nil}
        return (from,through)
    }
}
