import Foundation
import TelemetryDeck

/// Anonymous usage counts through TelemetryDeck: no account, vehicle code, location or IP is sent.
/// Off when `TelemetryDeckAppID` in Info.plist is empty, or when the user turns it off in บัญชี.
enum Analytics {
    static let enabledKey = "analyticsEnabled"

    private static var appID: String {
        (Bundle.main.object(forInfoDictionaryKey: "TelemetryDeckAppID") as? String)?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }

    static var isAvailable: Bool { !appID.isEmpty }

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private static var started = false

    static func start() {
        guard isAvailable, isEnabled, !started else { return }
        TelemetryDeck.initialize(config: .init(appID: appID, namespace: "com.nexbug"))
        started = true
    }

    /// Called when the user flips the switch; takes effect for new signals right away.
    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        if enabled { start() }
    }

    static func signal(_ name: String, _ parameters: [String: String] = [:]) {
        guard started, isEnabled else { return }
        TelemetryDeck.signal(name, parameters: parameters)
    }
}
