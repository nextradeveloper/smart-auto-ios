import Foundation
import Network
import NetworkExtension

/// The dash's Wi-Fi (`ZT_…`), from its QR code or typed in once, and joined by the app so the rider
/// never types the password in Settings. iOS keeps the network (joinOnce off) and rejoins it by itself
/// whenever the dash is on; the password also stays in the Keychain for CarPlay's session request.
struct DashWiFiCode: Equatable {
    let ssid: String
    let password: String

    static let invalidCode = ZontesError.message(
        String(localized: "QR Code นี้ไม่มีชื่อและรหัส Wi-Fi ของรถ ลองสแกน QR Wi-Fi ที่จอรถแสดง หรือใส่ชื่อและรหัสเอง")
    )

    /// Reads either the official ZONTES app's form, fields split by `&` such as
    /// `ssid=ZT_1234&pwd=12345678&mac=…` (DVRActivity.k0), or the common `WIFI:T:WPA;S:…;P:…;;`.
    static func parse(_ text: String) throws -> DashWiFiCode {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = text.uppercased().hasPrefix("WIFI:") ? wifiURIFields(text) : keyValueFields(text)
        let ssid = fields["ssid"] ?? fields["s"] ?? ""
        let password = fields["pwd"] ?? fields["password"] ?? fields["pass"] ?? fields["p"] ?? ""
        guard !ssid.isEmpty, ssid.utf8.count <= 32,
              password.isEmpty || (8...63).contains(password.utf8.count)
        else { throw invalidCode }
        return DashWiFiCode(ssid: ssid, password: password)
    }

