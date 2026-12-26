import Foundation
import Security

/// Small, protected storage. The app and its widgets share one keychain group (the first one in their
/// entitlements, which is where new items go), so everything both of them need is kept here.
enum Keychain {
    private static let service = "app.switchboard"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func set(_ value: String, for account: String) {
        setData(Data(value.utf8), for: account)
    }

    static func setData(_ value: Data, for account: String) {
        let update = [kSecValueData as String: value] as CFDictionary
        if SecItemUpdate(query(account) as CFDictionary, update) == errSecSuccess { return }
        _ = add(value, account)
    }

    private static func add(_ value: Data, _ account: String) -> Bool {
        var item = query(account)
        item[kSecValueData as String] = value
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        #if targetEnvironment(simulator)
        // Unsigned test builds have no keychain.
        if status != errSecSuccess && status != errSecDuplicateItem { UserDefaults.standard.set(value, forKey: "test." + account) }
        #endif
        return status == errSecSuccess || status == errSecDuplicateItem
    }

    static func get(_ account: String) -> String? {
        getData(account).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func getData(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess { return out as? Data }
        #if targetEnvironment(simulator)
        return UserDefaults.standard.data(forKey: "test." + account)
        #else
        return nil
        #endif
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
        #if targetEnvironment(simulator)
        UserDefaults.standard.removeObject(forKey: "test." + account)
        #endif
    }

    static func encode<T: Encodable>(_ value: T, for account: String) {
        if let data = try? JSONEncoder().encode(value) { setData(data, for: account) }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ account: String) -> T? {
        getData(account).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// Version 0.7 and older kept settings in UserDefaults and secrets in the app's private keychain group,
    /// where widgets can't see them. This copies both into the shared group.
    static func migrate(settings: [String], secrets: [String]) {
        let defaults = UserDefaults.standard
        for key in settings {
            guard let old = defaults.object(forKey: key) else { continue }
            if getData(key) == nil {
                if let text = old as? String { set(text, for: key) } else if let data = old as? Data { setData(data, for: key) }
            }
            if getData(key) != nil { defaults.removeObject(forKey: key) }
        }
        guard !defaults.bool(forKey: "sharedKeychain") else { return }
        // Adding never touches the old item, so nothing can get lost.
        let copied = secrets.allSatisfy { account in getData(account).map { add($0, account) } ?? true }
        if copied { defaults.set(true, forKey: "sharedKeychain") }
    }
}
