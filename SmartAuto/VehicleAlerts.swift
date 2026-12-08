import AppIntents
import Foundation
import UserNotifications
import WidgetKit

/// Local notifications about the vehicle, raised from Bluetooth events so they also come while
/// the app is in the background: walking away from an unlocked vehicle, and a weak battery.
enum VehicleAlerts {
    static let leftUnlockedKey = "alerts.leftUnlocked"
    static let lowBatteryKey = "alerts.lowBattery"
    private static let lastBatteryAlertKey = "alerts.lastLowBattery"
    /// One battery warning per vehicle in this time, however often it reports.
    static let batteryAlertInterval: TimeInterval = 12 * 60 * 60

    static var leftUnlockedEnabled: Bool { UserDefaults.standard.object(forKey: leftUnlockedKey) as? Bool ?? true }
    static var lowBatteryEnabled: Bool { UserDefaults.standard.object(forKey: lowBatteryKey) as? Bool ?? true }

    /// Asks once; later calls do nothing.
    static func requestPermission() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                EventLog.record("ALERT", "Notifications \(granted ? "allowed" : "not allowed").")
            }
        }
    }

    /// Bluetooth dropped while the vehicle was last known unlocked: the rider walked away from it.
    static func vehicleLeftUnlocked(pke: String) {
        guard leftUnlockedEnabled else { return }
        EventLog.record("ALERT", "Bluetooth dropped with the vehicle unlocked; warning the rider.")
        post(id: leftUnlockedID(pke), title: String(localized: "รถยังไม่ได้ล็อก 🔓"),
             body: String(localized: "สัญญาณ Bluetooth หลุดขณะที่รถยังปลดล็อกอยู่ กลับไปล็อกรถก่อนเดินจากไปนะ"))
    }

    /// Back in range: the unlocked warning no longer applies.
    static func vehicleReconnected(pke: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [leftUnlockedID(pke)])
    }

    /// A battery reading from the vehicle. Warns when it is weak, at most once per interval.
    static func batteryReading(_ volts: Double, pke: String, defaults: UserDefaults = .standard, now: Date = Date()) {
        let key = lastBatteryAlertKey + "." + pke
        let last = defaults.object(forKey: key) as? Date
        guard lowBatteryEnabled, shouldWarnBattery(volts: volts, lastWarned: last, now: now) else { return }
        defaults.set(now, forKey: key)
        EventLog.record("ALERT", String(format: "Battery %.1f V; warning the rider.", volts))
        post(id: "lowBattery.\(pke)", title: String(localized: "แบตเตอรี่รถอ่อน 🪫"),
             body: String(format: NSLocalizedString("แบตเตอรี่เหลือ %.1f V อาจสตาร์ทรถไม่ติด ลองขี่ให้ไกลขึ้นเพื่อชาร์จ หรือชาร์จแบตก่อนจอดนาน", comment: ""), volts))
    }

    /// Below 12.0 V at rest; a running engine charges at 13 V and more, so it never warns then.
    static func shouldWarnBattery(volts: Double, lastWarned: Date?, now: Date) -> Bool {
        guard volts >= 5, volts < VehicleWidgetStatus.lowVoltage else { return false }
        guard let lastWarned else { return true }
        return now.timeIntervalSince(lastWarned) >= batteryAlertInterval
    }

    private static func leftUnlockedID(_ pke: String) -> String { "leftUnlocked.\(pke)" }

    private static func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { EventLog.record("ALERT", "Notification not shown: \(error.localizedDescription)") }
        }
    }
}

/// Keeps the widgets' copy of the vehicle status current, reloading them only on a change.
@MainActor
enum VehicleWidgetSync {
    static func record(name: String? = nil, locked: Bool? = nil, voltage: Double? = nil, connected: Bool? = nil) {
        let before = VehicleWidgetStatus.load()
        var status = before ?? VehicleWidgetStatus()
        if let name, !name.isEmpty { status.name = name }
        if let locked { status.locked = locked }
        if let voltage { status.voltage = (voltage * 10).rounded() / 10 }
        if let connected { status.connected = connected }
        var unchanged = status
        unchanged.updated = before?.updated ?? status.updated
        guard before == nil || unchanged != before else { return }
        status.updated = Date()
        VehicleWidgetStatus.save(status)
        WidgetCenter.shared.reloadTimelines(ofKind: VehicleWidgetStatus.widgetKind)
    }

    static func clear() {
        VehicleWidgetStatus.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// Runs a Siri, Shortcuts, widget or Control Center action with the app's Bluetooth link.
@MainActor
enum VehicleRemote {
    static func install() {
        VehicleActionRunner.handler = { action in try await run(action) }
    }

    static func run(_ action: VehicleAction) async throws -> String {
        let monitor = VehicleBluetoothMonitor.shared
        monitor.configureFromSavedSession()
        EventLog.record("SHORTCUT", "\(action.rawValue) requested.")
        guard monitor.hasVehicle else { throw VehicleIntentError(text: String(localized: "ยังไม่ได้เชื่อมรถ เปิดแอป Smart Auto เพื่อเชื่อมรถก่อน")) }
        guard await monitor.waitUntilConnected(seconds: 15) else {
            throw VehicleIntentError(text: String(localized: "เชื่อมต่อ Bluetooth กับรถไม่ได้ อยู่ใกล้รถแล้วลองอีกครั้ง"))
        }
        let command: VehicleCommand
        switch action {
        case .lock: command = .lock
        case .unlock: command = .unlock
        case .seat: command = .seat
        case .fuelLid: command = .fuelLid
        }
        do {
            try await monitor.send(command)
        } catch ZontesError.bluetoothPasswordRejected {
            throw VehicleIntentError(text: String(localized: "รถไม่รับรหัส Bluetooth เปิดแอป Smart Auto เพื่อใส่รหัสของรถ"))
        } catch {
            throw VehicleIntentError(text: error.localizedDescription)
        }
        return action.doneText
    }
}

/// Siri phrases. Apple requires the app's name in each; INAlternativeAppNames (project.yml) adds
/// "รถ" and "มอไซค์" as names, so "หวัดดี Siri เปิดเบาะรถ" or "ล็อกมอไซค์" is enough.
struct SmartAutoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenSeatIntent(), phrases: [
            "เปิดเบาะ\(.applicationName)",
            "เปิดเบาะ \(.applicationName)",
            "\(.applicationName) เปิดเบาะ",
            "Open the seat with \(.applicationName)",
        ])
        AppShortcut(intent: LockVehicleIntent(), phrases: [
            "ล็อก\(.applicationName)",
            "ล็อก \(.applicationName)",
            "ล็อค\(.applicationName)",
            "\(.applicationName) ล็อกรถ",
            "Lock my bike with \(.applicationName)",
        ])
        AppShortcut(intent: UnlockVehicleIntent(), phrases: [
            "ปลดล็อก\(.applicationName)",
            "ปลดล็อก \(.applicationName)",
            "ปลดล็อค\(.applicationName)",
            "\(.applicationName) ปลดล็อกรถ",
            "Unlock my bike with \(.applicationName)",
        ])
        AppShortcut(intent: OpenFuelLidIntent(), phrases: [
            "เปิดฝาถังน้ำมัน\(.applicationName)",
            "เปิดฝาถัง\(.applicationName)",
            "\(.applicationName) เปิดฝาถัง",
            "Open the fuel lid with \(.applicationName)",
        ])
    }
}
