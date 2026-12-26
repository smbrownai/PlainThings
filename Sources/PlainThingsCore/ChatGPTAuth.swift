import Foundation
import CryptoKit
import Security

public enum OpenAIAuthentication: String, Codable, Sendable, CaseIterable {
    case apiKey, chatGPTPlan
}

public struct ChatGPTRegistration: Codable, Identifiable, Equatable, Sendable {
    public var clientID: String
    public var subject: String
    public var email: String
    public var accessToken: String
    public var refreshToken: String
    public var idToken: String
    public var expiresAt: Date
    public var scopes: [String]
    public var model: String
    public var id: String { clientID }
    public var label: String { "\(email.isEmpty ? "ChatGPT account" : email) · \(clientID.suffix(8))" }
    public var canUsePlan: Bool { Set(scopes).isSuperset(of: ["resource.invoke", "chatgpt.tokens.use.direct"]) }
    public init(clientID: String, subject: String, email: String, accessToken: String, refreshToken: String,
                idToken: String, expiresAt: Date, scopes: [String], model: String = "") {
        self.clientID = clientID; self.subject = subject; self.email = email; self.accessToken = accessToken
        self.refreshToken = refreshToken; self.idToken = idToken; self.expiresAt = expiresAt; self.scopes = scopes; self.model = model
    }
    public mutating func clearTokens() { accessToken = ""; refreshToken = ""; idToken = ""; expiresAt = .distantPast; scopes = [] }
}

public struct ChatGPTVault: Codable, Sendable {
    public var registrations: [ChatGPTRegistration] = []
    public var selectedID: String?
    public init() {}
}

public struct ChatGPTModel: Codable, Equatable, Identifiable, Sendable {
    public let slug: String
    public let displayName: String
    public var id: String { slug }
    public init(slug: String, displayName: String) { self.slug = slug; self.displayName = displayName }
}

public struct ChatGPTAuthorization: Sendable {
    public let state: String
    public let nonce: String
    public let verifier: String
    public let redirectURI: String
    public let registration: ChatGPTRegistration?
    public init(redirectURI: String, registration: ChatGPTRegistration? = nil) throws {
        self.redirectURI = redirectURI; self.registration = registration
        state = try Self.random(); nonce = try Self.random(); verifier = try Self.random()
    }
    public static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw PlainError("Could not create secure sign-in randomness.") }
        return Data(bytes).base64URL
    }
    public var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }
    public func url(hostID: String, requestConsent: Bool = false) throws -> URL {
        guard let callback = URLComponents(string: redirectURI), callback.scheme == "http", callback.host == "127.0.0.1",
              callback.port != nil, callback.path == "/auth/callback", callback.query == nil, callback.fragment == nil,
              callback.user == nil, callback.password == nil else { throw PlainError("Invalid local sign-in callback.") }
        var url = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        var items = ["client_id": registration?.clientID ?? "dynamic_agent_client", "ext_agent_host_id": hostID,
                     "response_type": "code", "redirect_uri": redirectURI,
                     "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                     "resource": ChatGPTAPI.resource, "state": state, "nonce": nonce,
                     "code_challenge_method": "S256", "code_challenge": challenge]
        if let registration {
            if !registration.idToken.isEmpty { items["id_token_hint"] = registration.idToken }
            if !registration.email.isEmpty { items["login_hint"] = registration.email }
        } else { items["agent_name_hint"] = "Plain Things" }
        if requestConsent { items["prompt"] = "consent" }
        url.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }
    public func callback(_ target: String) throws -> (code: String, clientID: String) {
        guard target.hasPrefix("/auth/callback?"), !target.contains("#"),
              let url = URLComponents(string: "http://127.0.0.1" + target), url.path == "/auth/callback" else { throw PlainError("Unexpected sign-in callback path.") }
        var values: [String: String] = [:]
        for item in url.queryItems ?? [] {
            guard values[item.name] == nil, let value = item.value else { throw PlainError("Invalid duplicate or empty sign-in callback parameter.") }
            values[item.name] = value
        }
        guard values["state"] == state else { throw PlainError("Sign-in state did not match. Start sign-in again.") }
        if let issuer = values["iss"], issuer != ChatGPTAPI.issuer { throw PlainError("Sign-in issuer did not match.") }
        if values["error"] != nil { throw PlainError("ChatGPT sign-in was declined or could not be completed. Your previous connection was kept.") }
        guard let code = values["code"], !code.isEmpty else { throw PlainError("Sign-in did not return an authorization code.") }
        let clientID = values["client_id"] ?? registration?.clientID ?? ""
        guard !clientID.isEmpty, clientID != "dynamic_agent_client",
              registration == nil || registration?.clientID == clientID else { throw PlainError("Sign-in did not return the expected client registration.") }
        return (code, clientID)
    }
}

