import CryptoKit
import Foundation
import LocalAuthentication
import PlainThingsCore
import Security

@MainActor protocol LibraryKeyProvider: AnyObject {
    var authenticationAvailable: Bool { get }
    func prepare(key: SymmetricKey, protection: LibraryProtection, requireAuthentication: Bool) async throws
        -> LibraryProtection
    func read(_ protection: LibraryProtection) async throws -> SymmetricKey
    func remove(_ protection: LibraryProtection) throws
    func cancel()
}

@MainActor final class SystemLibraryKeys: LibraryKeyProvider {
    private var context: LAContext?
    var authenticationAvailable: Bool {
        let context = LAContext()
        return SecureEnclave.isAvailable && context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }
    private func authenticatedContext(_ reason: String) async throws -> LAContext {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        self.context = context
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            throw PlainError(
                "Mac authentication is unavailable. Use your recovery key if the local protector cannot be used.")
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
                throw PlainError("Authentication did not complete.")
            }
            try Task.checkCancellation()
            return context
        } catch {
            context.invalidate()
            self.context = nil
            throw PlainError("Authentication was cancelled or unavailable. Buffers remain protected.")
        }
    }
    private func wrappingKey(_ secret: SharedSecret, id: UUID) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(id.uuidString.utf8),
            sharedInfo: Data("PlainThings.enclave.library-key.v1".utf8), outputByteCount: 32)
    }
    func prepare(key: SymmetricKey, protection: LibraryProtection, requireAuthentication: Bool) async throws
        -> LibraryProtection
    {
        var value = protection
        value.keyID = UUID()
        value.requiresAuthentication = requireAuthentication
        value.keyWrappingPublicKey = nil
        value.wrappedLibraryKey = nil
        if requireAuthentication {
            guard SecureEnclave.isAvailable else {
                throw PlainError(
                    "This Mac has no available Secure Enclave. Authentication protection cannot be enabled or silently downgraded."
                )
            }
            let context: LAContext
            if let authenticated = self.context {
                context = authenticated
            } else {
                context = try await authenticatedContext("Protect your Plain Things encryption key")
            }
            guard
                let access = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil)
            else { throw PlainError("Could not create native key access controls.") }
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                accessControl: access, authenticationContext: context)
            let ephemeral = P256.KeyAgreement.PrivateKey()
            let wrap = wrappingKey(
                try ephemeral.sharedSecretFromKeyAgreement(with: enclave.publicKey), id: value.libraryID)
            value.keyWrappingPublicKey = ephemeral.publicKey.x963Representation
            value.wrappedLibraryKey = try AES.GCM.seal(
                key.withUnsafeBytes { Data($0) }, using: wrap, authenticating: Data(value.libraryID.uuidString.utf8)
            ).combined!
            // Test a real enclave private-key operation before committing protection.
            let rebuilt = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                dataRepresentation: enclave.dataRepresentation, authenticationContext: context)
            let check = wrappingKey(
                try rebuilt.sharedSecretFromKeyAgreement(with: ephemeral.publicKey), id: value.libraryID)
            let bytes = try AES.GCM.open(
                AES.GCM.SealedBox(combined: value.wrappedLibraryKey!), using: check,
                authenticating: Data(value.libraryID.uuidString.utf8))
            guard bytes == key.withUnsafeBytes({ Data($0) }) else {
                throw PlainError("Native key protection verification failed.")
            }
            try Task.checkCancellation()
            try Keychain.write(enclave.dataRepresentation.base64EncodedString(), account: value.keychainAccount)
        } else {
            try Keychain.write(key.withUnsafeBytes { Data($0) }.base64EncodedString(), account: value.keychainAccount)
        }
        try value.authenticate(with: key)
        return value
    }
    func read(_ protection: LibraryProtection) async throws -> SymmetricKey {
        if protection.requiresAuthentication {
            guard SecureEnclave.isAvailable else {
                throw PlainError(
                    "The Secure Enclave protector is unavailable. Use your recovery key; no automatic fallback is allowed."
                )
            }
            let context = try await authenticatedContext("Unlock your Plain Things buffers")
            let stored = try Keychain.read(account: protection.keychainAccount)
            guard let blob = Data(base64Encoded: stored), !blob.isEmpty,
                let publicBytes = protection.keyWrappingPublicKey, let wrapped = protection.wrappedLibraryKey
            else { throw PlainError("The local library key is missing. Use your recovery key.") }
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                dataRepresentation: blob, authenticationContext: context)
            let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: publicBytes)
            let wrap = wrappingKey(try enclave.sharedSecretFromKeyAgreement(with: publicKey), id: protection.libraryID)
            let bytes = try AES.GCM.open(
                AES.GCM.SealedBox(combined: wrapped), using: wrap,
                authenticating: Data(protection.libraryID.uuidString.utf8))
            guard bytes.count == 32 else {
                throw PlainError("The local key protector returned an invalid library key.")
            }
            let key = SymmetricKey(data: bytes)
            try protection.validate(with: key)
            return key
        }
        let stored: String
        do { stored = try Keychain.read(account: protection.keychainAccount, allowUserInteraction: false) } catch {
            throw PlainError(
                "The local encryption key is unavailable without Keychain interaction. Unlock your Mac’s Keychain or use your recovery key, then retry."
            )
        }
        guard let data = Data(base64Encoded: stored), data.count == 32 else {
            throw PlainError("The local library key is missing. Use your recovery key.")
        }
        let key = SymmetricKey(data: data)
        try protection.validate(with: key)
        return key
    }
    func remove(_ protection: LibraryProtection) throws { try Keychain.remove(account: protection.keychainAccount) }
    func cancel() {
        context?.invalidate()
        context = nil
    }
}
