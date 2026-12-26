import XCTest
import AppKit
import CryptoKit
import PlainThingsCore
@testable import PlainThings

/// Explicit, phased checks. Never stores token material in reports or test output.
private final class LifecycleHTTPRecorder: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [URLSessionTask] = []
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.withLock { tasks.append(task) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func count(_ path: String, status: Int? = nil) -> Int {
        lock.withLock { tasks.filter { $0.originalRequest?.url?.path == path && (status == nil || ($0.response as? HTTPURLResponse)?.statusCode == status) }.count }
    }
}

@MainActor final class LiveChatGPTLifecycleTests: XCTestCase {
    private func require(_ condition: Bool, _ description: String) throws {
        guard condition else { throw PlainError(description) }
    }
    private func fingerprint(_ client: String) -> String {
        SHA256.hash(data: Data(client.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func vault() throws -> ChatGPTVault {
        let value = try Keychain.read(account: ChatGPTSession.vaultAccount)
        guard !value.isEmpty else { throw PlainError("No saved ChatGPT registration exists.") }
        return try JSONDecoder().decode(ChatGPTVault.self, from: Data(value.utf8))
    }
    private func report(_ value: [String: Any], phase: String, directory: URL) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("\(phase).json"), options: .atomic)
    }
    func testLiveChatGPTLifecyclePhase() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["PLAINTHINGS_LIVE_CHATGPT_LIFECYCLE"] == "user-approved" else {
            throw XCTSkip("Requires explicit live refresh/switch/sign-out authorization and browser participation.")
        }
        guard let phase = environment["PLAINTHINGS_CHATGPT_PHASE"], ["refresh", "switch", "signout", "reauth", "cleanup"].contains(phase),
              let path = environment["PLAINTHINGS_VERIFICATION_OUTPUT"] else { throw PlainError("A lifecycle phase and evidence directory are required.") }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.plainthings.mac").isEmpty,
                    "Quit Plain Things first so it cannot retain stale rotating credentials.")
        let production = UserDefaults(suiteName: "com.plainthings.mac")!
        let initial = try vault()
        guard let original = initial.registrations.first(where: { $0.id == initial.selectedID }) else { throw PlainError("Choose a saved ChatGPT registration first.") }
        let host = production.string(forKey: "chatGPT.hostID")
        let originalMode = production.string(forKey: "openAIAuthentication")
        let recorder = LifecycleHTTPRecorder()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil; configuration.httpShouldSetCookies = false
        let transport = URLSession(configuration: configuration, delegate: recorder, delegateQueue: nil)
        defer { transport.invalidateAndCancel() }
        let api = ChatGPTAPI(session: transport)
        var forceDue = phase == "refresh"
        var writes = 0
        let session = ChatGPTSession(defaults: production, api: api, read: {
            let raw = try Keychain.read(account: ChatGPTSession.vaultAccount)
            guard forceDue else { return raw }
            var due = try JSONDecoder().decode(ChatGPTVault.self, from: Data(raw.utf8))
            if let index = due.registrations.firstIndex(where: { $0.id == due.selectedID }) { due.registrations[index].expiresAt = .distantPast }
            return String(decoding: try JSONEncoder().encode(due), as: UTF8.self)
        }, write: { raw in
            try Keychain.write(raw, account: ChatGPTSession.vaultAccount); writes += 1; forceDue = false
        })
        session.load()
        do {
            switch phase {
            case "refresh":
                try require(!original.refreshToken.isEmpty && original.canUsePlan, "The selected account needs a renewable plan-enabled session.")
                async let left = session.access(); async let right = session.access()
                let (first, second) = try await (left, right)
                try require(first.accessToken == second.accessToken && first.refreshToken == second.refreshToken, "Concurrent refresh callers did not receive the same replacement.")
                try require(first.clientID == original.clientID && first.subject == original.subject && first.model == original.model, "Refresh changed the registration identity or selected model.")
                try require(first.canUsePlan && first.expiresAt > Date(), "Refresh did not return a valid plan session.")
                let stored = try vault()
                try require(stored.registrations.first(where: { $0.id == original.id }) == first, "Replacement tokens were not persisted atomically to Keychain.")
                try require(stored.registrations.filter { $0.id != original.id } == initial.registrations.filter { $0.id != original.id }, "Refresh changed another registration.")
                let models = try await api.models(accessToken: first.accessToken)
                try require(!models.isEmpty, "The refreshed access token did not retrieve eligible models.")
                try await Task.sleep(for: .milliseconds(50))
                try require(writes == 1 && recorder.count("/api/accounts/oauth/token", status: 200) == 1, "Refresh accounting check: writes=\(writes), successful exchanges=\(recorder.count("/api/accounts/oauth/token", status: 200)).")
                try require(host == production.string(forKey: "chatGPT.hostID") && originalMode == production.string(forKey: "openAIAuthentication"), "Refresh changed host identity or billing mode.")
                try report(["phase": phase, "status": "passed", "real_refresh_exchange": true, "expiry_trigger": "in-memory due-date override; no clock or persisted-expiry change", "concurrent_callers": 2, "successful_refresh_requests": 1,
                    "atomic_keychain_writes": writes, "access_token_replaced": first.accessToken != original.accessToken,
                    "refresh_token_rotated": first.refreshToken != original.refreshToken, "identity_host_model_billing_preserved": true,
                    "refreshed_token_model_catalog": "passed", "original_client_digest": fingerprint(original.clientID),
                    "registration_count": stored.registrations.count, "inference_requests": 0], phase: phase, directory: directory)
            case "switch":
                let accounts = initial.registrations.filter { !$0.accessToken.isEmpty && $0.canUsePlan }
                let baselineData = try Data(contentsOf: directory.appendingPathComponent("refresh.json"))
                let baseline = try JSONSerialization.jsonObject(with: baselineData) as? [String: Any]
                guard let original = accounts.first(where: { fingerprint($0.id) == baseline?["original_client_digest"] as? String }) else { throw PlainError("The original refreshed account is not available.") }
                try require(accounts.count >= 2, "Add a second live registration in the signed app, then quit it before switching checks.")
                guard let alternate = accounts.first(where: { $0.id != original.id }) else { throw PlainError("A distinct saved client registration is required.") }
                session.select(original.id)
                let first = try await session.access()
                let firstModels = try await api.models(accessToken: first.accessToken)
                session.select(alternate.id)
                try require(session.selected?.id == alternate.id && session.models.isEmpty, "Switching did not select the alternate registration and clear the previous model catalog.")
                try require(session.status.contains("explicitly send"), "Account-switch context warning was not retained.")
                await session.refreshModels()
                try require(!session.models.isEmpty && session.models.contains(where: { $0.slug == session.model }), "The alternate registration's model catalog did not load.")
                let second = try await session.access()
                try require(second.id == alternate.id && second.subject == alternate.subject, "The alternate account mapping was not retained.")
                let firstStillSaved = try vault().registrations.first(where: { $0.id == first.id })
                try require(firstStillSaved == first, "Switching overwrote the other registration's token set.")
                session.select(original.id); await session.refreshModels()
                try require(session.selected?.id == original.id && !session.models.isEmpty, "Switching back did not restore the original registration and catalog.")
                let stored = try vault()
                try require(stored.selectedID == original.id && !firstModels.isEmpty, "The active registration choice did not persist.")
                try require(host == production.string(forKey: "chatGPT.hostID") && originalMode == production.string(forKey: "openAIAuthentication"), "Switching changed host identity or billing mode.")
                try report(["phase": phase, "status": "passed", "distinct_client_registrations": true,
                    "different_validated_subjects": first.subject != second.subject, "scope": "two live OAuth registrations; user reports one account/workspace; different-human-account/workspace switching is not established",
                    "alternate_catalog_and_switch_back": "passed", "temporary_client_digest": fingerprint(second.id), "token_sets_isolated": true, "selection_persisted": true,
                    "host_billing_preserved": true, "inference_requests": 0], phase: phase, directory: directory)
            case "signout":
                let current = try await session.access()
                await session.signOut()
                let stored = try vault()
                guard let cleared = stored.registrations.first(where: { $0.id == original.id }) else { throw PlainError("Sign-out lost the saved registration.") }
                try require(cleared.accessToken.isEmpty && cleared.refreshToken.isEmpty && cleared.idToken.isEmpty && cleared.scopes.isEmpty, "Sign-out did not clear the selected registration's tokens and grant.")
                try require(cleared.clientID == current.clientID && cleared.subject == current.subject && cleared.model == current.model, "Sign-out did not retain the registration mapping and model.")
                try require(stored.registrations.filter { $0.id != original.id } == initial.registrations.filter { $0.id != original.id }, "Sign-out modified another registration.")
                try require(!session.status.contains("not confirmed"), "Remote revocation was not confirmed; check status before retrying.")
                try await Task.sleep(for: .milliseconds(50))
                try require(recorder.count("/api/accounts/oauth/revoke", status: 200) == 1, "Sign-out did not complete a successful remote revocation.")
                do { _ = try await session.access(); throw PlainError("Signed-out credentials unexpectedly remained usable locally.") }
                catch let error as PlainError { try require(error.localizedDescription.contains("Continue with ChatGPT"), "Signed-out access did not require a new sign-in.") }
                var rejected = false
                do { _ = try await api.refresh(current) }
                catch let error as ChatGPTAuthFailure { rejected = error.terminalRefresh }
                try require(rejected, "The revoked refresh session was not rejected by the token endpoint.")
                let otherLive = stored.registrations.filter { $0.id != current.id && !$0.accessToken.isEmpty && $0.canUsePlan }
                for other in otherLive {
                    let catalog = try await api.models(accessToken: other.accessToken)
                    try require(!catalog.isEmpty, "Revoking one registration disrupted another registration's model access.")
                }
                try require(host == production.string(forKey: "chatGPT.hostID") && originalMode == production.string(forKey: "openAIAuthentication"), "Sign-out changed host identity or billing mode.")
                try report(["phase": phase, "status": "passed", "remote_revocation_http_200": true, "revoked_refresh_rejected": true,
                    "keychain_tokens_cleared": true, "client_subject_model_host_retained": true, "other_registration_untouched": true,
                    "signed_out_access_requires_signin": true, "other_registration_remote_access": "passed", "billing_preserved_no_fallback": true, "inference_requests": 0,
                    "signed_out_client_digest": fingerprint(original.id)], phase: phase, directory: directory)
            case "reauth":
                let previousData = try Data(contentsOf: directory.appendingPathComponent("signout.json"))
                let previous = try JSONSerialization.jsonObject(with: previousData) as? [String: Any]
                let current = try await session.access()
                try require(previous?["signed_out_client_digest"] as? String == fingerprint(current.id), "Sign-in did not reuse the signed-out client registration.")
                let catalog = try await api.models(accessToken: current.accessToken)
                try require(!catalog.isEmpty && current.canUsePlan && !current.refreshToken.isEmpty && !current.idToken.isEmpty, "Reauthorization did not restore a renewable plan session and model access.")
                let refreshData = try Data(contentsOf: directory.appendingPathComponent("refresh.json"))
                let baseline = try JSONSerialization.jsonObject(with: refreshData) as? [String: Any]
                try require(baseline?["original_client_digest"] as? String == fingerprint(current.id), "The final active registration differs from the original.")
                try report(["phase": phase, "status": "passed", "same_issued_client_reused": true, "renewable_plan_session_restored": true,
                    "model_catalog": "passed", "original_registration_active": true, "inference_requests": 0], phase: phase, directory: directory)
            case "cleanup":
                let switchData = try Data(contentsOf: directory.appendingPathComponent("switch.json"))
                let switchReport = try JSONSerialization.jsonObject(with: switchData) as? [String: Any]
                let refreshData = try Data(contentsOf: directory.appendingPathComponent("refresh.json"))
                let baseline = try JSONSerialization.jsonObject(with: refreshData) as? [String: Any]
                try require(fingerprint(original.id) == baseline?["original_client_digest"] as? String, "Restore the original registration before temporary-registration cleanup.")
                let lock = try ChatGPTVaultLock(); defer { withExtendedLifetime(lock) {} }
                let before = try vault()
                guard let temporary = before.registrations.first(where: { fingerprint($0.id) == switchReport?["temporary_client_digest"] as? String }),
                      temporary.id != original.id else { throw PlainError("The temporary registration could not be identified safely.") }
                try await api.revoke(temporary)
                var cleaned = before; cleaned.registrations.removeAll { $0.id == temporary.id }
                try Keychain.write(String(decoding: try JSONEncoder().encode(cleaned), as: UTF8.self), account: ChatGPTSession.vaultAccount)
                let after = try vault()
                try require(after.registrations == before.registrations.filter { $0.id != temporary.id } && after.selectedID == original.id,
                            "Temporary-registration cleanup changed another saved session.")
                let catalog = try await api.models(accessToken: original.accessToken)
                try require(!catalog.isEmpty, "The original session was not available after cleanup.")
                try await Task.sleep(for: .milliseconds(50))
                try require(recorder.count("/api/accounts/oauth/revoke", status: 200) == 1, "Temporary-session revocation was not confirmed.")
                try report(["phase": phase, "status": "passed", "temporary_session_revoked": true, "temporary_local_registration_removed": true,
                    "original_session_preserved_and_active": true, "original_model_catalog": "passed", "registration_count": after.registrations.count,
                    "inference_requests": 0], phase: phase, directory: directory)
            default: break
            }
        } catch {
            let message: String
            if let error = error as? PlainError { message = error.localizedDescription }
            else if let error = error as? ChatGPTAuthFailure { message = error.localizedDescription }
            else { message = "Network, response validation or credential-store failure; no credentials are included in this report." }
            try? report(["phase": phase, "status": "failed", "message": message, "inference_requests": 0], phase: phase, directory: directory)
            throw PlainError(message)
        }
    }
}

private final class LifecycleRecorderFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class LifecycleRecorderTests: XCTestCase {
    func testAsyncRequestAccountingWithoutLiveCredentials() async throws {
        let recorder = LifecycleHTTPRecorder(); let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LifecycleRecorderFixture.self]
        let session = URLSession(configuration: config, delegate: recorder, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://fixture.invalid/api/accounts/oauth/token")!); request.httpMethod = "POST"
        let (_, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(recorder.count("/api/accounts/oauth/token", status: 200), 1)
    }
}
