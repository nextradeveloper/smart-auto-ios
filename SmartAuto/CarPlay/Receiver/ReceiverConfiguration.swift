// Adapted from CarWithin (github.com/xmz28/CarWithin, AGPL-3.0-only) App/ReceiverConfiguration.swift,
// trimmed to the same-device CarPlay receiver.
import Darwin
import Foundation
import Security

struct ReceiverConfiguration {
    var name = "Smart Auto"
    static let discoveryType = "_tds-carkit._tcp."
    /// This iPhone's IPv4 address on the Wi-Fi it shares with CarPlay (the dash's Wi-Fi).
    var address: String
    /// The Wi-Fi the iPhone's CarPlay joins: the network it is already on.
    var ssid: String
    var password: String
    var port: UInt16 = 7000
    var width = 1280
    var height = 528
    var maxFPS = 30
    var videoCodec: VideoCodec = .h264
    var wifiChannel: UInt8 = 36
    /// Leave audio on the iPhone's selected output, including Bluetooth helmet headsets.
    var audioEnabled = false
    var rightHandDrive = false
    var bottomStatusBar = false
    let deviceID: String
    /// Physical width declared to the iPhone; larger values fit more (smaller) icons per page.
    var widthPhysicalMM = CarPlayInfo.defaultWidthPhysicalMM
    /// Square PNG (≤ 192 px) for the car button on the CarPlay home screen; nil hides it.
    var oemIconPNG: Data?
    var oemIconLabel = "Smart Auto"

    static func wifiIPv4Address() -> String? {
        localIPv4Addresses(interface: "en0").first
    }

    /// With an interface, link-local (169.254) and 0.x addresses are left out unless asked for:
    /// those mean the network gave no address.
    static func localIPv4Addresses(interface: String? = nil, includeLinkLocal: Bool = false) -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            guard interface == nil || interface == name,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: host)
                if interface != nil, !includeLinkLocal, value.hasPrefix("169.254.") || value.hasPrefix("0.") { continue }
                if name == "en0" { result.insert(value, at: 0) }
                else { result.append(value) }
            }
        }
        return result
    }

    static func persistentDeviceID() -> String {
        if let existing = UserDefaults.standard.string(forKey: "carplay.receiverDeviceID") { return existing }
        var random = [UInt8](repeating: 0, count: 6)
        _ = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        random[0] = (random[0] | 2) & 0xfe
        let value = random.map { String(format: "%02X", $0) }.joined(separator: ":")
        UserDefaults.standard.set(value, forKey: "carplay.receiverDeviceID")
        return value
    }

    func validate() throws {
        var parsed = in_addr()
        guard inet_pton(AF_INET, address, &parsed) == 1, Self.localIPv4Addresses().contains(address) else {
            throw ConfigurationError(String(localized: "ยังไม่ได้ต่อ Wi-Fi ของรถ"))
        }
        // Even, within 320…3840 per side; the requested CarPlay frame rate is 30–60 in steps of 5.
        guard (320...3840).contains(width), (320...3840).contains(height), width % 2 == 0, height % 2 == 0,
              (30...60).contains(maxFPS), maxFPS % 5 == 0, (100...400).contains(widthPhysicalMM) else {
            throw ConfigurationError(String(localized: "ขนาดจอ CarPlay ไม่ถูกต้อง"))
        }
        guard !ssid.isEmpty, ssid.utf8.count <= 32 else {
            throw ConfigurationError(String(localized: "ใส่ชื่อ Wi-Fi ของรถก่อน"))
        }
        guard password.isEmpty || (8...63).contains(password.utf8.count) else {
            throw ConfigurationError(String(localized: "รหัส Wi-Fi ต้องยาว 8–63 ตัว (เว้นว่างถ้าไม่มีรหัส)"))
        }
    }
}

struct ConfigurationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
