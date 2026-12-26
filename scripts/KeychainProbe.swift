import Foundation
import Security
import PlainThingsCore

// Compile only in the isolated verification bundle, never in the shipped app.
@main struct KeychainProbe {
    static func main() {
        do { try verify() }
        catch { print("FAIL: \(error.localizedDescription)"); exit(1) }
    }

    static func verify() throws {
        guard CommandLine.arguments.count == 3, let id = UUID(uuidString: CommandLine.arguments[2]) else { exit(2) }
        let phase = CommandLine.arguments[1]
        let account = "priority9.synthetic." + id.uuidString
        let value = "fixture-e\u{301}-" + id.uuidString
        func check(_ ok: Bool, _ step: String) throws {
            guard ok else { throw PlainError(step) }
        }
        func item(_ protected: Bool) -> [String: Any] {
            [kSecClass as String:kSecClassGenericPassword,
             kSecAttrService as String:"com.plainthings.mac.credentials",
             kSecAttrAccount as String:account,
             kSecUseDataProtectionKeychain as String:protected]
        }
        func absent(_ protected: Bool) -> Bool {
            SecItemCopyMatching(item(protected) as CFDictionary,nil) == errSecItemNotFound
        }
        func seed() throws {
            var query = item(false)
            query[kSecValueData as String] = Data(value.utf8)
            try check(SecItemAdd(query as CFDictionary,nil) == errSecSuccess,"seed")
        }
        if phase == "seed" { try seed(); print("PASS legacy seed"); return }
        if phase == "cleanup" {
            for backend in [false,true] { SecItemDelete(item(backend) as CFDictionary) }
            try check(absent(false) && absent(true),"cleanup")
            print("PASS cleanup"); return
        }
        guard phase == "verify" else { exit(2) }
        try check(absent(true) && !absent(false),"initial isolation")
        let result = try Keychain.read(account:account,allowUserInteraction:false)
        try check(result.utf8.elementsEqual(value.utf8) && absent(false),"exact migration and retirement")
        var query = item(true)
        query[kSecReturnAttributes as String] = true
        var attrs: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&attrs)
        guard status == errSecSuccess, let info = attrs as? [String:Any] else { throw PlainError("attribute check \(status)") }
        try check(info[kSecAttrAccessGroup as String] as? String == (Bundle.main.object(forInfoDictionaryKey: "PlainThingsKeychainAccessGroup") as? String ?? ""),"access group")
        try check(info[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,"accessibility")
        try check(info[kSecAttrSynchronizable as String] as? Bool == false,"synchronization")
        print("PASS exact migration, legacy retirement, access group, unlocked device only, sync off")
        try Keychain.write("updated",account:account)
        try seed()
        try check(try Keychain.read(account:account) == "updated" && absent(false),"cleanup retry")
        try seed()
        try Keychain.remove(account:account)
        try check(absent(true) && absent(false),"disconnect")
        print("PASS update, simulated interrupted cleanup retry and disconnect")
    }
}
