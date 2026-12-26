import Foundation
import LocalAuthentication
import PlainThingsCore
import Security

enum Credential: String, CaseIterable, Identifiable {
    case openAI, claude, gemini, grok, githubRepository, githubGist
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openAI: "OpenAI API key"
        case .claude: "Claude API key"
        case .gemini: "Gemini API key"
        case .grok: "Grok API key"
        case .githubRepository: "GitHub repository token"
        case .githubGist: "GitHub Gist token"
        }
    }
    var provider: Provider? {
        switch self {
        case .openAI: .openAI
        case .claude: .claude
        case .gemini: .gemini
        case .grok: .grok
        case .githubRepository, .githubGist: nil
        }
    }
    static func forProvider(_ provider: Provider) throws -> Self {
        guard let credential = allCases.first(where: { $0.provider == provider }) else {
            throw PlainError("Apple On-Device does not use an API credential.")
        }
        return credential
    }
}

enum Keychain {
    private static let service = "com.plainthings.mac.credentials"
    // SwiftPM tests and ad-hoc development builds have no private access group.
    #if PLAINTHINGS_DISTRIBUTION
        private static let useProtection = true
    #else
        private static let useProtection = false
    #endif

    private static func query(account: String, legacy: Bool = false) throws -> [String: Any] {
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        item[kSecUseDataProtectionKeychain as String] = useProtection && !legacy
        if useProtection && !legacy {
            item[kSecAttrSynchronizable as String] = false
            guard let group = Bundle.main.object(forInfoDictionaryKey: "PlainThingsKeychainAccessGroup") as? String,
                  !group.isEmpty else {
                throw PlainError("Distribution Keychain configuration is missing.")
            }
            item[kSecAttrAccessGroup as String] = group
        }
        return item
    }
    static func contains(_ credential: Credential) throws -> Bool {
        for legacy in (useProtection ? [false, true] : [true]) {
            var item = try query(account: credential.rawValue, legacy: legacy)
            item[kSecReturnAttributes as String] = true
            let status = SecItemCopyMatching(item as CFDictionary, nil)
            if status == errSecSuccess { return true }
            guard status == errSecItemNotFound else { throw PlainError("Cannot check the saved credential.") }
        }
        return false
    }
    static func read(_ credential: Credential) throws -> String { try read(account: credential.rawValue) }
    static func read(account: String, allowUserInteraction: Bool = true) throws -> String {
        guard useProtection else { return try fetch(account, legacy: false, interactive: allowUserInteraction) }
        return try readProtected(account: account,
                                 fetch: { try fetch(account, legacy: $0, interactive: allowUserInteraction) },
                                 addCurrent: { try add($0, account: account) },
                                 deleteLegacy: { try delete(account, legacy: true) })
    }

    static func readProtected(account: String, fetch: (_ legacy: Bool) throws -> String,
                              addCurrent: (Data) throws -> Void, deleteLegacy: () throws -> Void) throws -> String {
        var current = try fetch(false)
        if current.isEmpty {
            let old = try fetch(true)
            guard !old.isEmpty else { return "" }
            let data = Data(old.utf8)
            try addCurrent(data)
            current = try fetch(false)
            guard Data(current.utf8) == data else {
                throw PlainError("Credential migration verification failed. The original was kept.")
            }
        }
        if Credential(rawValue: account) != nil {
            // A usable connection credential takes precedence. Retry old-copy cleanup on a later read.
            try? deleteLegacy()
        } else {
            try deleteLegacy()
        }
        return current
    }
    private static func fetch(_ account: String, legacy: Bool, interactive allowUserInteraction: Bool) throws -> String
    {
        var query = try query(account: account, legacy: legacy)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let context: LAContext?
        if !allowUserInteraction {
            let noninteractive = LAContext()
            noninteractive.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = noninteractive
            context = noninteractive
        } else {
            context = nil
        }
        defer { context?.invalidate() }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8)
        else {
            throw PlainError("Keychain could not read the saved credential (\(status)).")
        }
        return value
    }
    static func saveConnection(verifySave: () throws -> Void, deleteLegacy: () throws -> Void) throws -> Bool {
        try verifySave()
        do { try deleteLegacy(); return true }
        catch { return false }
    }
    static func write(_ value: String, for credential: Credential) throws -> Bool {
        let account = credential.rawValue
        let data = Data(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard !data.isEmpty else { throw PlainError("Enter a credential first.") }
        return try saveConnection(verifySave: { try saveVerified(data, account: account) },
                                  deleteLegacy: { if useProtection { try delete(account, legacy: true) } })
    }
    static func write(_ value: String, account: String) throws {
        let data = Data(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        if data.isEmpty {
            try remove(account: account)
            return
        }
        try saveVerified(data, account: account)
        if useProtection { try delete(account, legacy: true) }
    }
    private static func saveVerified(_ data: Data, account: String) throws {
        try put(data, account: account)
        guard try Data(fetch(account, legacy: false, interactive: true).utf8) == data else {
            throw PlainError("Keychain did not verify the saved credential.")
        }
    }
    private static func put(_ data: Data, account: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(try query(account: account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { return try add(data, account: account) }
        guard status == errSecSuccess else {
            throw PlainError("Keychain could not update this credential (\(status)).")
        }
    }
    // Migration must never overwrite a protected item added by another writer.
    private static func add(_ data: Data, account: String) throws {
        var item = try query(account: account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw PlainError("Keychain could not save this credential (\(status)).") }
    }
    static func remove(_ credential: Credential) throws { try remove(account: credential.rawValue) }
    static func remove(account: String) throws {
        if useProtection { try delete(account, legacy: true) }
        try delete(account, legacy: false)
    }
    private static func delete(_ account: String, legacy: Bool) throws {
        let item = try query(account: account, legacy: legacy)
        var removal = item
        let context = LAContext()
        context.interactionNotAllowed = true
        removal[kSecUseAuthenticationContext as String] = context
        defer { context.invalidate() }
        let status = SecItemDelete(removal as CFDictionary)
        let itemName = legacy ? "the older Keychain entry" : "the saved Keychain entry"
        guard status == errSecSuccess || status == errSecItemNotFound else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain operation failed."
            throw PlainError("Could not remove \(itemName). \(reason) (\(status))")
        }
        if status == errSecSuccess, SecItemCopyMatching(item as CFDictionary, nil) != errSecItemNotFound {
            throw PlainError("Could not confirm removal of \(itemName).")
        }
    }
}
