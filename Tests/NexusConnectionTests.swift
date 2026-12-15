// Fora do binário enquanto NEXUS_INTEGRATION não estiver definido (build do TestFlight sem sincronização nem cifra própria).
#if NEXUS_INTEGRATION
import CryptoKit
import Foundation
import Testing
@testable import MihonReader

@MainActor
struct NexusConnectionTests {
    @Test func consentUsesS256AndFreshState() throws {
        let authorization = try NexusConnection.authorization(clientID: "mangacademy-ios")
        let next = try NexusConnection.authorization(clientID: "mangacademy-ios")
        let url = try #require(URLComponents(url: authorization.url, resolvingAgainstBaseURL: false))
        let parameters = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let digest = Data(SHA256.hash(data: Data(authorization.verifier.utf8))).base64EncodedString()
        let expected = digest.replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")

        #expect(url.host == "nexustoons.com")
        #expect(url.path == "/static/oauth-consent.html")
        #expect(parameters["client_id"] == "mangacademy-ios")
        #expect(parameters["redirect_uri"] == NexusConnection.callbackURL.absoluteString)
        #expect(parameters["response_type"] == "code")
        #expect(parameters["scope"] == "profile activities:write")
        #expect(parameters["state"] == authorization.state)
        #expect(parameters["code_challenge"] == expected)
        #expect(parameters["code_challenge_method"] == "S256")
        #expect(parameters["code_verifier"] == nil)
        #expect(authorization.verifier.count == 43)
        #expect(authorization.verifier != next.verifier)
        #expect(authorization.state != next.state)
    }

    @Test func callbackValidatesEndpointAndStateBeforeReadingCode() throws {
        let authorization = try NexusConnection.authorization(clientID: "mangacademy-ios")
        let endpoint = NexusConnection.callbackURL.absoluteString
        let state = authorization.state
        let valid = try #require(URL(string: "\(endpoint)?code=single-use-code&state=\(state)"))
        #expect(try authorization.code(from: valid) == "single-use-code")

        for invalid in [
            "\(endpoint)?code=other&state=wrong",
            "\(endpoint)?code=other&state=\(state)&state=wrong",
            "\(endpoint)?code=first&code=second&state=\(state)",
            "\(endpoint)/another?code=other&state=\(state)",
            "mangacademy://nexus?code=other&state=\(state)",
        ] {
            let callback = try #require(URL(string: invalid))
            #expect(throws: NexusConnection.Failure.self) { try authorization.code(from: callback) }
        }
        let denied = try #require(URL(string: "\(endpoint)?error=access_denied&state=\(state)"))
        #expect(throws: NexusConnection.Failure.self) { try authorization.code(from: denied) }
    }
}
#endif
