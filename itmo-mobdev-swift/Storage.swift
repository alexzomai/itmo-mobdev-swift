import Foundation
import Security

enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ru.zomai.itmo.chat",
        kSecAttrAccount as String: "session"
    ]

    static func read() -> Account? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    static func save(_ account: Account) throws {
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(account)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        clear()
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw APIError.storage }
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

struct Draft: Codable {
    var text = ""
    var pending: String?
}

struct Drafts {
    let user: String
    var defaults = UserDefaults.standard

    private var prefix: String { "draft.\(user.utf8.count).\(user)." }

    subscript(channel: String) -> Draft {
        get {
            guard let data = defaults.data(forKey: prefix + channel),
                  let draft = try? JSONDecoder().decode(Draft.self, from: data) else { return Draft() }
            return draft
        }
        nonmutating set {
            if newValue.text.isEmpty && newValue.pending == nil {
                defaults.removeObject(forKey: prefix + channel)
            } else {
                defaults.set(try? JSONEncoder().encode(newValue), forKey: prefix + channel)
            }
        }
    }

    func clear() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
