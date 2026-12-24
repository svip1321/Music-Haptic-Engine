import Foundation

/// Only a provider-issued download is eligible here, never a playback URL,
/// sample, mirror, or a protected file that needs to be decrypted.
enum OfficialDownload {
    static let automaticHighestQuality = "automatic-highest"
    static let neteaseSource = "netease-official-download"

    enum Failure: LocalizedError, Equatable {
        case noOfficialDownload(String)
        case loginRequired
        case qualityUnavailable
        case rightsDenied
        case rightsUnknown
        case completeFileUnavailable
        case previewOnly
        case invalidResponse
        case verificationUnavailable
        case providerDeclined(Int)
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .noOfficialDownload(let name):
                return HapticL10n.string( "\(name) 暂无可用的官方下载接口，且此歌曲没有匹配的完整缓存")
            case .loginRequired:
                return HapticL10n.string( "请先登录歌曲所属的网易云音乐账号，才能获取官方下载权限")
            case .qualityUnavailable:
                return HapticL10n.string( "该歌曲不支持所选下载音质，未自动降低音质")
            case .rightsDenied:
                return HapticL10n.string( "网易云音乐显示当前账号没有这首歌的下载权限")
            case .rightsUnknown:
                return HapticL10n.string( "网易云音乐没有返回这首歌的明确下载权限，未保存")
            case .completeFileUnavailable:
                return HapticL10n.string( "没有匹配的完整缓存，网易云音乐也没有提供可保存的完整文件")
            case .previewOnly:
                return HapticL10n.string( "网易云音乐只返回了试听片段，未保存")
            case .invalidResponse:
                return HapticL10n.string( "网易云音乐返回的下载信息无效，未保存")
            case .verificationUnavailable:
                return HapticL10n.string( "网易云音乐未提供有效的文件校验信息，未保存")
            case .providerDeclined(let status):
                return HapticL10n.string( "网易云音乐拒绝了这次下载请求（状态码 \(status)）")
            case .unsupportedFormat:
                return HapticL10n.string( "平台只提供受保护或不受支持的文件格式，未保存")
            }
        }
    }

    struct RightsResponse: Decodable {
        struct Rights: Decodable {
            let id: Int
            let st: Int?
            let dlLevel: String?
        }
        let code: Int?
        let privileges: [Rights]?
    }

    private struct StatusResponse: Decodable { let code: Int? }

    struct AddressResponse: Decodable {
        let code: Int?
        let data: SongURLData?
    }

    private static func checkStatus(_ code: Int?) throws {
        guard let code else { throw Failure.invalidResponse }
        if code == 301 { throw Failure.loginRequired }
        guard code == 200 else {
            if (300...599).contains(code) { throw Failure.providerDeclined(code) }
            throw Failure.invalidResponse
        }
    }

    static func authorizedTier(trackID: Int, quality: String, response: RightsResponse) throws -> AudioQuality {
        if let code = response.code { try checkStatus(code) }
        guard let privilege = response.privileges?.first(where: { $0.id == trackID }),
              let status = privilege.st else { throw Failure.rightsUnknown }
        guard status >= 0 else { throw Failure.rightsDenied }
        return try requestedTier(quality, allowed: privilege.dlLevel)
    }

    static func requestedTier(_ quality: String, allowed: String?) throws -> AudioQuality {
        if allowed == "none" { throw Failure.rightsDenied }
        guard let allowed, let highest = AudioQuality(rawValue: allowed),
              let highestIndex = AudioQuality.allCases.firstIndex(of: highest) else { throw Failure.rightsUnknown }
        if quality == automaticHighestQuality { return highest }
        guard let fixed = AudioQuality(rawValue: quality),
              let fixedIndex = AudioQuality.allCases.firstIndex(of: fixed),
              fixedIndex <= highestIndex else { throw Failure.qualityUnavailable }
        return fixed
    }

    static func validatedResource(track: Track, quality: AudioQuality, accountScope: String,
                                  response: AddressResponse) throws -> OfflineAudioResource {
        try checkStatus(response.code)
        guard let stream = response.data else { throw Failure.completeFileUnavailable }
        guard stream.id == track.id else { throw Failure.invalidResponse }
        try checkStatus(stream.code)
        guard stream.freeTrialInfo == nil else { throw Failure.previewOnly }
        guard stream.size > 0, let address = stream.url, !address.isEmpty else {
            throw Failure.completeFileUnavailable
        }
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { throw Failure.invalidResponse }
        guard let format = stream.type?.lowercased().flatMapFormat else { throw Failure.unsupportedFormat }
        // The tier must be explicitly documented by the response. Header,
        // digest and full audio decode are independently verified after transfer.
        guard stream.level == quality.rawValue else { throw Failure.qualityUnavailable }
        guard let digest = stream.md5, digest.count == 32,
              digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Failure.verificationUnavailable }
        let identity = OfflineAudioIdentity(accountScope: accountScope, trackID: track.id, source: neteaseSource,
                                            quality: quality.rawValue, format: format, contentMD5: digest.lowercased())
        let descriptor = OfflineAudioDescriptor(identity: identity, byteCount: Int64(stream.size), duration: track.duration)
        do { try descriptor.validate() } catch { throw Failure.invalidResponse }
        return OfflineAudioResource(descriptor: descriptor, url: url)
    }

    @MainActor
    static func resource(track: Track, quality: String, accountScope: String) async throws -> OfflineAudioResource {
        guard track.provider == .netease, track.platformSong == nil, track.localRelativePath == nil,
              !track.isCloud, track.id > 0, track.duration > 0 else { throw Failure.noOfficialDownload(track.provider.name) }
        guard !track.noCopyright else { throw Failure.rightsDenied }
        let account = AccountStore.shared
        let client = NeteaseClient.shared
        let context = MusicProviderContext.shared
        guard account.provider == .netease, account.isLoggedIn, let scope = account.offlineScope,
              let binding = client.authenticationFingerprint else { throw Failure.loginRequired }
        let ticket = context.ticket
        func checkAccount() throws {
            try context.check(ticket)
            guard account.provider == .netease, account.isLoggedIn, account.offlineScope == scope,
                  client.authenticationFingerprint == binding else { throw CancellationError() }
        }

        let metadata = try await client.eapi("/v3/song/detail", ["c": "[{\"id\":\(track.id)}]"],
                                             absorbResponseCookies: false)
        try checkAccount()
        guard let rights = try? JSONDecoder().decode(RightsResponse.self, from: metadata) else {
            throw Failure.invalidResponse
        }
        let tier = try authorizedTier(trackID: track.id, quality: quality, response: rights)
        var payload: [String: Any] = ["id": track.id, "level": tier.rawValue]
        if tier == .sky { payload["immerseType"] = "c51" }
        let response = try await client.eapi("/song/enhance/download/url/v1", payload, absorbResponseCookies: false)
        try checkAccount()
        guard let reply = try? JSONDecoder().decode(AddressResponse.self, from: response) else {
            // Some declines use another shape for data. Don't log or display
            // the payload: preserve only a bounded numeric status, if present.
            if let json = try? JSONDecoder().decode(StatusResponse.self, from: response),
               let code = json.code { try checkStatus(code) }
            throw Failure.invalidResponse
        }
        return try validatedResource(track: track, quality: tier, accountScope: accountScope, response: reply)
    }
}

private extension String {
    var flatMapFormat: OfflineAudioFormat? {
        if self == "mp4" { return .m4a }
        return OfflineAudioFormat(rawValue: self)
    }
}

