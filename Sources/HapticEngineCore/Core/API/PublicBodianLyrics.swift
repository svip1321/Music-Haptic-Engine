// Bodian public lyric and search metadata protocol retained from bodian-music-api 0.1.2
// (Mintcolour, AGPL-3.0, extracted from chthollyphile/folia-major). See ThirdPartyNotices.
import Foundation
import CoreFoundation

enum PublicBodianLyrics {
    struct Hit {
        let id: String
        let title: String
        let artists: [String]
        let album: String
        let duration: Double
        let cover: String?
    }
    enum Failure: Error { case invalidResponse }
    private static let deviceID = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        return URLSession(configuration: cfg)
    }()
    static func search(_ keyword: String) async throws -> [Hit] {
        guard !keyword.isEmpty, keyword.count <= 500 else { return [] }
        let response = try await read("/api/search/music/list", params: [("keyword",keyword),("correct","1"),("pn","0"),("rn","15")])
        let data = response["data"] as? [String:Any]
        let rows = data?["resultList"] as? [[String:Any]] ?? []
        return rows.compactMap { row in
            let id = string(row["id"])
            guard !id.isEmpty, id.count <= 20, id.allSatisfy({$0.isASCII && $0.isNumber}), id.first != "0" else { return nil }
            let title = string(row["songName"]).isEmpty ? string(row["name"]) : string(row["songName"])
            let artists = (row["artists"] as? [[String:Any]] ?? [["name":row["artist"] as Any]]).map { string($0["name"]) }.filter { !$0.isEmpty }
            var cover = string(row["albumPic"])
            if cover.hasPrefix("http://"), cover.firstMatch(of: #/^http:\/\/[\w-]+\.kuwo\.cn\//#) != nil {
                cover = "https://" + cover.dropFirst("http://".count)
            }
            let url = URL(string:cover)
            return Hit(id:id,title:title,artists:artists,album:string(row["album"]),duration:Double(string(row["duration"])) ?? 0,
                       cover:url?.scheme == "https" && url?.user == nil && url?.password == nil ? cover : nil)
        }
    }
    static func lyric(musicID: String) async throws -> LyricResponse {
        guard !musicID.isEmpty, musicID.count <= 20, musicID.allSatisfy({$0.isASCII && $0.isNumber}) else { throw Failure.invalidResponse }
        let query = "type=lyric&req=2&lrcx=1&rid=\(musicID)&songname=&artist=&corp=kuwo&fromchannel=bodian"
        let json = try await read("/mobi.s", params: [("f","bodian"),("q",Data(query.utf8).base64EncodedString())])
        guard let content = (json["data"] as? [String:Any])?["content"] as? String else { throw Failure.invalidResponse }
        let text = Data(base64Encoded:content).map { String(decoding:$0,as:UTF8.self) } ?? ""
        return lyricResponse(text)
    }
    private static func read(_ path:String,params:[(String,String)]) async throws -> [String:Any] {
        let origin:String
        switch path { case "/api/search/music/list": origin="https://bd-api.kuwo.cn"; case "/mobi.s": origin="https://mlyric.kuwo.cn"; default:throw Failure.invalidResponse }
        guard let url=URL(string:origin+path+"?"+formEncode(params+[("uid","-1"),("token","")])) else { throw Failure.invalidResponse }
        var request=URLRequest(url:url,timeoutInterval:15)
        request.httpShouldHandleCookies=false
        for (key,value) in headers(deviceID:deviceID) { request.setValue(value,forHTTPHeaderField:key) }
        let (data,response)=try await session.data(for:request)
        try Task.checkCancellation()
        guard let http=response as? HTTPURLResponse,(200..<300).contains(http.statusCode),
              let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              (object["code"] as? NSNumber)?.intValue == 200 else { throw Failure.invalidResponse }
        return object
    }
    private static func string(_ value:Any?) -> String {
        if let text=value as? String { return text }
        if let number=value as? NSNumber { return number.stringValue }
        return ""
    }
    static func formEncode(_ items: [(String, String)]) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "*-._")
        func encode(_ value: String) -> String {
            value.split(separator: " ", omittingEmptySubsequences: false)
                .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
                .joined(separator: "+")
        }
        return items.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    static func headers(deviceID: String) -> [String: String] {
        ["User-Agent": "Dart/3.3 (dart:io)", "plat": "win", "channel": "W1", "ver": "1.1.7",
         "svrver": "13", "api-ver": "application/json", "brand": "Windows", "net": "wifi",
         "devid": deviceID, "qimei36": deviceID, "Content-Type": "application/json"]
    }

    static func decodeWordTiming(_ a: Int, _ b: Int, factors: Int) -> (start: Int, duration: Int)? {
        let startFactor = factors / 10, durationFactor = factors % 10
        guard startFactor != 0, durationFactor != 0 else { return nil }
        return (abs((a + b) / (2 * startFactor)), abs((a - b) / (2 * durationFactor)))
    }

    static func lyricResponse(_ content: String) -> LyricResponse {
        let factors = content.firstMatch(of: #/\[kuwo:([0-7]+)\]/#).flatMap { Int($0.output.1, radix: 8) } ?? 11
        var lrc: [String] = [], translation: [String] = [], yrc: [String] = []
        var seenTimes = Set<Int>()
        var wordTiming = true
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let head = line.firstMatch(of: #/^\[(\d+):(\d+(?:\.\d+)?)\]/#),
                  let minutes = Int(head.output.1), let seconds = Double(head.output.2) else { continue }
            let start = minutes * 60_000 + Int((seconds * 1000).rounded())
            let body = String(line[head.range.upperBound...])
            let words = body.matches(of: #/<(-?\d+),(-?\d+)>([^<]*)/#)
            let plain = words.isEmpty ? body : words.map { String($0.output.3) }.joined()
            let stamp = String(line[head.range])
            // A repeated timestamp carries that line's translation.
            if !seenTimes.insert(start).inserted {
                if !plain.trimmingCharacters(in: .whitespaces).isEmpty { translation.append(stamp + plain) }
                continue
            }
            lrc.append(stamp + plain)
            guard wordTiming, !words.isEmpty else { if words.isEmpty && !plain.isEmpty { wordTiming = false }; continue }
            var timed: [String] = []
            var end = start
            for word in words {
                guard let a = Int(word.output.1), let b = Int(word.output.2),
                      let timing = decodeWordTiming(a, b, factors: factors) else { wordTiming = false; break }
                timed.append("(\(start + timing.start),\(timing.duration),0)\(word.output.3)")
                end = max(end, start + timing.start + timing.duration)
            }
            if wordTiming, !timed.isEmpty { yrc.append("[\(start),\(end - start)]\(timed.joined())") }
        }
        let text = lrc.joined(separator: "\n")
        let empty = LyricsParser.parseLRC(text).allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        return LyricResponse(lrc: .init(lyric: text), tlyric: translation.isEmpty ? nil : .init(lyric: translation.joined(separator: "\n")),
                             romalrc: nil, yrc: wordTiming && !yrc.isEmpty ? .init(lyric: yrc.joined(separator: "\n")) : nil,
                             ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil, nolyric: empty, uncollected: nil)
    }

}