public struct ChatGPTTokenResponse: Decodable, Sendable {
    public var access_token: String
    public var refresh_token: String?
    public var id_token: String?
    public var token_type: String
    public var expires_in: Double
    public var scope: String?
}

public struct ChatGPTAuthFailure: LocalizedError, Sendable {
    public let status: Int
    public let code: String
    public var requestID: String? = nil
    public var bodyShape: String = "unknown"
    public static func response(status: Int, data: Data, requestID: String?) -> Self {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let nested = json?["error"] as? [String: Any]
        let raw = (json?["error"] as? String) ?? (nested?["code"] as? String) ?? ""
        let safe = raw.count <= 128 && raw.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } ? raw : ""
        return Self(status: status, code: safe, requestID: requestID, bodyShape: nested != nil ? "error-object" : json?["detail"] != nil ? "detail" : json?["error"] != nil ? "error-string" : "other")
    }
    public var terminalRefresh: Bool {
        ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(code)
    }
    public var errorDescription: String? {
        if terminalRefresh { return "Your ChatGPT session expired or was revoked. Sign in again; your buffers were kept." }
        switch status {
        case 401: return "ChatGPT authentication was not accepted. Sign in again or check the selected account."
        case 403: return "ChatGPT access is unavailable for this account, workspace, region or integration. No API-key fallback was used."
        case 429: return "ChatGPT usage limit reached. Review Manage usage in ChatGPT settings. No API-key fallback was used."
        case 500...599: return "ChatGPT is temporarily unavailable. Your saved connection was kept; try again later."
        default: return "ChatGPT could not complete this request (HTTP \(status)). No billing fallback was used."
        }
    }
}

/// The credential-bearing transport never follows redirects or persists responses/cookies.
private final class ChatGPTRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

