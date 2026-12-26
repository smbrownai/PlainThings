#if os(macOS)
import AppKit
#else
import Foundation
#endif
import Observation
import PlainThingsCore
import Darwin

/// Keychain stores the complete vault in one item, so token rotation is atomic.
/// A nonblocking advisory lock also prevents refresh races between app processes.
@MainActor final class ChatGPTVaultLock {
    private let descriptor: Int32
    init() throws {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PlainThings", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        descriptor = Darwin.open(root.appendingPathComponent("chatgpt-session.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw PlainError("Could not lock the ChatGPT credential store.") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw PlainError("Another Plain Things instance is updating ChatGPT credentials. Try again shortly.") }
    }
    deinit { flock(descriptor, LOCK_UN); close(descriptor) }
}

@MainActor @Observable final class ChatGPTSession {
    static let shared = ChatGPTSession()
    static let vaultAccount = "chatGPT.localOAuth.v1"
    private(set) var vault = ChatGPTVault()
    private(set) var models: [ChatGPTModel] = []
    private(set) var busy = false
    private(set) var signingIn = false
    var status = ""
    #if os(iOS)
    var browserURL: URL?
    #endif
    var showWelcome = false
    private(set) var loaded = false
    var selected: ChatGPTRegistration? { vault.registrations.first { $0.id == vault.selectedID } }
    var model: String { selected?.model ?? "" }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let api: ChatGPTAPI
    @ObservationIgnored private let read: () throws -> String
    @ObservationIgnored private let write: (String) throws -> Void
    @ObservationIgnored private let acquireLock: () throws -> AnyObject
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var rotationID = UUID()
    @ObservationIgnored private var refreshTask: Task<ChatGPTRegistration, any Error>?
    @ObservationIgnored private var listener: ChatGPTLoopback?
    private(set) var epoch = UUID()
    init(defaults: UserDefaults = .standard, api: ChatGPTAPI = ChatGPTAPI(),
         read: @escaping () throws -> String = { try Keychain.read(account: ChatGPTSession.vaultAccount) },
         write: @escaping (String) throws -> Void = { try Keychain.write($0, account: ChatGPTSession.vaultAccount) },
         acquireLock: @escaping () throws -> AnyObject = { try ChatGPTVaultLock() }) {
        self.defaults = defaults; self.api = api; self.read = read; self.write = write; self.acquireLock = acquireLock
    }
    func load() {
        guard !loaded else { return }; loaded = true
        do { try reload() } catch { status = "Could not load the saved ChatGPT connection. \(error.localizedDescription)" }
    }
    private func reload() throws {
        let value = try read()
        vault = value.isEmpty ? ChatGPTVault() : try JSONDecoder().decode(ChatGPTVault.self, from: Data(value.utf8))
    }
    private func save(_ updated: ChatGPTVault) throws {
        let json = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
        try write(json); vault = updated
    }
    private func upsert(_ registration: ChatGPTRegistration, select: Bool = true) throws {
        var updated = vault
        if let index = updated.registrations.firstIndex(where: { $0.id == registration.id }) {
            guard updated.registrations[index].subject == registration.subject else { throw PlainError("This client registration belongs to another saved account. Your previous connection was kept.") }
            updated.registrations[index] = registration
        }
        else { updated.registrations.append(registration) }
        if select { updated.selectedID = registration.id }
        try save(updated)
    }
    func hostID() throws -> String {
        if let existing = defaults.string(forKey: "chatGPT.hostID"), existing.hasPrefix("urn:uuid:"), UUID(uuidString: String(existing.dropFirst(9))) != nil { return existing }
        let value = "urn:uuid:" + UUID().uuidString.lowercased(); defaults.set(value, forKey: "chatGPT.hostID"); return value
    }
    func signIn(newAccount: Bool = false, requestConsent: Bool = false) {
        guard !busy, refreshTask == nil else { return }; load(); busy = true; signingIn = true; status = "Complete sign-in in your browser. No buffer text is sent during sign-in."
        let previous = newAccount ? nil : selected
        let attemptEpoch = UUID(); epoch = attemptEpoch
        task = Task {
            defer {
                if epoch == attemptEpoch {
                    busy = false; signingIn = false; listener?.cancel(); listener = nil
                    #if os(iOS)
                    browserURL = nil
                    #endif
                    task = nil
                }
            }
            do {
                let host = try hostID()
                let callback = ChatGPTLoopback(); listener = callback
                let uri = try await callback.start()
                let attempt = try ChatGPTAuthorization(redirectURI: uri, registration: previous)
                callback.expectedState = attempt.state
                let url = try attempt.url(hostID: host, requestConsent: requestConsent)
                #if os(macOS)
                guard NSWorkspace.shared.open(url) else { throw PlainError("Could not open the system browser.") }
                #else
                browserURL = url
                #endif
                let target = try await callback.wait(); try Task.checkCancellation()
                let registration = try await api.exchange(attempt, target: target)
                try Task.checkCancellation(); guard epoch == attemptEpoch else { return }
                let lock = try acquireLock(); defer { withExtendedLifetime(lock) {} }
                try reload(); try upsert(registration)
                defaults.set(OpenAIAuthentication.chatGPTPlan.rawValue, forKey: "openAIAuthentication")
                models = []
                status = registration.canUsePlan ? "Signed in. Your selected ChatGPT history is included only when you explicitly send a request." : "Signed in, but ChatGPT plan access was not granted. Enable plan access or explicitly choose an API key."
                if registration.canUsePlan && !defaults.bool(forKey: "chatGPT.planWelcomeShown") { showWelcome = true }
            } catch is CancellationError { if epoch == attemptEpoch { status = "Sign-in cancelled. Your previous connection was kept." } }
            catch { if epoch == attemptEpoch { status = safeMessage(error) } }
            if epoch == attemptEpoch, selected?.canUsePlan == true { await refreshModelsWhileBusy() }
        }
    }
    func acknowledgeWelcome() { defaults.set(true, forKey: "chatGPT.planWelcomeShown"); showWelcome = false }
    func cancelSignIn() {
        epoch = UUID(); task?.cancel(); task = nil; listener?.cancel(); listener = nil
        #if os(iOS)
        browserURL = nil
        #endif
        busy = false; signingIn = false
        status = "Sign-in cancelled. Your previous connection was kept."
    }
    func select(_ id: String) {
        guard !busy, refreshTask == nil, vault.registrations.contains(where: { $0.id == id }) else { return }
        epoch = UUID()
        do {
            let lock = try acquireLock(); defer { withExtendedLifetime(lock) {} }; try reload()
            var updated = vault; updated.selectedID = id; try save(updated); models = []
            status = "Account selected. Existing ChatGPT history will be included only when you explicitly send."
        } catch { status = safeMessage(error) }
    }
    func chooseModel(_ slug: String) {
        guard models.contains(where: { $0.slug == slug }), var registration = selected else { return }
        let id = registration.id
        do {
            let lock = try acquireLock(); defer { withExtendedLifetime(lock) {} }; try reload()
            guard let current = vault.registrations.first(where: { $0.id == id }), vault.selectedID == id else { return }
            registration = current; registration.model = slug; try upsert(registration)
        }
        catch { status = safeMessage(error) }
    }
    func access() async throws -> ChatGPTRegistration {
        load()
        try Task.checkCancellation()
        let requested = selected?.id
        if let refreshTask { return try await refreshTask.value }
        try reload()
        guard requested == selected?.id else { throw CancellationError() }
        guard let selected, !selected.accessToken.isEmpty else { throw PlainError("Continue with ChatGPT in Settings → Connections first.") }
        guard selected.canUsePlan else { throw PlainError("This sign-in did not grant ChatGPT plan access. Enable it in Connections or explicitly select an API key.") }
        if selected.expiresAt.timeIntervalSinceNow > 60 { return selected }
        let refreshID = UUID(); rotationID = refreshID
        let refresh = Task { () throws -> ChatGPTRegistration in
            let lock = try acquireLock(); defer { withExtendedLifetime(lock) {} }
            try reload()
            guard vault.selectedID == selected.id, let current = vault.registrations.first(where: { $0.id == selected.id }), !current.accessToken.isEmpty else { throw PlainError("Sign in with ChatGPT again.") }
            if current.expiresAt.timeIntervalSinceNow > 60 { return current }
            do {
                let renewed = try await api.refresh(current); try Task.checkCancellation()
                try upsert(renewed, select: false)
                guard renewed.canUsePlan else { throw PlainError("ChatGPT plan access is no longer granted. Enable it in Connections.") }
                return renewed
            } catch {
                if let failure = error as? ChatGPTAuthFailure, failure.terminalRefresh {
                    var cleared = current; cleared.clearTokens(); try upsert(cleared, select: false); status = failure.localizedDescription
                }
                throw error
            }
        }
        refreshTask = refresh
        defer { if rotationID == refreshID { refreshTask = nil } }
        return try await refresh.value
    }
    func refreshModels() async {
        guard !busy else { return }; busy = true; defer { busy = false }
        await refreshModelsWhileBusy()
    }
    private func refreshModelsWhileBusy() async {
        let currentEpoch = epoch
        do {
            let registration = try await access()
            let catalog = try await api.models(accessToken: registration.accessToken)
            guard epoch == currentEpoch, selected?.id == registration.id else { return }
            models = catalog
            let lock = try acquireLock(); defer { withExtendedLifetime(lock) {} }; try reload()
            guard var current = selected, current.id == registration.id else { return }
            if !catalog.contains(where: { $0.slug == current.model }) { current.model = catalog.first?.slug ?? ""; try upsert(current) }
            status = catalog.isEmpty ? "No eligible ChatGPT models are available for this account." : "ChatGPT connection verified; \(catalog.count) models available. No buffer text was sent."
        } catch { if epoch == currentEpoch { status = safeMessage(error) } }
    }
    func signOut() async {
        if let pending = refreshTask { _ = try? await pending.value }
        guard !busy, let selected else { return }; busy = true; defer { busy = false }
        epoch = UUID()
        do {
            let lock = try acquireLock(); defer { withExtendedLifetime(lock) {} }; try reload()
            guard var current = vault.registrations.first(where: { $0.id == selected.id }) else { return }
            var revoked = false
            for attempt in 0..<2 {
                do { try await api.revoke(current); revoked = true; break }
                catch { if attempt == 0 { try? await Task.sleep(for: .milliseconds(500)) } }
            }
            current.clearTokens(); try upsert(current, select: false); models = []
            status = revoked ? "Signed out. This account registration is retained for your next sign-in." : "Signed out locally. Remote revocation was not confirmed; disconnect Plain Things in ChatGPT Settings → Usage."
        } catch { status = safeMessage(error) }
    }
    private func safeMessage(_ error: any Error) -> String {
        if let error = error as? PlainError { return error.localizedDescription }
        if let error = error as? ChatGPTAuthFailure { return error.localizedDescription }
        if error is CancellationError { return "ChatGPT request cancelled." }
        if error is URLError { return "Could not connect to ChatGPT. Check your network and try again. Your previous connection was kept." }
        return "ChatGPT returned an unexpected response or the credential store is unavailable. Your buffers were kept."
    }
}
