import Foundation
import Testing
@testable import HapticEngineCore

@Suite struct OfficialDownloadTests {
    private func track() throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(#"{"id":9,"name":"Test Song","ar":[{"id":1,"name":"Artist"}],"al":{"id":1,"name":"Album"},"dt":5000}"#.utf8))
    }

    private func response(_ change: [String: Any] = [:]) throws -> OfficialDownload.AddressResponse {
        var item: [String: Any] = [
            "id": 9, "code": 200, "url": "https://example.invalid/song.m4a",
            "size": 24000, "type": "m4a", "level": "exhigh",
            "md5": "aa998877665544332211ffeeddbbcc00",
        ]
        item.merge(change) { _, next in next }
        let data = try JSONSerialization.data(withJSONObject: ["code": 200, "data": item])
        return try JSONDecoder().decode(OfficialDownload.AddressResponse.self, from: data)
    }

    @Test func keepsOfficialContainerAndTier() throws {
        let result = try OfficialDownload.validatedResource(track: track(), quality: .exhigh, accountScope: "test",
                                                            response: response())
        #expect(result.descriptor.identity.format == .m4a)
        #expect(result.descriptor.identity.quality == "exhigh")
        #expect(result.descriptor.identity.source == OfficialDownload.neteaseSource)
        #expect(result.descriptor.byteCount == 24000)
        #expect(result.descriptor.duration == 5)
    }

    @Test func entitlementDoesNotDownshiftFixedTier() throws {
        #expect(try OfficialDownload.requestedTier("automatic-highest", allowed: "lossless") == .lossless)
        #expect(try OfficialDownload.requestedTier("standard", allowed: "lossless") == .standard)
        #expect(throws: OfficialDownload.Failure.self) {
            try OfficialDownload.requestedTier("hires", allowed: "lossless")
        }
        #expect(throws: OfficialDownload.Failure.self) {
            try OfficialDownload.requestedTier("standard", allowed: "none")
        }
    }

    @Test func rejectsTrialsWrongTrackProtectedFileAndUnexpectedQuality() throws {
        let testTrack = try track()
        let fails: [([String: Any], OfficialDownload.Failure)] = [
            (["freeTrialInfo": ["start": 0, "end": 10]], .previewOnly),
            (["id": 1001], .invalidResponse),
            (["code": 403], .providerDeclined(403)),
            (["size": 0], .completeFileUnavailable),
            (["type": "ncm"], .unsupportedFormat),
            (["level": "standard"], .qualityUnavailable),
            (["url": "http://example.invalid/song.m4a"], .invalidResponse),
            (["md5": NSNull()], .verificationUnavailable),
            (["md5": "not-a-checksum"], .verificationUnavailable)
        ]
        for (change, expected) in fails {
            let sample = try response(change)
            #expect(throws: expected) {
                try OfficialDownload.validatedResource(track: testTrack, quality: .exhigh, accountScope: "test", response: sample)
            }
        }
    }

    @Test func separatesMissingRightsFromExplicitlyDeniedRights() throws {
        func parsed(_ json: String) throws -> OfficialDownload.RightsResponse {
            try JSONDecoder().decode(OfficialDownload.RightsResponse.self, from: Data(json.utf8))
        }
        let cases: [(String, OfficialDownload.Failure)] = [
            (#"{"code":200}"#, .rightsUnknown),
            (#"{"code":200,"privileges":[{"id":2,"st":0,"dlLevel":"lossless"}]}"#, .rightsUnknown),
            (#"{"code":200,"privileges":[{"id":9,"st":0}]}"#, .rightsUnknown),
            (#"{"code":200,"privileges":[{"id":9,"st":-1,"dlLevel":"lossless"}]}"#, .rightsDenied),
            (#"{"code":200,"privileges":[{"id":9,"st":0,"dlLevel":"none"}]}"#, .rightsDenied),
            (#"{"code":403}"#, .providerDeclined(403)),
            (#"{"code":301}"#, .loginRequired)
        ]
        for (json, expected) in cases {
            let rights = try parsed(json)
            #expect(throws: expected) {
                try OfficialDownload.authorizedTier(trackID: 9, quality: "standard", response: rights)
            }
        }
        let rights = try parsed(#"{"code":200,"privileges":[{"id":9,"st":0,"dlLevel":"lossless"}]}"#)
        #expect(try OfficialDownload.authorizedTier(trackID: 9, quality: "automatic-highest", response: rights) == .lossless)
    }
}
