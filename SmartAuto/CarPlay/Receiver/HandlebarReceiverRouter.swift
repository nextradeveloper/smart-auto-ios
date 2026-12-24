import Foundation

/// The handlebar → CarPlay glue the in-app CarPlay fallback needs. CarPlay on the dash was given
/// its own handlebar handling (HandlebarMapping/DashCarPlay) and these pieces were taken out of the
/// shared code; they live here so the fallback (CarPlayDash) still builds, without touching the
/// on-dash path. The joystick "control mode" of the old receiver is dropped: the fallback is for
/// MOD/SET bikes the dash version does not run on, not the joystick ETC dashes.

/// The CarPlay knob control a mapped action drives, or nil for "not used".
extension HandlebarAction {
    var carPlayControl: CarPlayControl? {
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
        case .siri: .siri
        }
    }
}

extension HandlebarMapping {
    /// A double press needs a short wait after each single one, so only buttons with one set wait.
    static func usesDouble(_ button: HandlebarKey.Button, defaults: UserDefaults = .standard) -> Bool {
        action(button, .double, defaults: defaults) != .none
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

/// The page the dash shows, as zt_keyd reports byte 20 of the MCU's frame.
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
    }

    private func emit(_ gestures: [HandlebarGestureReader.Gesture]) {
        for gesture in gestures {
            onAction?(gesture.button, gesture.gesture, actionFor(gesture.button, gesture.gesture))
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
