import Foundation

/// A deliberate, bounded fill of an account-scoped private playback library.
/// This never creates a player, advances a queue, writes into Documents, or
/// turns a playable URL into a portable download.
enum ManualPlaybackCache {
    static var libraryRoot: URL { HapticEnginePaths.applicationSupport.appendingPathComponent("ManualPlaybackAudio", isDirectory: true) }
    @MainActor private static var libraries: [String: AudioCache] = [:]

    @MainActor
    static func library(for scope: String) -> AudioCache {
        if let existing = libraries[scope] { return existing }
        let directory = libraryRoot.appendingPathComponent(OfflineMetadataStore.key(scope), isDirectory: true)
        let instance = AudioCache(cacheDirectory: directory, retainsUntilRemoval: true)
        libraries[scope] = instance
        return instance
    }
    enum Failure: LocalizedError, Equatable {
        case notAuthorized, unavailable, wrongTier, cleared
        var errorDescription: String? {
            switch self {
            case .notAuthorized: return HapticL10n.string( "无法确认当前账号对此歌曲的缓存权限，未保存")
            case .unavailable: return HapticL10n.string( "当前平台没有提供可缓存的完整音频，且没有匹配的缓存")
            case .wrongTier: return HapticL10n.string( "平台没有提供请求的完整音质，未自动降低音质")
            case .cleared: return HapticL10n.string( "歌曲缓存已清理，请重新点缓存整首")
            }
        }
    }

    @MainActor
    private static func currentAccount(_ scope: String) throws -> UUID {
        let account = AccountStore.shared
        guard account.isLoggedIn, account.offlineScope == scope,
              !scope.isEmpty, scope != "guest", !scope.hasSuffix(":guest") else { throw Failure.notAuthorized }
        return account.sessionRevision
    }

    @MainActor
    static func isComplete(track: Track, quality: String, accountScope: String) async throws -> Bool {
        let revision = try currentAccount(accountScope)
        guard track.provider == AccountStore.shared.provider else { return false }
        let entry = try await library(for: accountScope).promotableEntry(trackID: track.id, quality: quality, accountScope: accountScope)
        guard try currentAccount(accountScope) == revision else { throw CancellationError() }
        return entry != nil
    }

    @MainActor
    static func resource(track: Track, quality: String, accountScope: String) async throws -> OfflineAudioResource {
        let revision = try currentAccount(accountScope)
        guard AccountStore.shared.provider == track.provider, track.provider == .netease, track.platformSong == nil,
              track.localRelativePath == nil, !track.isCloud, !track.noCopyright,
              track.id > 0, track.duration > 0 else { throw Failure.unavailable }
        let context = MusicProviderContext.shared
        let ticket = context.ticket
        let client = NeteaseClient.shared
        guard let binding = client.authenticationFingerprint else { throw Failure.notAuthorized }
        func checkAccount() throws {
            try context.check(ticket)
            guard try currentAccount(accountScope) == revision, client.authenticationFingerprint == binding else {
                throw CancellationError()
            }
        }
        // Use entitlement metadata to check whether offline retention can be
        // verified. Do not call any download-address API for this workflow.
        let metadata = try await client.eapi("/v3/song/detail", ["c": "[{\"id\":\(track.id)}]"], absorbResponseCookies: false)
        try checkAccount()
        guard let rights = try? JSONDecoder().decode(OfficialDownload.RightsResponse.self, from: metadata) else {
            throw Failure.notAuthorized
        }
        let tier: AudioQuality
        do { tier = try OfficialDownload.authorizedTier(trackID: track.id, quality: quality, response: rights) }
        catch OfficialDownload.Failure.qualityUnavailable { throw Failure.wrongTier }
        catch { throw Failure.notAuthorized }
        // Keep requests in descending order under the provider's explicit
        // retention ceiling. A downgraded response is never treated as proof
        // of the requested tier: it must be verified at its own ranked step.
        let candidates = quality == OfficialDownload.automaticHighestQuality ? tiers(upTo: tier) : [tier]
        return try await resolveHighestEligible(track: track, candidates: candidates, accountScope: accountScope) { candidate in
                try checkAccount()
                let streams = try await NeteaseAPI.songURL(ids: [track.id], level: candidate.rawValue)
                try checkAccount()
                return streams.first(where: { $0.id == track.id })
            }
    }

    static func tiers(upTo authorized: AudioQuality) -> [AudioQuality] {
        guard let limit = AudioQuality.allCases.firstIndex(of: authorized) else { return [] }
        return Array(AudioQuality.allCases.prefix(through: limit).reversed())
    }

    @MainActor
    static func resolveHighestEligible(track: Track, candidates: [AudioQuality], accountScope: String,
                                       load: (AudioQuality) async throws -> SongURLData?) async throws -> OfflineAudioResource {
        var bestFailure = Failure.unavailable
        for tier in candidates {
            try Task.checkCancellation()
            // Network/unknown transport errors are not evidence that a higher
            // tier is unavailable. Don't silently step over them.
            guard let stream = try await load(tier) else { continue }
            do {
                return try validatedResource(track: track, tier: tier, accountScope: accountScope,
                    stream: stream)
            } catch Failure.wrongTier {
                if bestFailure == .unavailable { bestFailure = .wrongTier }
            } catch Failure.unavailable {
                // Only definitive refusals/no media or non-portable containers
                // may disqualify a tier. Ambiguous checksums or malformed
                // addresses cannot prove a lower tier is the highest.
                let portable = stream.type.flatMap { OfflineAudioFormat(rawValue: $0.lowercased() == "mp4" ? "m4a" : $0.lowercased()) }
                let explicitRefusal = [401, 403, 404].contains(stream.code ?? 0)
                    || stream.freeTrialInfo != nil || stream.url?.isEmpty != false
                    || (stream.type != nil && portable == nil)
                guard explicitRefusal else { throw Failure.unavailable }
            }
        }
        throw bestFailure
    }

