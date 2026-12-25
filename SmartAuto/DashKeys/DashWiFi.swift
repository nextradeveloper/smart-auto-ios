import Foundation
import Network
import NetworkExtension

/// The dash's Wi-Fi (`ZT_…`), from its QR code or typed in once, and joined by the app so the rider
/// never types the password in Settings. iOS keeps the network (joinOnce off) and rejoins it by itself
/// whenever the dash is on; the password also stays in the Keychain.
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

    /// Whether iOS lets this copy of the app join a Wi-Fi. A copy re-signed from the IPA may have lost
    /// the Hotspot Configuration entitlement. Without an embedded profile let iOS handle the request.
    static let canJoin = allowsJoining(profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        .flatMap { try? Data(contentsOf: $0) })

    /// A hint for the join UI. iOS enforces the actual entitlement.
    static func allowsJoining(profile: Data?) -> Bool {
        guard let profile else { return true }
        let key = Data("<key>com.apple.developer.networking.HotspotConfiguration</key>".utf8)
        guard let entry = profile.range(of: key) else { return false }
        let value = profile[entry.upperBound...].drop { [9, 10, 13, 32].contains($0) }
        return value.starts(with: "<true/>".utf8) || value.starts(with: "<true />".utf8)
    }

    static func joinYourself(_ label: String) -> ZontesError {
        .message(String(localized: "แอปที่ลงเองต่อ Wi-Fi แทนไม่ได้ เปิดตั้งค่า › Wi-Fi แล้วเลือก \(String(describing: label)) รหัส \(String(describing: defaultPassword)) ถ้าไม่เคยเปลี่ยน"))
    }

    enum JoinProgress: Equatable {
        case connecting, waitingForAddress, retrying
    }

    /// A confirmation belongs only to this stalled join. An old dialog can't reset a later one.
    @MainActor
    final class Rejoin {
        let ssid: String
        private(set) var isManaged = false
        var confirmed = false

        init(ssid: String) {
            self.ssid = ssid
            // This optional check must never delay noticing that DHCP has finished.
            NEHotspotConfigurationManager.shared.getConfiguredSSIDs { [weak self] names in
                Task { @MainActor in self?.isManaged = names.contains(ssid) }
            }
        }
    }

    // Observe the network while iOS processes apply(). Waiting for the callback first
    // can hold up an already usable link, and the callback itself cannot be cancelled.
    @MainActor
    private final class Request {
        var result: Result<Void, Error>?

        init(ssid: String?, password: String) {
            let configuration: NEHotspotConfiguration
            if let ssid {
                configuration = password.isEmpty
                    ? NEHotspotConfiguration(ssid: ssid)
                    : NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
            } else {
                configuration = NEHotspotConfiguration(ssidPrefix: DashWiFi.ssidPrefix, passphrase: password, isWEP: false)
            }
            configuration.joinOnce = false
            NEHotspotConfigurationManager.shared.apply(configuration) { [weak self] error in
                Task { @MainActor in
                    if let error { self?.result = .failure(error) }
                    else { self?.result = .success(Void()) }
                }
            }
        }

        func check(label: String) throws {
            do {
                try result?.get()
            } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain {
                switch NEHotspotConfigurationError(rawValue: error.code) ?? .unknown {
                // A previous request may still be completing after Stop → Start.
                case .alreadyAssociated, .pending: break
                case .userDenied: throw ZontesError.message(String(localized: "ยังไม่ได้อนุญาตให้แอปต่อ Wi-Fi ของรถ กดอีกครั้งแล้วเลือก \"เข้าร่วม\""))
                case .invalidWPAPassphrase, .invalid:
                    throw ZontesError.message(String(localized: "รหัส Wi-Fi ของรถไม่ถูกต้อง ตรวจรหัสอีกครั้ง"))
                case .internal where Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil:
                    throw DashWiFi.joinYourself(label)
                default: throw ZontesError.message(String(localized: "ต่อ \(String(describing: label)) ไม่ได้ (\(String(describing: error.code))) ตรวจว่าจอรถเปิดอยู่แล้วลองใหม่"))
                }
            }
        }
    }

    @MainActor
    static func join(ssid: String?, password: String, offerRejoin: (Rejoin?) -> Void,
                     progress: (JoinProgress) -> Void) async throws -> String {
        let label = ssid ?? String(localized: "Wi-Fi ของรถ (\(String(describing: ssidPrefix))…)")
        var began = ContinuousClock.now
        var join = DashWiFiJoin(target: ssid)
        var request: Request?
        var rejoin: Rejoin?
        var offeredRejoin = false
        var stage = JoinProgress.connecting
        func show(_ next: JoinProgress) {
            guard stage != next else { return }
            stage = next
            progress(next)
        }
        while true {
            try Task.checkCancellation()
            let current = await currentSSID()
            try Task.checkCancellation()
            let elapsed = began.duration(to: .now)
            let address = DashLocator.wifiIPv4()
            if let completed = request, completed.result != nil {
                try completed.check(label: label)
                request = nil
            }
            switch join.update(ssid: current, hasAddress: address != nil, elapsed: elapsed, pending: request != nil) {
            case .request(let name):
                guard canJoin else { throw joinYourself(label) }
                request = Request(ssid: name, password: password)
            case .waitingForNetwork:
                if offeredRejoin, rejoin != nil {
                    rejoin = nil
                    offerRejoin(nil)
                }
                show(.connecting)
            case .waitingForAddress:
                if stage == .connecting {
                    EventLog.record("DASH", "Wi-Fi join: associated after \(elapsed), waiting for an address.")
                    show(.waitingForAddress)
                }
            case .retry(let name):
                guard canJoin else { throw joinYourself(label) }
                EventLog.record("DASH", "Wi-Fi join: trying again after \(elapsed) without a usable address.")
                show(.retrying)
                if !offeredRejoin, let ssid, WiFiCredentials.password(for: ssid) == password {
                    rejoin = Rejoin(ssid: ssid)
                }
                request = Request(ssid: name, password: password)
            case .stalled:
                // Reapplying an already associated network may not renew DHCP. Only
                // offer to replace an exact, app-owned profile with a known password.
                show(.waitingForAddress)
                if let option = rejoin, option.isManaged, !offeredRejoin {
                    offeredRejoin = true
                    offerRejoin(option)
                } else if let confirmed = rejoin, confirmed.confirmed {
                    // The current sample still matches and has no address. Submit the
                    // replacement immediately, with no suspension point after removal.
                    rejoin = nil
                    offerRejoin(nil)
                    EventLog.record("DASH", "Wi-Fi join: rider requested a fresh configuration.")
                    NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: confirmed.ssid)
                    request = Request(ssid: confirmed.ssid, password: password)
                    began = .now
                    join = DashWiFiJoin(target: confirmed.ssid, requested: true)
                    show(.retrying)
                }
            case .ready(let name):
                EventLog.record("DASH", "Wi-Fi join: address from the dash after \(elapsed).")
                return name
            case .timedOut:
                EventLog.record("DASH", "Wi-Fi join: gave up after \(elapsed) (\(current == nil ? "no Wi-Fi" : "associated")).")
                if join.matchedSSID != nil {
                    throw ZontesError.message(String(localized: "จอรถยังไม่แจก IP ให้ iPhone ปิดกุญแจรถสักครู่แล้วเปิดใหม่"))
                }
                if let ssid {
                    // Clean up a newly entered wrong password, but absence alone isn't
                    // evidence against the credentials already saved for this bike.
                    if request == nil, WiFiCredentials.password(for: ssid) != password {
                        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
                    }
                    throw ZontesError.message(String(localized: "ต่อ \(String(describing: label)) ไม่สำเร็จ ตรวจว่าเปิดรถและจออยู่ใกล้ ๆ แล้วลองใหม่ ถ้าเคยเปลี่ยนรหัส Wi-Fi จอรถ ให้ใส่รหัสใหม่ในหน้าจอรถ › Wi-Fi รถ"))
                }
                throw ZontesError.message(String(localized: "ไม่เจอ Wi-Fi ของรถที่ขึ้นต้นด้วย \(String(describing: ssidPrefix)) ถ้า Wi-Fi รถคันนี้ชื่ออื่น ให้ต่อ Wi-Fi ของรถใน ตั้งค่า > Wi-Fi ของ iPhone ครั้งเดียว (รหัส \(String(describing: defaultPassword))) แล้วกลับมาที่แอป แอปจะจำไว้ใช้ครั้งต่อไป"))
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    /// Whether the Wi-Fi the phone is on is a dash's, whatever its name: the dash is the network's
    /// `.1` and listens on EasyConnect's port, which a home router or hotspot does not. Only connects
    /// and closes; nothing is sent.
    static func gatewayIsDash(timeout: TimeInterval = 2) async -> Bool {
        guard let host = DashLocator.wifiGatewayGuess(),
              let port = NWEndpoint.Port(rawValue: AppConstants.easyConnPort) else { return false }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout)
        tcp.noDelay = true
        // Not tied to the Wi-Fi interface: on some dashes (368G ETC 2026) iOS calls a Wi-Fi-only
        // path "down" while the plain route to the dash works. A home router refuses this port; the
        // dash accepts it. Other waiting (ENETDOWN and the like) keeps trying until the deadline.
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port,
                                      using: ClusterShell.parameters(tcp))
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
                case .failed, .cancelled: finish(false) // refused, no route, no permission
                case .waiting(.posix(.ECONNREFUSED)): finish(false) // a router, not a dash
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    static func currentSSID() async -> String? {
        await withCheckedContinuation { continuation in
            NEHotspotNetwork.fetchCurrent { continuation.resume(returning: $0?.ssid) }
        }
    }
}
