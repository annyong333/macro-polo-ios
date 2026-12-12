import Foundation
import Security

// Used by both the app and the recording add-on.
enum Shared {
    static let site = URL(string: "https://macro-polo.vercel.app/")!
}

// The site's passcode, kept in a keychain group the app and the recording add-on share. The app copies it
// in from the page; the add-on reads it to send recorded screens. The group is "<team>.com.billroth.macropolo.shared",
// which every profile on this Apple team already allows, so no extra Apple setup is needed.
enum SharedToken {
    private static var group: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty else { return nil }
        return prefix + "com.billroth.macropolo.shared"
    }

    private static func query() -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "baseline",
            kSecAttrAccount as String: "site-passcode",
        ]
        if let group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    static func save(_ token: String) {
        if read() == token { return }
        SecItemDelete(query() as CFDictionary)
        var q = query()
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }

    static func read() -> String? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
