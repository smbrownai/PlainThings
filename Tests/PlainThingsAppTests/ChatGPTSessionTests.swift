import XCTest
import SwiftUI
import PlainThingsCore
#if os(macOS)
import AppKit
@testable import PlainThings
#else
@testable import PlainThingsPad
#endif

private final class ChatGPTFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var replies: [(Int, Data)] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static func configure(_ replies: [(Int, String)]) {
        lock.withLock { Self.replies = replies.map { ($0.0, Data($0.1.utf8)) }; requests = [] }
    }
    static var recorded: [URLRequest] { lock.withLock { requests } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open(); defer { stream.close() }; var data = Data(); var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count)) }
            captured.httpBody = data
        }
        let reply = Self.lock.withLock { Self.requests.append(captured); return Self.replies.isEmpty ? (500, Data()) : Self.replies.removeFirst() }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.1); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor final class ChatGPTSessionTests: XCTestCase {
    private final class VaultBox { var json: String; init(_ vault: ChatGPTVault) throws { json = String(decoding: try JSONEncoder().encode(vault), as: UTF8.self) } }
    private func account(_ id: String = "oaiapp_first", expiry: Date = Date().addingTimeInterval(3600)) -> ChatGPTRegistration {
        ChatGPTRegistration(clientID: id, subject: "fixture-\(id)", email: "fixture@example.invalid", accessToken: "synthetic-access-\(id)", refreshToken: "synthetic-refresh-\(id)", idToken: "synthetic-id-\(id)", expiresAt: expiry, scopes: ["resource.invoke", "chatgpt.tokens.use.direct"], model: "fixture-model")
    }
    private func fixture(_ accounts: [ChatGPTRegistration]) throws -> (ChatGPTSession, UserDefaults, VaultBox) {
        let name = "PlainThingsChatGPT.\(UUID())"; let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        var vault = ChatGPTVault(); vault.registrations = accounts; vault.selectedID = accounts.first?.id
        let box = try VaultBox(vault)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ChatGPTFixtureProtocol.self]
        let api = ChatGPTAPI(session: URLSession(configuration: config))
        let session = ChatGPTSession(defaults: defaults, api: api, read: { box.json }, write: { box.json = $0 }, acquireLock: { NSObject() })
        session.load(); return (session, defaults, box)
    }
    func testCancellingSignInPreservesAccountAndStoredVault() throws {
        let (session, _, box) = try fixture([account()])
        let original = box.json, selected = try XCTUnwrap(session.selected?.id)
        let epoch = session.epoch
        #if os(iOS)
        session.browserURL = URL(string: "https://example.invalid")
        #endif
        session.cancelSignIn()
        #if os(iOS)
        XCTAssertNil(session.browserURL)
        #endif
        XCTAssertNotEqual(epoch, session.epoch)
        XCTAssertFalse(session.busy || session.signingIn)
        XCTAssertEqual(session.selected?.id, selected)
        XCTAssertTrue(box.json == original)
        XCTAssertEqual(ChatGPTSession.vaultAccount, "chatGPT.localOAuth.v1")
    }

    func testHostIdentityStableAndVaultRoundTripDoesNotPutSecretsInPreferences() throws {
        let (session, defaults, box) = try fixture([account()])
        let host = try session.hostID(); XCTAssertEqual(try session.hostID(), host); XCTAssertTrue(host.hasPrefix("urn:uuid:"))
        let json = String(describing: defaults.dictionaryRepresentation())
        XCTAssertFalse(json.contains("synthetic-access")); XCTAssertFalse(json.contains("synthetic-refresh")); XCTAssertFalse(json.contains("synthetic-id"))
        let reloaded = ChatGPTSession(defaults: defaults, read: { box.json }, write: { box.json = $0 }, acquireLock: { NSObject() })
        reloaded.load(); XCTAssertEqual(reloaded.selected, session.selected)
        XCTAssertEqual(reloaded.selected?.model, "fixture-model")
    }
    func testRefreshIsSerializedAndAtomicallyStoresRotation() async throws {
        let first = account(expiry: .distantPast); let second = account("oaiapp_second")
        let (session, _, box) = try fixture([first, second])
        ChatGPTFixtureProtocol.configure([(200, #"{"access_token":"rotated-access","refresh_token":"rotated-refresh","token_type":"Bearer","expires_in":3600}"#)])
        async let left = session.access(); async let right = session.access()
        let (one, two) = try await (left, right)
        XCTAssertEqual(one.accessToken, "rotated-access"); XCTAssertEqual(two.refreshToken, "rotated-refresh")
        XCTAssertEqual(ChatGPTFixtureProtocol.recorded.count, 1)
        let saved = try JSONDecoder().decode(ChatGPTVault.self, from: Data(box.json.utf8))
        XCTAssertEqual(saved.registrations.first?.refreshToken, "rotated-refresh"); XCTAssertEqual(saved.registrations.last, second)
        XCTAssertTrue(one.canUsePlan, "Refresh without scope retains the grant")
        let body = try XCTUnwrap(ChatGPTFixtureProtocol.recorded.first?.httpBody)
        let fields = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(fields.contains("grant_type=refresh_token")); XCTAssertTrue(fields.contains("client_id=oaiapp_first")); XCTAssertFalse(fields.contains("scope=")); XCTAssertFalse(fields.contains("dynamic_agent_client"))
    }
    func testTerminalRefreshClearsTokensAndTransientFailurePreservesThem() async throws {
        for (status, body, cleared) in [(400, #"{"error":"invalid_grant"}"#, true), (503, #"{"detail":"unavailable"}"#, false)] {
            let (session, _, _) = try fixture([account(expiry: .distantPast)])
            ChatGPTFixtureProtocol.configure([(status, body)])
            do { _ = try await session.access(); XCTFail("Expected failure") } catch {}
            XCTAssertEqual(session.selected?.accessToken.isEmpty, cleared)
            XCTAssertEqual(session.selected?.refreshToken.isEmpty, cleared)
            XCTAssertEqual(session.selected?.clientID, "oaiapp_first")
            XCTAssertEqual(ChatGPTFixtureProtocol.recorded.count, 1)
        }
    }
    func testAccountModelCatalogIsIsolatedAndSelectionPersists() async throws {
        let (session, _, box) = try fixture([account(), account("oaiapp_second")])
        ChatGPTFixtureProtocol.configure([(200, #"{"models":[{"slug":"new-model","display_name":"Visible model","visibility":"list"}]}"#)])
        await session.refreshModels(); XCTAssertEqual(session.model, "new-model")
        XCTAssertEqual(session.models.map(\.slug), ["new-model"])
        session.chooseModel("unknown"); XCTAssertEqual(session.model, "new-model")
        session.select("oaiapp_second"); XCTAssertTrue(session.models.isEmpty); XCTAssertEqual(session.model, "fixture-model")
        XCTAssertTrue(session.status.contains("explicitly send")); XCTAssertEqual(ChatGPTFixtureProtocol.recorded.count, 1)
        let saved = try JSONDecoder().decode(ChatGPTVault.self, from: Data(box.json.utf8))
        XCTAssertEqual(saved.selectedID, "oaiapp_second"); XCTAssertEqual(saved.registrations.first?.model, "new-model")
        XCTAssertTrue(ChatGPTFixtureProtocol.recorded[0].value(forHTTPHeaderField: "Authorization")!.contains("oaiapp_first"))
    }
    func testSignOutRevokesSelectedRegistrationAndRetainsOthersWithoutBillingFallback() async throws {
        let other = account("oaiapp_second"); let (session, defaults, _) = try fixture([account(), other])
        defaults.set(OpenAIAuthentication.chatGPTPlan.rawValue, forKey: "openAIAuthentication")
        ChatGPTFixtureProtocol.configure([(200, "")]); await session.signOut()
        XCTAssertTrue(session.selected?.accessToken.isEmpty == true); XCTAssertTrue(session.selected?.idToken.isEmpty == true)
        XCTAssertEqual(session.vault.registrations.last, other); XCTAssertEqual(session.selected?.clientID, "oaiapp_first")
        XCTAssertEqual(defaults.string(forKey: "openAIAuthentication"), OpenAIAuthentication.chatGPTPlan.rawValue)
        XCTAssertEqual(ChatGPTFixtureProtocol.recorded.first?.url?.path, "/api/accounts/oauth/revoke")
        XCTAssertTrue(String(decoding: try XCTUnwrap(ChatGPTFixtureProtocol.recorded.first?.httpBody), as: UTF8.self).contains("token_type_hint=refresh_token"))
    }
    func testUnconfirmedRevocationIsHonestAndClearsLocalTokens() async throws {
        let (session, _, _) = try fixture([account()])
        ChatGPTFixtureProtocol.configure([(503, ""), (503, "")]); await session.signOut()
        XCTAssertTrue(session.status.contains("Remote revocation was not confirmed")); XCTAssertTrue(session.selected?.accessToken.isEmpty == true)
        XCTAssertEqual(ChatGPTFixtureProtocol.recorded.count, 2)
    }
    func testScopeDenialAndMissingAccountNeverCallNetwork() async throws {
        var denied = account(); denied.scopes = ["openid"]
        for accounts in [[denied], []] {
            let (session, _, _) = try fixture(accounts); ChatGPTFixtureProtocol.configure([])
            do { _ = try await session.access(); XCTFail("Expected no permission") } catch {}
            XCTAssertTrue(ChatGPTFixtureProtocol.recorded.isEmpty)
        }
    }
    func testLoopbackChecksHTTPHostPathAndCancellation() async throws {
        XCTAssertEqual(ChatGPTLoopback.target(header: "GET /auth/callback?state=fixture HTTP/1.1\r\nHost: 127.0.0.1:12345", port: 12345), "/auth/callback?state=fixture")
        for header in ["POST /auth/callback?state=fixture HTTP/1.1\r\nHost: 127.0.0.1:12345", "GET /auth/callback?state=fixture HTTP/1.1\r\nHost: attacker.invalid:12345", "GET http://attacker.invalid/auth/callback?state=fixture HTTP/1.1\r\nHost: 127.0.0.1:12345", "GET /callback?state=fixture HTTP/1.1\r\nHost: 127.0.0.1:12345"] {
            XCTAssertNil(ChatGPTLoopback.target(header: header, port: 12345))
        }
        let server = ChatGPTLoopback(); let uri = try await server.start()
        server.expectedState = "synthetic"
        let (_, rejected) = try await URLSession.shared.data(from: URL(string: uri + "?state=wrong&code=wrong")!)
        XCTAssertNotEqual((rejected as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(URL(string: uri)?.host, "127.0.0.1")
        async let response = URLSession.shared.data(from: URL(string: uri + "?state=synthetic&code=synthetic&client_id=oaiapp_fixture")!)
        let target = try await server.wait(); XCTAssertTrue(target.contains("state=synthetic"))
        let (body, status) = try await response
        XCTAssertEqual((status as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("code=synthetic"))
        let cancelled = ChatGPTLoopback(); _ = try await cancelled.start(); cancelled.cancel()
        do { _ = try await cancelled.wait(); XCTFail("Expected cancellation") } catch is CancellationError {} catch { XCTFail("Unexpected error") }
    }
    #if os(macOS)
    func testPlanChatTransformApplyUndoAndMissingScopePreserveContextAndDraft() async throws {
        _ = NSApplication.shared
        let (session, defaults, _) = try fixture([account()]); defaults.set(OpenAIAuthentication.chatGPTPlan.rawValue, forKey: "openAIAuthentication")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsPlanModel-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var captured: [AIRequest] = []; var apiReads = 0
        let model = AppModel(root: root, defaults: defaults, credentialProvider: { _ in apiReads += 1; throw PlainError("API key must not be read") }, responseStream: { input in
            captured.append(input); return AsyncThrowingStream { $0.yield(.text("RESULT")); $0.yield(.completed); $0.finish() }
        }, chatGPT: session)
        await model.load(); let id = try XCTUnwrap(model.selectedID); model.textChanged(id, text: "alpha beta gamma")
        model.selections[id] = NSRange(location: 6, length: 4); model.aiPrompt = "Rewrite"
        model.send(prompt: "Rewrite", context: .selection, transform: true)
        for _ in 0..<100 where model.activeRequest != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(model.error); XCTAssertEqual(apiReads, 0); XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured[0].openAIAuthentication, .chatGPTPlan); XCTAssertEqual(captured[0].key, "synthetic-access-oaiapp_first")
        XCTAssertTrue(captured[0].messages.last!.text.contains("\nbeta\n")); XCTAssertFalse(captured[0].messages.last!.text.contains("alpha"))
        XCTAssertEqual(model.current?.text, "alpha beta gamma"); XCTAssertEqual(model.aiPrompt, "")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400)); let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        editor.undoManager?.removeAllActions()
        model.apply(try XCTUnwrap(model.current?.messages.last), action: .selection); coordinator.render(try XCTUnwrap(model.current), in: container)
        XCTAssertEqual(editor.string, "alpha RESULT gamma"); editor.undoManager?.undo(); XCTAssertEqual(model.current?.text, "alpha beta gamma")
        model.send(prompt: "Say OK", context: .none)
        for _ in 0..<100 where model.activeRequest != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(captured.count, 2); XCTAssertEqual(captured[1].messages.filter { $0.complete }.count, 3)
        await model.clearHistory(id); XCTAssertTrue(model.current?.messages.isEmpty == true)
        _ = await model.flush()
    }
    func testPlanWelcomeIsShownOnceAndSettingsRenderBothThemesAtMinimumWidth() async throws {
        _ = NSApplication.shared
        let (session, defaults, _) = try fixture([account()]); session.showWelcome = true; session.acknowledgeWelcome()
        XCTAssertTrue(defaults.bool(forKey: "chatGPT.planWelcomeShown")); XCTAssertFalse(session.showWelcome)
        ChatGPTFixtureProtocol.configure([(200, #"{"models":[{"slug":"fixture-model","display_name":"A long account-visible model choice","visibility":"list"}]}"#)])
        await session.refreshModels()
        for (theme, scheme, name, width) in [(NSAppearance.Name.aqua, ColorScheme.light, "light", 416.0), (.darkAqua, .dark, "dark", 416.0), (.aqua, .light, "light-normal", 860.0), (.darkAqua, .dark, "dark-normal", 860.0)] {
            let view = NSHostingView(rootView: ChatGPTConnectionView(session: session).padding(20).frame(width: width)
                .background(Color(nsColor: WorkspacePalette.editor)).defaultAppStorage(defaults).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: theme); window.contentView = view
            view.frame = NSRect(x: 0, y: 0, width: width, height: 720); view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertLessThanOrEqual(view.fittingSize.width, width + 0.5)
            if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"], let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output).appendingPathComponent("chatgpt-\(name).png"))
            }
            window.close()
        }
    }
    #endif
}
