import Foundation

struct LyricResponse: Codable {
    struct LyricBody: Codable {
        let lyric: String?
    }

    let lrc: LyricBody?
    var tlyric: LyricBody?
    let romalrc: LyricBody?
    /// Word timing for karaoke: native YRC or normalized third-party QRC/KRC.
    /// Only present when the source provides word-by-word lyrics.
    let yrc: LyricBody?
    let ytlrc: LyricBody?
    let yromalrc: LyricBody?
    let lyricUser: LyricContributor?
    let transUser: LyricContributor?
    let nolyric: Bool?
    let uncollected: Bool?
    var pureMusic: Bool? = nil
}

struct LyricContributor: Codable {
    let nickname: String?
}

// MARK: - Song URL


struct RecentSongPlayRecord: Decodable, Hashable, Identifiable {
    let song: Track
    let playedAt: Date

    init(song: Track, playedAt: Date) { self.song = song; self.playedAt = playedAt }

    var id: String { "\(song.id)-\(Int64(playedAt.timeIntervalSince1970 * 1_000))" }

    private enum CodingKeys: String, CodingKey {
        case data, playTime, resourceType
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        song = try c.decode(Track.self, forKey: .data)

        let rawTime = (try? c.decode(Double.self, forKey: .playTime))
            ?? Double((try? c.decode(String.self, forKey: .playTime)) ?? "")
            ?? 0
        // The API returns milliseconds, while tolerating seconds for older responses.
        playedAt = Date(timeIntervalSince1970: rawTime > 10_000_000_000 ? rawTime / 1_000 : rawTime)
    }
}

// MARK: - Formatting helpers


enum Formatters {
    private static var usesChineseUnits: Bool {
        Locale.current.language.languageCode?.identifier == "zh"
    }

    static func playCount(_ count: Int) -> String {
        if usesChineseUnits {
            switch count {
            case 100_000_000...:
                return String(format: "%.1f亿", Double(count) / 100_000_000)
            case 10_000...:
                return String(format: "%.1f万", Double(count) / 10_000)
            default:
                return String(count)
            }
        }
        switch count {
        case 1_000_000_000...:
            return String(format: "%.1fB", Double(count) / 1_000_000_000)
        case 1_000_000...:
            return String(format: "%.1fM", Double(count) / 1_000_000)
        case 10_000...:
            return String(format: "%.1fK", Double(count) / 1_000)
        default:
            return String(count)
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        // The player's time labels redraw 30 times a second; avoid `String(format:)`.
        guard total >= 0 else { return String(format: "%d:%02d", total / 60, total % 60) }
        let secs = total % 60
        return "\(total / 60):\(secs < 10 ? "0" : "")\(secs)"
    }

    static func longDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        if total >= 3600 {
            return HapticL10n.string( "\(total / 3600) 小时 \((total % 3600) / 60) 分钟")
        }
        return HapticL10n.string( "\(total / 60) 分钟")
    }

    static func date(fromMS ms: Int) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }
}

