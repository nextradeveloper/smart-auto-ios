import Foundation

/// What a handlebar press does in CarPlay, chosen by the rider (Settings › Handlebar buttons).
enum HandlebarAction: String, CaseIterable, Identifiable, Codable {
    case none
    case next, previous, select, back, home
    case up, down, left, right
    case playPause, nextTrack, previousTrack, siri
    /// Joystick bikes: hands the joystick to CarPlay or back to the dash, as add-on CarPlay
    /// modules for these bikes do.
    case controlMode

    var id: String { rawValue }

    /// What the rider can choose for their bike: the control mode only where it applies.
    static var choices: [HandlebarAction] {
        allCases.filter { $0 != .controlMode || HandlebarMapping.joystick }
    }

    var control: CarPlayControl? {
        switch self {
        case .none: nil
        case .next: .knobNext
        case .previous: .knobPrevious
        case .select: .select
        case .back: .back
        case .home: .home
        case .up: .nudgeUp
        case .down: .nudgeDown
        case .left: .nudgeLeft
        case .right: .nudgeRight
        case .playPause: .playPause
        case .nextTrack: .next
        case .previousTrack: .previous
        case .siri: .siri
        case .controlMode: nil
        }
    }

    var title: String {
        switch self {
        case .none: String(localized: "ไม่ใช้")
        case .next: String(localized: "รายการถัดไป")
        case .previous: String(localized: "รายการก่อนหน้า")
        case .select: String(localized: "เลือก")
        case .back: String(localized: "ย้อนกลับ")
        case .home: String(localized: "หน้าหลัก CarPlay")
        case .up: String(localized: "เลื่อนขึ้น")
        case .down: String(localized: "เลื่อนลง")
        case .left: String(localized: "เลื่อนซ้าย")
        case .right: String(localized: "เลื่อนขวา")
        case .playPause: String(localized: "เล่น/หยุดเพลง")
        case .nextTrack: String(localized: "เพลงถัดไป")
        case .previousTrack: String(localized: "เพลงก่อนหน้า")
        case .siri: "Siri"
        case .controlMode: String(localized: "เปิด/ปิดคุม CarPlay")
        }
    }

    var symbol: String { self == .controlMode ? "dpad" : control?.symbol ?? "minus" }
}

/// How the button was pressed. The dash tells short from long; a double press is two short
/// presses close together, told apart here.
enum HandlebarGesture: String, CaseIterable, Identifiable, Codable {
    case short, double, long

    var id: String { rawValue }

    var title: String {
        switch self {
        case .short: String(localized: "กดสั้น")
        case .double: String(localized: "กดสองครั้ง")
        case .long: String(localized: "กดค้าง")
        }
    }
}

/// The rider's choices, kept on the phone. Every button and gesture has an action; "none" turns
/// one off.
enum HandlebarMapping {
    private static let prefix = "handlebar.action."

    /// Whether the rider's bike has the joystick switch.
    static var joystick: Bool { DashModel.saved?.pad == .joystick }

    /// MOD steps through the list both ways, SET (V1) or OK (V2) picks, two quick SETs go back.
    /// SET held stays off: the dash opens its own settings menu then. The joystick works as on
    /// add-on CarPlay modules: OK held takes it for CarPlay (and gives it back), up and down step
    /// through the list, OK picks, left goes back.
    static func defaultAction(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture,
                              joystick: Bool = HandlebarMapping.joystick) -> HandlebarAction {
        switch (button, gesture) {
        case (.ok, .long) where joystick: .controlMode
        case (.mod, .short): .next
        case (.mod, .long): .previous
        case (.mod, .double): .none
        case (.set, .short): .select
        case (.set, .double): .back
        case (.set, .long): .none
        case (.ok, .short): .select
        case (.ok, .long): .back
        case (.ok, .double): .none
        case (.up, .double), (.down, .double), (.left, .double), (.right, .double): .none
        case (.up, _): .previous
        case (.down, _): .next
        case (.left, _): .back
        case (.right, _): .right
        }
    }

    static func action(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture,
                       defaults: UserDefaults = .standard) -> HandlebarAction {
        defaults.string(forKey: key(button, gesture)).flatMap(HandlebarAction.init(rawValue:))
            ?? defaultAction(button, gesture)
    }

    static func set(_ action: HandlebarAction, for button: HandlebarKey.Button, _ gesture: HandlebarGesture,
                    defaults: UserDefaults = .standard) {
        if action == defaultAction(button, gesture) {
            defaults.removeObject(forKey: key(button, gesture))
        } else {
            defaults.set(action.rawValue, forKey: key(button, gesture))
        }
    }

    static func reset(defaults: UserDefaults = .standard) {
        for button in HandlebarKey.Button.allCases {
            for gesture in HandlebarGesture.allCases { defaults.removeObject(forKey: key(button, gesture)) }
        }
    }

    static var isDefault: Bool {
        HandlebarKey.Button.allCases.allSatisfy { button in
            HandlebarGesture.allCases.allSatisfy { UserDefaults.standard.object(forKey: key(button, $0)) == nil }
        }
    }

    /// A double press needs a short wait after each single one, so only buttons with one set wait.
    static func usesDouble(_ button: HandlebarKey.Button, defaults: UserDefaults = .standard) -> Bool {
        action(button, .double, defaults: defaults) != .none
    }

