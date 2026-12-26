import CryptoKit
import Foundation

public struct LibraryProtection: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case encrypting, encrypted, decrypting }
    public var version = 1
    public var libraryID: UUID
    public var keyID: UUID
    public var retiringKeyIDs: [UUID]?
    public var requiresAuthentication: Bool
    public var mode: Mode
    public var keyWrappingPublicKey: Data?
    public var wrappedLibraryKey: Data?
    public var recoveryWrappedKey: Data
    public var transitionHashes: [String: String]?
    public var keyCheck: Data = Data()
    public init(
        libraryID: UUID = UUID(), keyID: UUID = UUID(), requiresAuthentication: Bool = false,
        keyWrappingPublicKey: Data? = nil, wrappedLibraryKey: Data? = nil, recoveryWrappedKey: Data,
        mode: Mode = .encrypted
    ) {
        self.libraryID = libraryID
        self.keyID = keyID
        self.requiresAuthentication = requiresAuthentication
        self.keyWrappingPublicKey = keyWrappingPublicKey
        self.wrappedLibraryKey = wrappedLibraryKey
        self.recoveryWrappedKey = recoveryWrappedKey
        self.mode = mode
    }
    public var keychainAccount: String { "buffer-library.\(libraryID.uuidString).\(keyID.uuidString)" }
    public func binding() throws -> Data {
        var copy = self
        copy.keyCheck = Data()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(copy)
    }
    public mutating func authenticate(with key: SymmetricKey) throws {
        keyCheck = try AES.GCM.seal(
            Data("Plain Things protected library v1".utf8), using: key, authenticating: binding()
        ).combined!
    }
    public func validate(with key: SymmetricKey) throws {
        guard (1...2).contains(version), key.bitCount == 256,
            requiresAuthentication == (keyWrappingPublicKey != nil && wrappedLibraryKey != nil),
            mode == .encrypted || transitionHashes != nil
        else {
            throw PlainError(
                "Unsupported or damaged library protection settings. Use your recovery key; no files were changed.")
        }
        let result = try AES.GCM.open(AES.GCM.SealedBox(combined: keyCheck), using: key, authenticating: binding())
        guard result == Data("Plain Things protected library v1".utf8) else {
            throw PlainError("The library key could not be verified.")
        }
    }
}

public enum LibraryCipher {
    private static let magic = Data([0x50, 0x54, 0x42, 0x46, 0, 0, 0, 1])
    public static func isEncrypted(_ data: Data) -> Bool { data.starts(with: magic) }
    public static func seal(_ data: Data, key: SymmetricKey, libraryID: UUID, path: String) throws -> Data {
        magic + (try AES.GCM.seal(data, using: key, authenticating: binding(libraryID, path)).combined!)
    }
    public static func open(_ data: Data, key: SymmetricKey, libraryID: UUID, path: String) throws -> Data {
        guard isEncrypted(data) else {
            throw PlainError("An unencrypted or damaged file was found in the protected library. It was preserved.")
        }
        do {
            return try AES.GCM.open(
                AES.GCM.SealedBox(combined: Data(data.dropFirst(magic.count))), using: key,
                authenticating: binding(libraryID, path))
        } catch { throw PlainError("A protected file failed authentication. Its original bytes were preserved.") }
    }
    private static func binding(_ id: UUID, _ path: String) -> Data {
        Data("PlainThings.buffer.v1\u{0}\(id.uuidString)\u{0}\(path)".utf8)
    }
    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).hexString }
}

public struct LibraryRecoveryKey: Sendable {
    private let material: Data
    public init() { material = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    public init(text: String) throws {
        let parts = text.uppercased().split(whereSeparator: { $0 == "-" || $0.isWhitespace }).map(String.init)
        guard parts.count == 10, parts[0] == "PT1", parts[1...8].allSatisfy({ $0.count == 8 }), parts[9].count == 8
        else {
            throw PlainError("Enter the complete Plain Things recovery key, including PT1 and its final check group.")
        }
        let hex = parts[1...8].joined()
        var data = Data()
        for offset in stride(from: 0, to: hex.count, by: 2) {
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2)
            guard let byte = UInt8(hex[start..<end], radix: 16) else {
                throw PlainError("The recovery key contains an invalid character.")
            }
            data.append(byte)
        }
        guard String(LibraryCipher.digest(data).prefix(8)).uppercased() == parts[9] else {
            throw PlainError("The recovery key check group does not match. Check for a typing error.")
        }
        material = data
    }
    public var text: String {
        let hex = material.map { String(format: "%02X", $0) }.joined()
        let groups = stride(from: 0, to: hex.count, by: 8).map { offset in
            String(hex[hex.index(hex.startIndex, offsetBy: offset)..<hex.index(hex.startIndex, offsetBy: offset + 8)])
        }
        return (["PT1"] + groups + [String(LibraryCipher.digest(material).prefix(8)).uppercased()]).joined(
            separator: "-")
    }
    public func wrap(_ key: SymmetricKey, libraryID: UUID) throws -> Data {
        try AES.GCM.seal(
            key.withUnsafeBytes { Data($0) }, using: SymmetricKey(data: material),
            authenticating: Data("PlainThings.recovery.v1.\(libraryID.uuidString)".utf8)
        ).combined!
    }
    public func unwrap(_ protection: LibraryProtection) throws -> SymmetricKey {
        do {
            let bytes = try AES.GCM.open(
                AES.GCM.SealedBox(combined: protection.recoveryWrappedKey), using: SymmetricKey(data: material),
                authenticating: Data("PlainThings.recovery.v1.\(protection.libraryID.uuidString)".utf8))
            guard bytes.count == 32 else { throw PlainError("Invalid recovered key.") }
            let key = SymmetricKey(data: bytes)
            try protection.validate(with: key)
            return key
        } catch { throw PlainError("That recovery key could not unlock this library. No files or keys were changed.") }
    }
}

extension Sequence where Element == UInt8 {
    var hexString: String {
        let digits = Array("0123456789abcdef".utf8)
        var output = [UInt8]()
        output.reserveCapacity(underestimatedCount * 2)
        for byte in self {
            output.append(digits[Int(byte >> 4)])
            output.append(digits[Int(byte & 15)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