extension String {
    /// Resize the source CDN resource as well as bounding its local decode.
    /// Qishui covers and account avatars come from signed ByteDance CDNs;
    /// changing their query (NetEase's `param=`) invalidates the signature.
    static func isByteDanceImageHost(_ host: String) -> Bool {
        ["douyinpic.com", "byteimg.com", "byteacctimg.com", "douyincdn.com", "bytecdn.cn", "pstatp.com"]
            .contains { host == $0 || host.hasSuffix("." + $0) }
    }
    func resizedImageURL(_ size: Int) -> URL? {
        guard size > 0, var components = URLComponents(string: self) else { return nil }
        if components.scheme == "file" {
            return components.url?.withLocalImagePixelLimit(size)
        }
        if components.scheme == "http" { components.scheme = "https" }
        let host = components.host?.lowercased() ?? ""
        if host == "kugou.com" || host.hasSuffix(".kugou.com") {
            var segments = components.path.components(separatedBy: "/")
            if segments.count > 3, ["stdmusic", "softhead", "custom"].contains(segments[1]), Int(segments[2]) != nil {
                segments[2] = String(size)
                components.path = segments.joined(separator: "/")
            }
            components.path = components.path.replacingOccurrences(of: "{size}", with: String(size))
        } else if host == "y.gtimg.cn" || host.hasSuffix(".qpic.cn") {
            // QQ CDN supports the original T00xM000 resource; bound the local
            // decode rather than asking for unsupported arbitrary R sizes.
            components.path = components.path.replacingOccurrences(
                of: #"(T00[12])R\d+x\d+(M000)"#, with: "$1$2", options: .regularExpression)
        }
        if Self.isByteDanceImageHost(host) {
            // Keep the signed CDN path/query intact, on both iOS and macOS.
            return components.url?.withLocalImagePixelLimit(size)
        }
        // NetEase's imageView pipeline embeds '=' inside query values.
        // Rebuilding queryItems escapes those separators and some covers
        // then return HTTP 400. Preserve the CDN pipeline byte for byte.
        var items = components.percentEncodedQuery?.components(separatedBy: "&").filter {
            $0.components(separatedBy: "=").first?.removingPercentEncoding != "param"
        } ?? []
        items.append("param=\(size)y\(size)")
        components.percentEncodedQuery = items.joined(separator: "&")
        return components.url
    }
}

extension URL {
    private var localFragmentTokens: [String] {
        fragment?.split(separator: ",").map(String.init) ?? []
    }

    private static let pixelLimitPrefix = "mhe-image-pixels="

    func withLocalImagePixelLimit(_ size: Int) -> URL {
        guard size > 0, var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        let tokens = localFragmentTokens.filter { !$0.hasPrefix(Self.pixelLimitPrefix) }
        components.fragment = (tokens + [Self.pixelLimitPrefix + String(size)]).joined(separator: ",")
        return components.url ?? self
    }

    var localImagePixelLimit: Int? {
        let prefix = Self.pixelLimitPrefix
        guard isFileURL || String.isByteDanceImageHost(host?.lowercased() ?? ""),
              let token = localFragmentTokens.first(where: { $0.hasPrefix(prefix) }),
              let limit = Int(token.dropFirst(prefix.count)), limit > 0 else { return nil }
        return limit
    }

    var imageSourceURL: URL {
        guard localImagePixelLimit != nil,
              var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        // A file's modification-time fragment is part of the original
        // cover identity. Remove only the local size hint, not its revision.
        let rest = localFragmentTokens.filter { !$0.hasPrefix(Self.pixelLimitPrefix) }
        components.fragment = rest.isEmpty ? nil : rest.joined(separator: ",")
        return components.url ?? self
    }
}


struct AudioQualityOption: Identifiable, Equatable {
    let quality: AudioQuality
    let title: String
    var id: String { quality.rawValue }

    static func qishuiLocal(url: URL, level: String?, duration: TimeInterval) -> Self? {
        guard let level, let quality = AudioQuality(rawValue: level),
              let measured = localBitrate(url: url, duration: duration) else { return nil }
        return .init(quality: quality, title: titled(quality.displayName, bitrate: measured.value, estimated: measured.estimated))
    }

    static func qishui(quality: AudioQuality, bitrate: Int?, byteCount: Int, durationMS: Int) -> Self {
        let measured = Self.bitrate(reported: bitrate.map(Double.init), byteCount: Double(byteCount),
                                    durationSeconds: Double(durationMS) / 1000)
        return .init(quality: quality, title: titled(quality.displayName, bitrate: measured?.value,
                                                     estimated: measured?.estimated ?? false))
    }