    private static func key(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> String {
        prefix + button.rawValue.lowercased() + "." + gesture.rawValue
    }
}

/// Turns the dash's presses into gestures, telling a double press from two single ones. Pure:
/// the caller passes the time and asks again at `deadline`.
struct HandlebarGestureReader {
    static let doubleWindow: TimeInterval = 0.35

    struct Gesture: Equatable {
        let button: HandlebarKey.Button
        let gesture: HandlebarGesture
    }

    private var pending: (button: HandlebarKey.Button, at: TimeInterval)?

    /// When the pending single press, if any, becomes final.
    var deadline: TimeInterval? { pending.map { $0.at + Self.doubleWindow } }

    mutating func press(_ key: HandlebarKey, at time: TimeInterval,
                        usesDouble: (HandlebarKey.Button) -> Bool) -> [Gesture] {
        var out = flush(at: time)
        if let held = pending, held.button != key.button || key.press == .long {
            out.append(Gesture(button: held.button, gesture: .short))
            pending = nil
        }
        switch key.press {
        case .long:
            out.append(Gesture(button: key.button, gesture: .long))
        case .short:
            if pending != nil {
                pending = nil
                out.append(Gesture(button: key.button, gesture: .double))
            } else if usesDouble(key.button) {
                pending = (key.button, time)
            } else {
                out.append(Gesture(button: key.button, gesture: .short))
            }
        }
        return out
    }

    /// The pending single press, once no second one came in time.
    mutating func flush(at time: TimeInterval) -> [Gesture] {
        guard let held = pending, time >= held.at + Self.doubleWindow else { return [] }
        pending = nil
        return [Gesture(button: held.button, gesture: .short)]
    }
}

/// The page the dash shows, as zt_keyd (version 2) reports byte 20 of the MCU's frame.
enum DashPage {
    /// 14–18: the settings screen, with menu 1–5 chosen. The buttons walk its menu then.
    static func isSettings(_ mode: Int) -> Bool { (14 ... 18).contains(mode) }

    /// After the settings screen closes, the press that closed it may still arrive.
    static let settleTime: TimeInterval = 0.8
}

/// Whether a press reaches CarPlay: not while the dash shows its own settings, nor just after.
struct HandlebarGate {
    private(set) var mode: Int?
    private var leftSettingsAt: TimeInterval?

    mutating func page(_ mode: Int, at time: TimeInterval) {
        if let old = self.mode, DashPage.isSettings(old), !DashPage.isSettings(mode) { leftSettingsAt = time }
        self.mode = mode
    }

    func allows(at time: TimeInterval) -> Bool {
        if let mode, DashPage.isSettings(mode) { return false }
        if let left = leftSettingsAt, time - left < DashPage.settleTime { return false }
        return true
    }
}

/// zt_keyd's presses to CarPlay actions, on the main queue: the rider's mapping, double presses,
/// and nothing while the dash shows its own settings.
final class HandlebarRouter {
    var onAction: ((HandlebarKey.Button, HandlebarGesture, HandlebarAction) -> Void)?
    var onIgnored: ((HandlebarKey, String) -> Void)?
    /// A press left to the dash: the joystick is not taken for CarPlay.
    var onLeftToDash: ((HandlebarKey.Button, HandlebarGesture) -> Void)?
    var onControlMode: ((Bool) -> Void)?

    /// Joystick bikes: the joystick works the dash until the rider takes it for CarPlay.
    var usesControlMode = false
    /// Whether the joystick works CarPlay now. Off at the start of every ride.
    private(set) var controlling = false
    /// The rider's mapping; tests give their own.
    var actionFor: (HandlebarKey.Button, HandlebarGesture) -> HandlebarAction = { HandlebarMapping.action($0, $1) }

    /// Which way each joystick signal is, as the rider taught it; tests give their own.
    var ways: () -> JoystickWays = { JoystickWays.saved }

    private var reader = HandlebarGestureReader()
    private var gate = HandlebarGate()
    private var timer: DispatchWorkItem?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func receive(_ message: DashKeyMessage) {
        switch message {
        case let .mode(mode):
            gate.page(mode, at: now)
        case let .joystick(signal, press):
            if let key = ways().key(signal, press) { receive(.key(key)) }
        case let .key(key):
            guard gate.allows(at: now) else {
                onIgnored?(key, "dash settings screen")
                return
            }
            emit(reader.press(key, at: now) { HandlebarMapping.usesDouble($0) })
        default:
            break
        }
    }

    func reset() {
        timer?.cancel()
        timer = nil
        reader = HandlebarGestureReader()
        gate = HandlebarGate()
        controlling = false
    }

    private func emit(_ gestures: [HandlebarGestureReader.Gesture]) {
        for gesture in gestures {
            let action = actionFor(gesture.button, gesture.gesture)
            if usesControlMode && action == .controlMode {
                controlling.toggle()
                onControlMode?(controlling)
            } else if usesControlMode && !controlling {
                onLeftToDash?(gesture.button, gesture.gesture)
            } else {
                onAction?(gesture.button, gesture.gesture, action)
            }
        }
        timer?.cancel()
        timer = nil
        guard let deadline = reader.deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // a single press made just before the dash opened its settings still counts
            self.emit(self.reader.flush(at: self.now))
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now) + 0.01, execute: work)
    }
}