public struct ChatGPTAPI: Sendable {
    public static let issuer = "https://auth.openai.com"
    public static let resource = "https://api.openai.com/v1"
    private let session: URLSession
    public init(session: URLSession? = nil) {
        self.session = session ?? Self.secureSession()
    }
    public static func secureSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil; config.urlCache = nil; config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: ChatGPTRedirectPolicy(), delegateQueue: nil)
    }
    public static func formRequest(endpoint: String, fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: issuer + endpoint)!); request.httpMethod = "POST"; request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(fields.sorted { $0.key < $1.key }.map {
            $0.key.addingPercentEncoding(withAllowedCharacters: allowed)! + "=" + $0.value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&").utf8)
        return request
    }
    public func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await PrivateHTTP.data(for: request, session: session, limit: 2_097_152)
        try Task.checkCancellation()
        guard data.count <= 2_097_152, let response = response as? HTTPURLResponse else { throw PlainError("Invalid or oversized ChatGPT response.") }
        guard (200..<300).contains(response.statusCode) else {
            throw ChatGPTAuthFailure.response(status: response.statusCode, data: data, requestID: response.value(forHTTPHeaderField: "x-request-id"))
        }
        return data
    }
    public func exchange(_ attempt: ChatGPTAuthorization, target: String) async throws -> ChatGPTRegistration {
        let callback = try attempt.callback(target)
        let request = Self.formRequest(endpoint: "/api/accounts/oauth/token", fields: ["grant_type": "authorization_code",
            "client_id": callback.clientID, "code": callback.code, "code_verifier": attempt.verifier,
            "redirect_uri": attempt.redirectURI, "resource": Self.resource])
        let tokens = try JSONDecoder().decode(ChatGPTTokenResponse.self, from: await data(request))
        guard let idToken = tokens.id_token else { throw PlainError("ChatGPT sign-in returned no ID token.") }
        let identity = try await validate(idToken, clientID: callback.clientID, nonce: attempt.nonce, accessToken: tokens.access_token)
        if let previous = attempt.registration, previous.subject != identity.subject { throw PlainError("The signed-in account differs from the selected registration. Add it as a new account instead.") }
        return try Self.registration(tokens, clientID: callback.clientID, identity: identity, previous: attempt.registration)
    }
    public func refresh(_ previous: ChatGPTRegistration) async throws -> ChatGPTRegistration {
        guard !previous.refreshToken.isEmpty else { throw PlainError("Sign in with ChatGPT again to renew your session.") }
        let request = Self.formRequest(endpoint: "/api/accounts/oauth/token", fields: ["grant_type": "refresh_token", "client_id": previous.clientID,
            "refresh_token": previous.refreshToken, "resource": Self.resource])
        let tokens = try JSONDecoder().decode(ChatGPTTokenResponse.self, from: await data(request))
        var identity = ChatGPTIdentity(subject: previous.subject, email: previous.email)
        if let token = tokens.id_token {
            identity = try await validate(token, clientID: previous.clientID, nonce: nil, accessToken: tokens.access_token)
            guard identity.subject == previous.subject else { throw PlainError("ChatGPT refresh returned a different account. Sign in again.") }
        }
        return try Self.registration(tokens, clientID: previous.clientID, identity: identity, previous: previous)
    }
    private static func registration(_ tokens: ChatGPTTokenResponse, clientID: String, identity: ChatGPTIdentity,
                                     previous: ChatGPTRegistration?) throws -> ChatGPTRegistration {
        guard tokens.token_type.lowercased() == "bearer", !tokens.access_token.isEmpty,
              tokens.expires_in.isFinite, tokens.expires_in > 0, tokens.expires_in <= 31_536_000 else { throw PlainError("ChatGPT returned an invalid token set.") }
        return ChatGPTRegistration(clientID: clientID, subject: identity.subject, email: identity.email,
            accessToken: tokens.access_token, refreshToken: tokens.refresh_token ?? previous?.refreshToken ?? "",
            idToken: tokens.id_token ?? previous?.idToken ?? "", expiresAt: Date().addingTimeInterval(tokens.expires_in),
            scopes: tokens.scope.map { $0.split(separator: " ").map(String.init) } ?? previous?.scopes ?? [], model: previous?.model ?? "")
    }
    public func revoke(_ registration: ChatGPTRegistration) async throws {
        guard !registration.refreshToken.isEmpty else { return }
        _ = try await data(Self.formRequest(endpoint: "/api/accounts/oauth/revoke", fields: ["client_id": registration.clientID,
            "token": registration.refreshToken, "token_type_hint": "refresh_token"]))
    }
    public func models(accessToken: String) async throws -> [ChatGPTModel] {
        var request = URLRequest(url: URL(string: Self.resource + "/models")!); request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return try Self.parseModels(await data(request))
    }
    public static func parseModels(_ data: Data) throws -> [ChatGPTModel] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let list = json["models"] as? [[String: Any]] else { throw PlainError("ChatGPT returned an invalid account model catalog.") }
        var seen = Set<String>()
        return list.compactMap { row in
            guard row["visibility"] as? String == "list", let slug = row["slug"] as? String, !slug.isEmpty,
                  let name = row["display_name"] as? String, !name.isEmpty, seen.insert(slug).inserted else { return nil }
            return ChatGPTModel(slug: slug, displayName: name)
        }
    }
    private func validate(_ token: String, clientID: String, nonce: String?, accessToken: String) async throws -> ChatGPTIdentity {
        let request = URLRequest(url: URL(string: Self.issuer + "/.well-known/jwks.json")!, timeoutInterval: 30)
        return try ChatGPTIDToken.validate(token, jwks: await data(request), clientID: clientID, nonce: nonce, accessToken: accessToken)
    }
}

