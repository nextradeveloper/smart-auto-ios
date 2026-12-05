import Foundation

/// What the widgets show about the vehicle: the last lock state and battery the app heard over
/// Bluetooth. Written by the app, read by the widget extension, through the app group.
struct VehicleWidgetStatus: Codable, Equatable {
    var name: String = ""
    var locked: Bool?
    var voltage: Double?
    var connected = false
    var updated = Date()

    static let key = "widget.vehicleStatus"
    static let widgetKind = "VehicleWidget"
    /// Below this resting voltage the 12 V battery may not start the engine.
    static let lowVoltage = 12.0

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AppConstants.appGroup) }

    static func load() -> VehicleWidgetStatus? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(VehicleWidgetStatus.self, from: data)
    }

    static func save(_ status: VehicleWidgetStatus) {
        guard let data = try? JSONEncoder().encode(status) else { return }
        defaults?.set(data, forKey: key)
    }

    static func clear() {
        defaults?.removeObject(forKey: key)
    }

    var isBatteryLow: Bool { (voltage ?? 99) < Self.lowVoltage }
}
