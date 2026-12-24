import Foundation
import Security

/// The passwords of the dash's Wi-Fi, in the Keychain.
enum WiFiCredentials {
    private static let lock = NSLock()
    /// For a sideloading signature without Keychain access: this run of the app only, never a file.
    private static var temporary: [String: String] = [:]

    private static func query(_ ssid: String) -> [String: Any] {
        // the name earlier versions saved them under
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.tds.carkit.wifi",
         kSecAttrAccount as String: ssid]
    }

    static func password(for ssid: String) -> String? {
        guard !ssid.isEmpty else { return nil }
        lock.lock()
        let kept = temporary[ssid]
        lock.unlock()
        if let kept { return kept }
        var lookup = query(ssid)
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for ssid: String) {
        let value: [String: Any] = [kSecValueData as String: Data(password.utf8),
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query(ssid) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(ssid).merging(value) { _, new in new } as CFDictionary, nil)
        }
        lock.lock()
        temporary[ssid] = status == errSecSuccess ? nil : password
        lock.unlock()
    }
}
