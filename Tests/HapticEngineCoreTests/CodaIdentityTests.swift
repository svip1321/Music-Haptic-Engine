import Foundation
import Testing
@testable import HapticEngineCore

@Suite("Coda product isolation")
struct HapticEngineIdentityTests {
    @Test func releasesAndDevelopmentHaveSeparateNamespaces() {
        #expect(HapticEngineIdentity.namespace(for: "wow.caicai.coda") == "wow.caicai.coda")
        #expect(HapticEngineIdentity.namespace(for: "wow.caicai.coda.dev") == "wow.caicai.coda.dev")
        #expect(HapticEngineIdentity.namespace(for: "sb.moe.kumone.dev") == "wow.caicai.coda")
        #expect(HapticEngineIdentity.namespace(for: nil) == "wow.caicai.coda")
        #expect(HapticEnginePaths.applicationSupport.lastPathComponent == HapticEngineIdentity.namespace)
        #expect(HapticEnginePaths.imageCache.path.contains(HapticEngineIdentity.namespace + "/images"))
    }

    @MainActor @Test func loginTransferRejectsOtherProductBeforeCredentialAccess() throws {
        let account = MusicAccount(id: "netease:42", provider: .netease, userID: "42",
                                   nickname: "Fixture", credentials: ["MUSIC_U": "synthetic"])
        let encoder = JSONEncoder()
        let old = MusicAccountManager.LoginTransfer(format: "kumone-login", version: 1, accounts: [account])
        let text = String(decoding: try encoder.encode(old), as: UTF8.self)
        #expect(throws: (any Error).self) { try MusicAccountManager.decodeLoginTransfer(text) }
        let current = MusicAccountManager.LoginTransfer(format: "coda-login", version: 1, accounts: [account])
        let accepted = try MusicAccountManager.decodeLoginTransfer(String(decoding: try encoder.encode(current), as: UTF8.self))
        #expect(accepted.accounts.first?.id == "netease:42")
    }
    @Test func requestEncryptionRetainsUpstreamProtocolConstants() {
        let result = NeteaseCrypto.weapi(payload: Data("{}".utf8))
        #expect(result["params"] == "5mw8zRQyOCBTOQT0PwAPQxLmYc/qef/kC0BeaiRwIKA=")
        #expect(result["encSecKey"]?.count == 256)
    }
}
