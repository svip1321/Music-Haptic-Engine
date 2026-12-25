// Adapted from the inherited NetEase catalog and lyric transport; preserve upstream notices.
import Foundation

enum PublicNeteaseLyrics {
    enum Failure: Error { case invalidResponse }
    private struct SearchResponse: Decodable {
        struct Result: Decodable { let songs: [Track]? }
        let result: Result?
    }
    private static let deviceID = String((UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").prefix(52))
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    static func searchPublicRecording(_ keyword: String, limit: Int = 20) async throws -> [Track] {
        let data = try await read("/cloudsearch/pc", ["s": keyword, "type": 1, "limit": limit, "offset": 0, "total": true])
        return try JSONDecoder().decode(SearchResponse.self, from: data).result?.songs ?? []
    }

    static func publicRecordingLyrics(catalogID: Int) async throws -> LyricResponse {
        guard catalogID > 0 else { throw Failure.invalidResponse }
        do {
            let data = try await read("/song/lyric/v1", ["id": catalogID, "cp": false, "tv": 0, "lv": 0, "rv": 0, "kv": 0, "yv": 0, "ytv": 0, "yrv": 0])
            return try JSONDecoder().decode(LyricResponse.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            let data = try await read("/song/lyric", ["id": catalogID, "tv": -1, "lv": -1, "rv": -1, "kv": -1, "_nmclfl": 1])
            return try JSONDecoder().decode(LyricResponse.self, from: data)
        }
    }

    private static func read(_ path: String, _ payload: [String: Any]) async throws -> Data {
        guard ["/cloudsearch/pc", "/song/lyric/v1", "/song/lyric"].contains(path),
              let url = URL(string: "https://interface.music.163.com/eapi" + path) else { throw Failure.invalidResponse }
        try Task.checkCancellation()
        let now = Date().timeIntervalSince1970
        let header: [String:String] = path == "/cloudsearch/pc"
            ? ["os":"pc", "appver":"3.1.17.204416", "osver":"Microsoft-Windows-10-Professional-build-19045-64bit", "deviceId":deviceID, "versioncode":"140", "mobilename":"", "buildver":String(Int(now)), "resolution":"1920x1080", "channel":"netease", "requestId":String(format:"%lld_%04d", Int64(now*1000), Int.random(in:0...9999)), "__csrf":""]
            : ["os":"ios", "appver":"9.0.90", "osver":"18.0", "buildver":String(Int(now)), "channel":"distribution", "requestId":"\(Int(now*1000))_0000", "__csrf":""]
        var body = payload
        body["header"] = header
        body["e_r"] = false
        let json = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let form = NeteaseCrypto.eapi(apiPath: "/api" + path, payload: json)
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue(path == "/cloudsearch/pc" ? "NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)" : "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(form.map { key,value in "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)" }.joined(separator:"&").utf8)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw Failure.invalidResponse }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
           let code = object["code"] as? Int, code != 200 { throw Failure.invalidResponse }
        return data
    }
}