    /// `key=value` pairs split by `&` or line breaks; a URL's `?` before the first key is skipped.
    private static func keyValueFields(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        for part in text.components(separatedBy: CharacterSet(charactersIn: "&\r\n")) {
            guard let equals = part.firstIndex(of: "=") else { continue }
            var key = String(part[..<equals]).trimmingCharacters(in: .whitespaces).lowercased()
            if let query = key.lastIndex(of: "?") { key = String(key[key.index(after: query)...]) }
            let value = String(part[part.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            if fields[key] == nil { fields[key] = value }
        }
        return fields
    }

    /// `WIFI:T:WPA;S:name;P:secret;;`, where `\` escapes `;`, `,`, `:`, `"` and itself.
    private static func wifiURIFields(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        var current = ""
        var escaped = false
        func flush() {
            if let colon = current.firstIndex(of: ":") {
                let key = current[..<colon].lowercased()
                if fields[key] == nil { fields[key] = String(current[current.index(after: colon)...]) }
            }
            current = ""
        }
        for character in text.dropFirst(5) {
            if escaped { current.append(character); escaped = false }
            else if character == "\\" { escaped = true }
            else if character == ";" { flush() }
            else { current.append(character) }
        }
        flush()
        return fields
    }
}

enum DashWiFi {
    /// Most ZONTES dashes name their Wi-Fi `ZT_…`; not all do, so a network is also recognised as
    /// the dash's by `gatewayIsDash()`.
    static let ssidPrefix = "ZT_"
    /// The dash's factory Wi-Fi password, the same on every bike, so riders type nothing.
    static let defaultPassword = "12345678"

    static func isDash(_ ssid: String) -> Bool { ssid.hasPrefix(ssidPrefix) }

    static func matches(_ current: String, target: String?) -> Bool {
        if let target { return current == target }
        return isDash(current)
    }

    /// Joins the dash's Wi-Fi and waits until the phone is on it with an address, so CarPlay can
    /// start next; returns the network's name. With no `ssid` any `ZT_…` network is joined (whichever
    /// bike is in range). iOS asks the rider once to allow it; after that the network is saved like
    /// one joined in Settings and rejoined by itself.
    @discardableResult
    static func join(ssid: String?, password: String, forSetup: Bool = false) async throws -> String {
        if let current = await currentSSID(), matches(current, target: ssid),
           ReceiverConfiguration.wifiIPv4Address() != nil {
            return current
        }
        let configuration: NEHotspotConfiguration
        if let ssid {
            configuration = password.isEmpty
                ? NEHotspotConfiguration(ssid: ssid)
                : NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        } else {
            configuration = NEHotspotConfiguration(ssidPrefix: ssidPrefix, passphrase: password, isWEP: false)
        }
        configuration.joinOnce = false
        let label = forSetup ? String(localized: "Wi-Fi ของรถ")
            : (ssid ?? String(localized: "Wi-Fi ของรถ (\(String(describing: ssidPrefix))…)"))
        let tag = forSetup ? "DASH_SETUP" : "CARPLAY"
        // How long each stage takes, for the ride log: iOS's join, the network's name showing,
        // the dash's DHCP address. The bike's Wi-Fi has no internet, and iOS checks for it.
        let began = Date()
        func elapsed() -> String { String(format: "%.1f s", Date().timeIntervalSince(began)) }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                NEHotspotConfigurationManager.shared.apply(configuration) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain {
            if forSetup { EventLog.record(tag, "Wi-Fi join hotspot=\(error.code)") }
            switch NEHotspotConfigurationError(rawValue: error.code) ?? .unknown {
            case .alreadyAssociated: break
            case .userDenied where forSetup: throw DashSetupWiFi.Failure.joinDenied
            case .userDenied: throw ZontesError.message(String(localized: "ยังไม่ได้อนุญาตให้แอปต่อ Wi-Fi ของรถ กดอีกครั้งแล้วเลือก \"เข้าร่วม\""))
            case .invalidWPAPassphrase, .invalid:
                if forSetup { throw DashSetupWiFi.Failure.invalidCredentials }
                throw ZontesError.message(String(localized: "รหัส Wi-Fi ของรถไม่ถูกต้อง ตรวจรหัสอีกครั้ง"))
            default:
                if forSetup { throw SetupJoinError(code: error.code) }
                throw ZontesError.message(String(localized: "ต่อ \(String(describing: label)) ไม่ได้ (\(String(describing: error.code))) ตรวจว่าจอรถเปิดอยู่แล้วลองใหม่"))
            }
        }
        EventLog.record(tag, "Wi-Fi join: iOS accepted the network after \(elapsed()).")
        // apply reports success even when the password is wrong or the dash is off: check that the
        // phone really is on the network before going on.
        var current: String?
        var sawName = false
        for _ in 0..<60 {
            current = await currentSSID()
            if let current, matches(current, target: ssid) {
                if !sawName {
                    sawName = true
                    EventLog.record(tag, "Wi-Fi join: on \(forSetup ? "dash" : current) after \(elapsed()); waiting for its address.")
                }
                if ReceiverConfiguration.wifiIPv4Address() != nil {
                    EventLog.record(tag, "Wi-Fi join: address from the dash after \(elapsed()).")
                    return current
                }
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        EventLog.record(tag, "Wi-Fi join: gave up after \(elapsed()) (\(forSetup ? "setup" : current ?? "no Wi-Fi")).")
        if let current, matches(current, target: ssid) {
            if forSetup { throw DashSetupWiFi.Failure.noAddress }
            throw ZontesError.message(String(localized: "iPhone ยังไม่ได้ต่อ Wi-Fi ของจอรถ (ไม่พบที่อยู่ IPv4 บน Wi-Fi)"))
        }
        // A failed setup attempt must not forget a previously configured CarPlay network.
        if forSetup {
            if current?.isEmpty != false { throw DashSetupWiFi.Failure.networkNameUnavailable }
            if let current, isDash(current) { throw DashSetupWiFi.Failure.otherBike }
            throw DashSetupWiFi.Failure.joinTimedOut
        }
        // Do not leave a wrong password saved: iOS would keep failing to rejoin with it.
        if let ssid {
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
            throw ZontesError.message(String(localized: "ต่อ \(String(describing: label)) ไม่สำเร็จ ตรวจว่าเปิดรถและจออยู่ใกล้ ๆ แล้วลองใหม่ ถ้าเคยเปลี่ยนรหัส Wi-Fi จอรถ ให้ใส่รหัสใหม่ใน \"ตั้งค่า Wi-Fi เอง\""))
        }
        // No ZT_… network in range: this bike's Wi-Fi has another name. Joined once in Settings,
        // the app recognises it from then on (gatewayIsDash) and remembers it.
        throw ZontesError.message(String(localized: "ไม่เจอ Wi-Fi ของรถที่ขึ้นต้นด้วย \(String(describing: ssidPrefix)) ถ้า Wi-Fi รถคันนี้ชื่ออื่น ให้ต่อ Wi-Fi ของรถใน ตั้งค่า > Wi-Fi ของ iPhone ครั้งเดียว (รหัส \(String(describing: defaultPassword))) แล้วกลับมากด \"เริ่ม CarPlay\" แอปจะจำไว้ใช้ครั้งต่อไป"))
    }

    /// Whether the Wi-Fi the phone is on is a dash's, whatever its name: the dash is the network's
    /// `.1` and listens on EasyConnect's port, which a home router or hotspot does not. Only connects
    /// and closes; nothing is sent.
    static func gatewayIsDash(timeout: TimeInterval = 2) async -> Bool {
        guard let host = DashLocator.wifiGatewayGuess(),
              let port = NWEndpoint.Port(rawValue: AppConstants.easyConnPort) else { return false }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        let queue = DispatchQueue(label: "smartauto.dashcheck")
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            // Every callback below runs on `queue`, so `answered` needs no lock.
            var answered = false
            func finish(_ isDash: Bool) {
                guard !answered else { return }
                answered = true
                connection.cancel()
                continuation.resume(returning: isDash)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    struct SetupJoinError: LocalizedError {
        let code: Int
        var errorDescription: String? {
            String(localized: "iPhone ต่อ Wi-Fi ของรถไม่ได้ (รหัส \(code)) ลองเลือก Wi-Fi ของรถจากการตั้งค่า iPhone")
        }
    }

    static func currentSSID() async -> String? {
        await withCheckedContinuation { continuation in
            NEHotspotNetwork.fetchCurrent { continuation.resume(returning: $0?.ssid) }
        }
    }
}