    static func validatedResource(track: Track, tier: AudioQuality, accountScope: String,
                                  stream: SongURLData) throws -> OfflineAudioResource {
        guard stream.id == track.id, stream.code == 200, stream.freeTrialInfo == nil,
              let address = stream.url, let url = track.remotePlaybackURL(address),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let type = stream.type?.lowercased(),
              let format = OfflineAudioFormat(rawValue: type == "mp4" ? "m4a" : type),
              let md5 = stream.md5, md5.count == 32,
              md5.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              stream.size > 0 else { throw Failure.unavailable }
        guard stream.resolvedAudioQuality == tier else { throw Failure.wrongTier }
        // A transfer descriptor only; never inserted into the offline store.
        let identity = OfflineAudioIdentity(accountScope: accountScope, trackID: track.id,
            source: OfflineAudioIdentity.promotedCacheSource, quality: tier.rawValue,
            format: format, contentMD5: md5.lowercased())
        let descriptor = OfflineAudioDescriptor(identity: identity, byteCount: Int64(stream.size), duration: track.duration)
        try descriptor.validate()
        return .init(descriptor: descriptor, url: url)
    }

    @MainActor
    static func commit(input: URL, descriptor: OfflineAudioDescriptor, accountScope: String,
                       store: OfflineStore, reservationToken: String? = nil,
                       requestedAt: Date = .distantFuture,
                       isCurrent: @escaping @MainActor () -> Bool = { true }) async throws {
        let revision = try currentAccount(accountScope)
        let media = descriptor.identity
        guard media.accountScope == accountScope, media.source == OfflineAudioIdentity.promotedCacheSource
        else { throw Failure.notAuthorized }
        try descriptor.validate()
        let token = reservationToken ?? "manual-copy-\(UUID().uuidString)"
        try await store.reserveDownload(token: token, bytes: descriptor.byteCount)
        do {
            try await commitReserved(input: input, descriptor: descriptor, accountScope: accountScope,
                                     requestedAt: requestedAt, revision: revision, isCurrent: isCurrent)
            if reservationToken == nil { await store.releaseDownloadReservation(token: token) }
        } catch {
            if reservationToken == nil { await store.releaseDownloadReservation(token: token) }
            let ioError = error as NSError
            if (ioError.domain == NSCocoaErrorDomain && ioError.code == CocoaError.fileWriteOutOfSpace.rawValue)
                || (ioError.domain == NSPOSIXErrorDomain && ioError.code == Int(POSIXErrorCode.ENOSPC.rawValue)) {
                throw OfflineAudioError.insufficientSpace
            }
            throw error
        }
    }

    @MainActor
    private static func commitReserved(input: URL, descriptor: OfflineAudioDescriptor, accountScope: String,
                                       requestedAt: Date, revision: UUID,
                                       isCurrent: @escaping @MainActor () -> Bool) async throws {
        let media = descriptor.identity
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("whole-cache-\(UUID().uuidString)").appendingPathExtension(media.format.rawValue)
        defer { try? FileManager.default.removeItem(at: file) }
        try await Task.detached(priority: .utility) {
            let source = try FileHandle(forReadingFrom: input)
            defer { try? source.close() }
            guard try input.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == descriptor.byteCount,
                  CustomSourceDownload.format(header: try source.read(upToCount: 64) ?? Data()) == media.format else {
                throw OfflineAudioError.invalidAudio
            }
            try FileManager.default.copyItem(at: input, to: file)
            try OfflineAudioValidator.validate(url: file, descriptor: descriptor)
        }.value
        try Task.checkCancellation()
        guard isCurrent(), try currentAccount(accountScope) == revision else { throw CancellationError() }
        let cache = library(for: accountScope)
        let write = try await cache.beginManualWrite(trackID: media.trackID, quality: media.quality,
            accountScope: accountScope, format: media.format.rawValue, requestedAt: requestedAt)
        do {
            try Task.checkCancellation()
            guard isCurrent(), try currentAccount(accountScope) == revision else { throw CancellationError() }
            try FileManager.default.removeItem(at: write.partialFileURL)
            try FileManager.default.moveItem(at: file, to: write.partialFileURL)
            let mime: String = switch media.format { case .mp3: "audio/mpeg"; case .m4a: "audio/mp4"; case .flac: "audio/flac" }
            switch try await cache.commitAndRetain(write, byteCount: descriptor.byteCount, contentType: mime) {
            case .retained(_, let lease): try? await cache.release(lease)
            case .deferredDiscard: throw Failure.cleared
            case .rejectedForCurrentLimit: throw OfflineAudioError.insufficientSpace
            }
        } catch {
            try? await cache.discard(write)
            throw error
        }
    }
}

