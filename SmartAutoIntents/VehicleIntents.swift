import AppIntents
import Foundation

// Vehicle controls for Siri, Shortcuts, the Action button, widgets and Control Center.
//
// Built into the app and the widget extension. The Bluetooth link lives in the app, so the app
// sets `VehicleActionRunner.handler` at launch; as Live Activity intents they are performed in
// the app's process (launched in the background if needed), also when started from a widget.

enum VehicleAction: String, CaseIterable {
    case lock, unlock, seat, fuelLid

    var title: String {
        switch self {
        case .lock: return String(localized: "ล็อกรถ")
        case .unlock: return String(localized: "ปลดล็อกรถ")
        case .seat: return String(localized: "เปิดเบาะ")
        case .fuelLid: return String(localized: "เปิดฝาถังน้ำมัน")
        }
    }

    var doneText: String {
        switch self {
        case .lock: return String(localized: "ล็อกรถแล้ว")
        case .unlock: return String(localized: "ปลดล็อกรถแล้ว")
        case .seat: return String(localized: "เปิดเบาะแล้ว")
        case .fuelLid: return String(localized: "เปิดฝาถังน้ำมันแล้ว")
        }
    }

    var symbol: String {
        switch self {
        case .lock: return "lock.fill"
        case .unlock: return "lock.open.fill"
        case .seat: return "carseat.right.fill"
        case .fuelLid: return "fuelpump.fill"
        }
    }
}

struct VehicleIntentError: Error, CustomLocalizedStringResourceConvertible {
    let text: String
    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

enum VehicleActionRunner {
    /// Sends the action to the vehicle and returns what to tell the rider. Set by the app; nil in
    /// the widget extension's own process.
    @MainActor static var handler: ((VehicleAction) async throws -> String)?

    @MainActor
    static func perform(_ action: VehicleAction) async throws -> String {
        guard let handler else { throw VehicleIntentError(text: String(localized: "เปิดแอป Smart Auto แล้วลองอีกครั้ง")) }
        return try await handler(action)
    }
}

struct LockVehicleIntent: AppIntent {
    static var title: LocalizedStringResource = "ล็อกรถ"
    static var description = IntentDescription("ล็อกรถ ZONTES ผ่าน Bluetooth")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await VehicleActionRunner.perform(.lock)
        return .result(dialog: "\(text)")
    }
}

struct UnlockVehicleIntent: AppIntent {
    static var title: LocalizedStringResource = "ปลดล็อกรถ"
    static var description = IntentDescription("ปลดล็อกรถ ZONTES ผ่าน Bluetooth")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await VehicleActionRunner.perform(.unlock)
        return .result(dialog: "\(text)")
    }
}

struct OpenSeatIntent: AppIntent {
    static var title: LocalizedStringResource = "เปิดเบาะ"
    static var description = IntentDescription("เปิดเบาะรถ ZONTES ผ่าน Bluetooth")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await VehicleActionRunner.perform(.seat)
        return .result(dialog: "\(text)")
    }
}

struct OpenFuelLidIntent: AppIntent {
    static var title: LocalizedStringResource = "เปิดฝาถังน้ำมัน"
    static var description = IntentDescription("เปิดฝาถังน้ำมันรถ ZONTES ผ่าน Bluetooth")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await VehicleActionRunner.perform(.fuelLid)
        return .result(dialog: "\(text)")
    }
}

// Live Activity intents run in the app's process even when a widget or control starts them.
@available(iOS 17.0, *) extension LockVehicleIntent: LiveActivityIntent {}
@available(iOS 17.0, *) extension UnlockVehicleIntent: LiveActivityIntent {}
@available(iOS 17.0, *) extension OpenSeatIntent: LiveActivityIntent {}
@available(iOS 17.0, *) extension OpenFuelLidIntent: LiveActivityIntent {}