    /// A downloaded or cached file: the container's bitrate, else size ÷ duration.
    static func unifiedLocal(url: URL, quality: AudioQuality, duration: TimeInterval) -> Self {
        let measured = localBitrate(url: url, duration: duration)
        return .init(quality: quality, title: unifiedTitle(quality: quality, bitrate: measured?.value,
                                                           estimated: measured?.estimated ?? false))
    }

    private static func localBitrate(url: URL, duration: TimeInterval) -> (value: Double, estimated: Bool)? {
        guard url.isFileURL else { return nil }
        if let bitrate = AudioQualityCheck.localBitrate(url: url) { return (Double(bitrate), false) }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Double.init)
        return bitrate(reported: nil, byteCount: bytes, durationSeconds: duration)
    }

    /// The reported bitrate when there is one, else an estimate from size and length.
    static func bitrate(reported: Double?, byteCount: Double?, durationSeconds: Double?) -> (value: Double, estimated: Bool)? {
        if let reported, reported.isFinite, reported > 0 { return (reported, false) }
        return estimatedBitrate(byteCount: byteCount, durationSeconds: durationSeconds).map { ($0, true) }
    }

    static func estimatedBitrate(byteCount: Double?, durationSeconds: Double?) -> Double? {
        guard let byteCount, let durationSeconds, byteCount.isFinite, durationSeconds.isFinite,
              byteCount > 0, durationSeconds > 0 else { return nil }
        let bitrate = byteCount * 8 / durationSeconds
        return bitrate.isFinite && bitrate > 0 ? bitrate : nil
    }

    /// The unified title from a reported bitrate, or one estimated from size and length.
    static func unifiedTitle(quality: AudioQuality, reportedBitrate: Double?,
                             byteCount: Double?, durationSeconds: Double?) -> String {
        let measured = bitrate(reported: reportedBitrate, byteCount: byteCount, durationSeconds: durationSeconds)
        return unifiedTitle(quality: quality, bitrate: measured?.value, estimated: measured?.estimated ?? false)
    }

    static func unifiedTitle(quality: AudioQuality, bitrate: Double? = nil, estimated: Bool = false) -> String {
        let name: String
        switch quality {
        case .standard: name = "标准"
        case .higher, .exhigh: name = "高品质"
        case .lossless: name = "无损"
        case .hires: name = "高解析度无损"
        default: return "音质"
        }
        return titled(name, bitrate: bitrate, estimated: estimated)
    }

    /// "名称 · 320 kbps"; an estimate reads "名称 · 约937.7 kbps".
    static func titled(_ name: String, bitrate: Double?, estimated: Bool) -> String {
        guard let bitrate, bitrate.isFinite, bitrate > 0 else { return name }
        let kbps = bitrate / 1000
        let rounded = String(format: "%.1f", kbps)
        let text = rounded.hasSuffix(".0") ? String(rounded.dropLast(2)) : rounded
        return "\(name) · \(estimated ? "约" : "")\(text) kbps"
    }

    static func unified(_ options: [AudioQualityOption]) -> [AudioQualityOption] {
        var result: [AudioQualityOption] = []
        for option in options.sorted(by: { (AudioQuality.allCases.firstIndex(of: $0.quality) ?? 0) < (AudioQuality.allCases.firstIndex(of: $1.quality) ?? 0) }) {
            guard [.standard, .higher, .exhigh, .lossless, .hires].contains(option.quality) else { continue }
            if option.quality == .exhigh { result.removeAll { $0.quality == .higher } }
            if !result.contains(where: { $0.quality == option.quality }) { result.append(option) }
        }
        return result
    }

    static func responseTitle(name: String?, format: String? = nil, bitrate: Int? = nil, fallback: String) -> String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        var parts: [String] = []
        if let format, !format.isEmpty { parts.append(format) }
        if let bitrate, bitrate > 0 { parts.append("\(bitrate >= 1000 ? bitrate / 1000 : bitrate) kbps") }
        return parts.isEmpty ? fallback : parts.joined(separator: " · ")
    }
}