public struct ChatGPTIdentity: Sendable, Equatable {
    public let subject: String
    public let email: String
}

public enum ChatGPTIDToken {
    public static func validate(_ token: String, jwks: Data, clientID: String, nonce: String?, accessToken: String, now: Date = Date()) throws -> ChatGPTIdentity {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, token.utf8.count < 65_536,
              let headerData = Data(base64URL: String(parts[0])), let payload = Data(base64URL: String(parts[1])),
              let signature = Data(base64URL: String(parts[2])),
              let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any], header["alg"] as? String == "RS256",
              header["crit"] == nil, let kid = header["kid"] as? String,
              let keys = (try JSONSerialization.jsonObject(with: jwks) as? [String: Any])?["keys"] as? [[String: Any]] else { throw PlainError("ChatGPT ID token has an unsupported signature.") }
        let matching = keys.filter { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" && ($0["use"] == nil || $0["use"] as? String == "sig") && ($0["alg"] == nil || $0["alg"] as? String == "RS256") }
        guard matching.count == 1, let n = matching[0]["n"] as? String, let e = matching[0]["e"] as? String,
              let modulus = Data(base64URL: n), (256...1024).contains(modulus.count), let exponent = Data(base64URL: e), !exponent.isEmpty, exponent.count <= 8 else { throw PlainError("ChatGPT signing key was not found or is invalid.") }
        let der = sequence(integer(modulus) + integer(exponent))
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil) else { throw PlainError("ChatGPT ID-token signature verification failed.") }
        guard let claims = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              claims["iss"] as? String == ChatGPTAPI.issuer,
              let sub = claims["sub"] as? String, !sub.isEmpty,
              let exp = claims["exp"] as? Double, exp > now.timeIntervalSince1970,
              let iat = claims["iat"] as? Double, iat <= now.timeIntervalSince1970 + 60,
              (claims["nbf"] as? Double ?? 0) <= now.timeIntervalSince1970 + 60 else { throw PlainError("ChatGPT ID-token identity or expiry validation failed.") }
        let audience = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard audience.contains(clientID), audience.count == 1 || claims["azp"] as? String == clientID,
              claims["azp"] == nil || claims["azp"] as? String == clientID else { throw PlainError("ChatGPT ID-token audience did not match this app registration.") }
        if let nonce, claims["nonce"] as? String != nonce { throw PlainError("ChatGPT ID-token nonce did not match this sign-in.") }
        if let hash = claims["at_hash"] as? String, hash != Data(SHA256.hash(data: Data(accessToken.utf8)).prefix(16)).base64URL { throw PlainError("ChatGPT access-token hash did not match.") }
        return ChatGPTIdentity(subject: sub, email: claims["email"] as? String ?? "")
    }
    private static func length(_ count: Int) -> Data {
        if count < 128 { return Data([UInt8(count)]) }
        var value = count; var bytes: [UInt8] = []
        while value > 0 { bytes.insert(UInt8(value & 255), at: 0); value >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
    private static func integer(_ data: Data) -> Data {
        var data = data; while data.count > 1 && data.first == 0 { data.removeFirst() }
        if let first = data.first, first & 0x80 != 0 { data.insert(0, at: 0) }
        return Data([0x02]) + length(data.count) + data
    }
    private static func sequence(_ data: Data) -> Data { Data([0x30]) + length(data.count) + data }
}

extension Data {
    public var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    public init?(base64URL: String) {
        let base64 = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }
}
