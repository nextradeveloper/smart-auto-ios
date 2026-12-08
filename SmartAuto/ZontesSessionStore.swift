import Foundation
import Security

enum ZontesSessionStore {
    private static let service = "com.nextradeveloper.smartauto.zontes"
    private static let account = "active-session"

    static func load() -> ZontesSession? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return try? JSONDecoder().decode(ZontesSession.self, from: data)
    }

    static func save(_ session: ZontesSession) throws {
        let data = try JSONEncoder().encode(session)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let query = baseQuery.merging(attributes) { _, value in value }
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw ZontesError.message(String(localized: "บันทึก session ใน Keychain ไม่สำเร็จ (\(String(describing: status)))"))
        }
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
        BluetoothPasswordStore.clearAll()
        Task { @MainActor in VehicleWidgetSync.clear() }
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// The model and colour the owner picked for the vehicle artwork, per PKE code.
enum VehicleStyleStore {
    private static func key(_ pke: String) -> String { "vehicleStyle.\(pke)" }

    static func load(pke: String) -> MotorStyle? {
        guard let data = UserDefaults.standard.data(forKey: key(pke)) else { return nil }
        return try? JSONDecoder().decode(MotorStyle.self, from: data)
    }

    static func save(_ style: MotorStyle?, pke: String) {
        guard let style, let data = try? JSONEncoder().encode(style) else {
            UserDefaults.standard.removeObject(forKey: key(pke))
            return
        }
        UserDefaults.standard.set(data, forKey: key(pke))
    }
}

/// The vehicle's Bluetooth password, per PKE code, once a check has shown which one it takes.
/// Binding in the official app sets one the owner types, so it differs from bike to bike.
enum BluetoothPasswordStore {
    private static let service = "com.nextradeveloper.smartauto.ble-password"

    static func load(pke: String) -> String? {
        var query = query(pke: pke)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let password = String(data: data, encoding: .utf8), !password.isEmpty
        else { return nil }
        return password
    }

    static func save(_ password: String, pke: String) throws {
        SecItemDelete(query(pke: pke) as CFDictionary)
        var item = query(pke: pke)
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw ZontesError.message(String(localized: "บันทึกรหัส Bluetooth ใน Keychain ไม่สำเร็จ (\(String(describing: status)))"))
        }
    }

    static func clearAll() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ] as CFDictionary)
    }

    private static func query(pke: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: pke,
        ]
    }
}
