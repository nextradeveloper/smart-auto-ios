import CoreLocation
import Foundation
import Network
import NetworkExtension
import UIKit

/// The bike's Wi-Fi as the app knows it: its name and password, whether the phone is on it now,
/// and joining it. Every page that talks to the dash goes through `reach()`, so the rider never
/// has to open the iPhone's Wi-Fi settings.
@MainActor
final class DashNetwork: ObservableObject {
    static let shared = DashNetwork()
    static let ssidKey = "carplay.ssid"

    /// Empty until the first join: any `ZT_…` then.
    @Published private(set) var ssid = UserDefaults.standard.string(forKey: DashNetwork.ssidKey) ?? ""
    @Published private(set) var isOnDash = false
    @Published private(set) var isJoining = false
    /// How the join goes, or why the last one failed.
    @Published private(set) var message = ""
    @Published private(set) var rejoin: DashWiFi.Rejoin?

    private let monitor = NWPathMonitor()
    private var joining: Task<Void, Error>?
    private var checking: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    private init() {
        // Read en0's address on each change rather than trusting the path's status: on some
        // dashes iOS calls the Wi-Fi path down while the route to the dash works.
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        monitor.start(queue: DispatchQueue(label: "smartauto.dash.path"))
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    /// The password kept for that Wi-Fi, else the one every dash leaves the factory with.
    static func password(for ssid: String) -> String {
        guard let saved = WiFiCredentials.password(for: ssid), !saved.isEmpty else { return DashWiFi.defaultPassword }
        return saved
    }

    // MARK: On it or not

    private func check() {
        checking?.cancel()
        checking = Task { [weak self] in
            // the name may be known a moment before the address
            for _ in 0 ..< 10 {
                guard let there = await self?.look(), !Task.isCancelled else { return }
                self?.set(there)
                if there || DashLocator.wifiIPv4() == nil && self?.isJoining != true { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
        }
    }

    private func set(_ there: Bool) {
        if there != isOnDash {
            EventLog.record("DASH", there ? "On the bike's Wi-Fi."
                : "Off the bike's Wi-Fi (\(DashLocator.wifiIPv4() == nil ? "no address" : "another network, or the dash is silent")).")
            isOnDash = there
        }
    }

    /// Only the dash's own network counts: by its name, or, whatever its name, by its answering on
    /// the dash's port.
    private func look() async -> Bool {
        guard DashLocator.wifiIPv4() != nil else { return false }
        let current = await DashWiFi.currentSSID()
        if let current, DashWiFi.isDash(current) || current == ssid {
            keep(current)
            return true
        }
        guard await DashWiFi.gatewayIsDash() else { return false }
        if let current { keep(current) }
        return true
    }

    private func keep(_ name: String) {
        guard name != ssid else { return }
        ssid = name
        UserDefaults.standard.set(name, forKey: Self.ssidKey)
    }

    // MARK: Joining

    /// Returns once the phone is on the bike's Wi-Fi; joins it if it is not. The first time iOS
    /// asks the rider; afterwards the phone joins by itself whenever the bike is on.
    func reach() async throws {
        if await look() {
            set(true)
            return
        }
        if joining == nil { start(ssid: ssid.isEmpty ? nil : ssid, password: Self.password(for: ssid)) }
        try await joining?.value
    }

    /// For a button; `message` says how it went.
    func connect() {
        Task { try? await reach() }
    }

    /// The name and password the rider typed or scanned.
    func use(ssid: String, password: String) {
        let name = ssid.trimmingCharacters(in: .whitespaces)
        guard name.utf8.count <= 32 else { return message = String(localized: "ชื่อ Wi-Fi ยาวเกินไป") }
        guard password.isEmpty || (8 ... 63).contains(password.utf8.count) else {
            return message = String(localized: "รหัส Wi-Fi ต้องยาว 8–63 ตัว")
        }
        cancel()
        start(ssid: name.isEmpty ? nil : name, password: password.isEmpty ? DashWiFi.defaultPassword : password)
    }

    func cancel() {
        joining?.cancel()
        joining = nil
        isJoining = false
        rejoin = nil
        message = ""
    }

    private func start(ssid target: String?, password: String) {
        let connecting = String(localized: "กำลังต่อ Wi-Fi รถ")
        isJoining = true
        rejoin = nil
        message = connecting
        joining = Task { [weak self] in
            do {
                let joined = try await DashWiFi.join(ssid: target, password: password, offerRejoin: { option in
                    self?.rejoin = option
                }) { progress in
                    guard let self, !Task.isCancelled else { return }
                    switch progress {
                    case .connecting: self.message = connecting
                    case .waitingForAddress: self.message = String(localized: "ต่อ Wi-Fi รถแล้ว กำลังรอ IP จากจอรถ")
                    case .retrying: self.message = String(localized: "กำลังลองต่อ Wi-Fi รถอีกครั้ง")
                    }
                }
                try Task.checkCancellation()
                WiFiCredentials.save(password, for: joined)
                Analytics.signal("carplay.wifiJoined")
                self?.keep(joined)
                self?.set(true)
                self?.done("")
            } catch {
                if !Task.isCancelled {
                    // Keep the network name and the password in the rider's instructions out of reports.
                    EventLog.record("DASH", "Wi-Fi join failed (app \(DashWiFi.canJoin ? "may" : "may not") join), code \((error as NSError).code).")
                    self?.done(error.localizedDescription)
                }
                throw error
            }
        }
    }

    private func done(_ message: String) {
        joining = nil
        isJoining = false
        rejoin = nil
        self.message = message
    }
}
