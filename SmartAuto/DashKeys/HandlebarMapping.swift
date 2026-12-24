import Foundation

/// What a handlebar press does in CarPlay on the dash, chosen by the rider (Settings › Handlebar
/// buttons). The raw values are rx368's own words (carplay368/src/rx368/dash368.c).
enum HandlebarAction: String, CaseIterable, Identifiable, Codable {
    case none
    case next, previous, select, back, home
    case up, down, left, right
    case siri

    var id: String { rawValue }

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
        case .siri: "Siri"
        }
    }

    var symbol: String {
        switch self {
        case .none: "minus"
        case .next: "chevron.down"
        case .previous: "chevron.up"
        case .select: "smallcircle.filled.circle"
        case .back: "chevron.backward"
        case .home: "house.fill"
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .siri: "mic.fill"
        }
    }
}

/// How the button was pressed. The MCU tells short from long; rx368 tells two short presses close
/// together.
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

    /// What this button can tell apart: zt_keyd reports the joystick's ways one push at a time.
    static func of(_ button: HandlebarKey.Button) -> [HandlebarGesture] {
        button.isDirection ? [.short, .long] : allCases
    }
}

/// The rider's choices, kept on the phone and sent to the dash (DashCarPlay.settings). Every
/// button and gesture has an action; "none" turns one off.
enum HandlebarMapping {
    private static let prefix = "handlebar.action."

    /// MOD steps through the list both ways, SET or OK picks, BACK goes back and home. SET held
    /// stays off: the dash opens its own settings menu then. SET twice goes back, but only on a
    /// bike that has no OK and BACK, which rx368 finds out by itself. The joystick steps with up
    /// and down and goes back with left.
    static func defaultAction(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> HandlebarAction {
        switch (button, gesture) {
        case (.mod, .short): .next
        case (.mod, .long): .previous
        case (.set, .short): .select
        case (.set, .double): .back
        case (.ok, .short): .select
        case (.ok, .long): .back
        case (.back, .short): .back
        case (.back, .long): .home
        case (.up, .short), (.up, .long): .previous
        case (.down, .short), (.down, .long): .next
        case (.left, .short), (.left, .long): .back
        case (.right, .short), (.right, .long): .right
        default: .none
        }
    }

    static func action(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture,
                       defaults: UserDefaults = .standard) -> HandlebarAction {
        defaults.string(forKey: key(button, gesture)).flatMap(HandlebarAction.init(rawValue:))
            ?? defaultAction(button, gesture)
    }

    /// The rider chose it: the dash then follows it on every bike.
    static func isChosen(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture,
                         defaults: UserDefaults = .standard) -> Bool {
        action(button, gesture, defaults: defaults) != defaultAction(button, gesture)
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
            HandlebarGesture.allCases.allSatisfy { !isChosen(button, $0) }
        }
    }

    private static func key(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> String {
        prefix + button.rawValue.lowercased() + "." + gesture.rawValue
    }
}
