import XCTest
import Foundation
import Security
import CryptoKit
@testable import PlainThingsCore

final class ChatGPTAuthTests: XCTestCase {
    private func registration() -> ChatGPTRegistration {
        ChatGPTRegistration(clientID: "oaiapp_fixture", subject: "user-fixture", email: "fixture@example.invalid", accessToken: "synthetic-access", refreshToken: "synthetic-refresh", idToken: "synthetic-id", expiresAt: Date().addingTimeInterval(3600), scopes: ["resource.invoke", "chatgpt.tokens.use.direct"], model: "fixture-model")
    }
    func testFreshPKCEAuthorizationAndReturningRegistrationContract() throws {
        let first = try ChatGPTAuthorization(redirectURI: "http://127.0.0.1:12345/auth/callback")
        let other = try ChatGPTAuthorization(redirectURI: first.redirectURI)
        XCTAssertNotEqual(first.state, other.state); XCTAssertNotEqual(first.nonce, other.nonce); XCTAssertNotEqual(first.verifier, other.verifier)
        XCTAssertEqual(first.verifier.count, 43)
        XCTAssertEqual(first.challenge, Data(SHA256.hash(data: Data(first.verifier.utf8))).base64URL)
        let url = try first.url(hostID: "urn:uuid:fixture")
        let params = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(params["client_id"], "dynamic_agent_client"); XCTAssertEqual(params["agent_name_hint"], "Plain Things")
        XCTAssertEqual(params["code_challenge_method"], "S256"); XCTAssertEqual(params["redirect_uri"], first.redirectURI)
        XCTAssertTrue(params["scope"]!.contains("chatgpt.tokens.use.direct")); XCTAssertNil(params["client_secret"])
        let returning = try ChatGPTAuthorization(redirectURI: first.redirectURI, registration: registration())
        let returningURL = try returning.url(hostID: "urn:uuid:fixture", requestConsent: true)
        let values = Dictionary(uniqueKeysWithValues: URLComponents(url: returningURL, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(values["client_id"], "oaiapp_fixture"); XCTAssertNil(values["agent_name_hint"])
        XCTAssertEqual(values["id_token_hint"], "synthetic-id"); XCTAssertEqual(values["prompt"], "consent")
        XCTAssertThrowsError(try ChatGPTAuthorization(redirectURI: "http://localhost:12345/auth/callback").url(hostID: "fixture"))
    }
    func testCallbackRejectsStateClientDuplicatesPathsAndDeniedConsent() throws {
        let first = try ChatGPTAuthorization(redirectURI: "http://127.0.0.1:12345/auth/callback")
        let base = "/auth/callback?state=\(first.state)&code=fixture&client_id=oaiapp_fixture"
        XCTAssertEqual(try first.callback(base).clientID, "oaiapp_fixture")
        for target in [base + "&state=bad", base.replacingOccurrences(of: first.state, with: "bad"), base.replacingOccurrences(of: "/auth/callback", with: "/callback"), "/auth/callback?state=\(first.state)&code=fixture", "/auth/callback?state=\(first.state)&error=access_denied", base + "#fragment", base.replacingOccurrences(of: "oaiapp_fixture", with: "dynamic_agent_client")] {
            XCTAssertThrowsError(try first.callback(target))
        }
        let returning = try ChatGPTAuthorization(redirectURI: first.redirectURI, registration: registration())
        XCTAssertEqual(try returning.callback("/auth/callback?state=\(returning.state)&code=fixture").clientID, "oaiapp_fixture")
        XCTAssertThrowsError(try returning.callback("/auth/callback?state=\(returning.state)&code=fixture&client_id=oaiapp_other"))
    }
    func testPlanPayloadUsesSupportedContractAndProviderHistoryOnly() throws {
        let messages = [ChatMessage(role: "user", text: "local Apple only", provider: .apple, model: "local"),
                        ChatMessage(role: "user", text: "declared ChatGPT text", provider: .openAI, model: "fixture"),
                        ChatMessage(role: "assistant", text: "incomplete", provider: .openAI, model: "fixture", complete: false)]
        let request = AIRequest(provider: .openAI, model: "fixture-model", key: "fixture-token", messages: messages, openAIAuthentication: .chatGPTPlan)
        let wire = try request.urlRequest()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(wire.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["model", "stream", "store", "input"]))
        XCTAssertEqual(json["store"] as? Bool, false); XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual((json["input"] as? [[String: String]])?.map { $0["content"]! }, ["declared ChatGPT text"])
        XCTAssertEqual(wire.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(wire.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
        var apiKey = request; apiKey.openAIAuthentication = .apiKey
        let apiJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(apiKey.urlRequest().httpBody)) as? [String: Any])
        XCTAssertEqual(apiJSON["max_output_tokens"] as? Int, 8192)
    }
    func testModelCatalogPreservesServerOrderAndIgnoresHiddenDuplicates() throws {
        let data = Data(#"{"models":[{"slug":"second","display_name":"Second","visibility":"list"},{"slug":"hidden","display_name":"Hidden","visibility":"hide"},{"slug":"first","display_name":"First","visibility":"list"},{"slug":"second","display_name":"Duplicate","visibility":"list"}]}"#.utf8)
        XCTAssertEqual(try ChatGPTAPI.parseModels(data).map(\.slug), ["second", "first"])
        XCTAssertThrowsError(try ChatGPTAPI.parseModels(Data(#"{"data":[]}"#.utf8)))
    }
    func testFormEncodingScopesAndTerminalFailures() throws {
        let request = ChatGPTAPI.formRequest(endpoint: "/api/accounts/oauth/token", fields: ["code": "a+b&c=d", "grant_type": "refresh_token"])
        XCTAssertEqual(String(data: request.httpBody!, encoding: .utf8), "code=a%2Bb%26c%3Dd&grant_type=refresh_token")
        var account = registration(); XCTAssertTrue(account.canUsePlan)
        account.scopes = ["openid"]; XCTAssertFalse(account.canUsePlan)
        account.clearTokens(); XCTAssertTrue(account.accessToken.isEmpty); XCTAssertTrue(account.refreshToken.isEmpty); XCTAssertTrue(account.idToken.isEmpty)
        XCTAssertEqual(account.clientID, "oaiapp_fixture"); XCTAssertEqual(account.subject, "user-fixture")
        XCTAssertTrue(ChatGPTAuthFailure(status: 400, code: "refresh_token_reused").terminalRefresh)
        XCTAssertFalse(ChatGPTAuthFailure(status: 503, code: "").terminalRefresh)
    }
    private func signedToken(claims: [String: Any], key: SecKey, algorithm: String = "RS256") throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": algorithm, "kid": "fixture-key"]).base64URL
        let body = try JSONSerialization.data(withJSONObject: claims).base64URL
        let input = "\(header).\(body)"
        let signature = try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(input.utf8) as CFData, nil)) as Data
        return input + "." + signature.base64URL
    }
    func testRealRSASignatureAndIdentityValidationRejectTamperingAndInvalidClaims() throws {
        let key = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        // DER RSA public key contains a 257-byte modulus preceded by 02 82 01 01 00.
        let marker = Data([0x02, 0x82, 0x01, 0x01, 0x00]); let range = try XCTUnwrap(der.range(of: marker))
        let modulus = der[range.upperBound..<(range.upperBound + 256)]
        let jwks = try JSONSerialization.data(withJSONObject: ["keys": [["kid": "fixture-key", "kty": "RSA", "alg": "RS256", "use": "sig", "n": Data(modulus).base64URL, "e": "AQAB"]]])
        let now = Date(); let claims: [String: Any] = ["iss": ChatGPTAPI.issuer, "sub": "fixture-subject", "email": "fixture@example.invalid", "aud": "oaiapp_fixture", "exp": now.timeIntervalSince1970 + 300, "iat": now.timeIntervalSince1970, "nonce": "fixture-nonce"]
        let token = try signedToken(claims: claims, key: key)
        let identity = try ChatGPTIDToken.validate(token, jwks: jwks, clientID: "oaiapp_fixture", nonce: "fixture-nonce", accessToken: "fixture-access", now: now)
        XCTAssertEqual(identity.subject, "fixture-subject")
        for (field, invalid) in [("iss", "https://attacker.invalid" as Any), ("aud", "other-client"), ("nonce", "other-nonce"), ("exp", now.timeIntervalSince1970 - 1), ("iat", now.timeIntervalSince1970 + 120), ("at_hash", "incorrect")] {
            var modified = claims; modified[field] = invalid
            XCTAssertThrowsError(try ChatGPTIDToken.validate(signedToken(claims: modified, key: key), jwks: jwks, clientID: "oaiapp_fixture", nonce: "fixture-nonce", accessToken: "fixture-access", now: now), field)
        }
        XCTAssertThrowsError(try ChatGPTIDToken.validate(token + "tamper", jwks: jwks, clientID: "oaiapp_fixture", nonce: "fixture-nonce", accessToken: "fixture-access", now: now))
        XCTAssertThrowsError(try ChatGPTIDToken.validate(signedToken(claims: claims, key: key, algorithm: "none"), jwks: jwks, clientID: "oaiapp_fixture", nonce: "fixture-nonce", accessToken: "fixture-access", now: now))
        XCTAssertThrowsError(try ChatGPTIDToken.validate(token, jwks: Data(#"{"keys":[]}"#.utf8), clientID: "oaiapp_fixture", nonce: "fixture-nonce", accessToken: "fixture-access", now: now))
    }
}
