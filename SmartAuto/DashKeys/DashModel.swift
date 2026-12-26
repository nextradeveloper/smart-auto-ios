import Foundation

/// The bikes ZONTES Thailand sells, as the handlebar-button installer sees them. Names match the
/// Thai line-up (ThaiMotorCatalog), so the rider's chosen colour can pick the model.
///
/// No model is turned away by name: the installer checks every dash live. zt_keyd reads a dash
/// only when its dashboard program is one of the builds it knows (zt_keyd_profiles.h in the
/// Zontes project, made from the riders' dash reports), and a dash that keeps its telnet port
/// closed gets nothing installed. `status` is only what the reports so far say.
///
/// The list itself is kept in Supabase (table dash_models, see DashConfig), so a model can be
/// added or its status changed without an app update; `bundled` is used until it has been fetched.
struct DashModel: Identifiable, Hashable {
    /// The Thai line-up's model name.
    let id: String
    let status: Status
    let pad: Pad

    enum Status: String, Hashable {
        /// Installed and used on real bikes.
        case works
        /// zt_keyd knows this dash's builds from reports; not yet confirmed on a bike.
        case trial
        /// Every report so far: the dash refused the installer's connection.
        case closed
        /// No report yet.
        case unknown
    }

    /// The left handlebar switch: MOD and SET, on many with OK and BACK, or the ETC dash's 5-way joystick.
    enum Pad: String, Hashable {
        case modSet, joystick

        /// The buttons of this switch, or OK and the four ways of the joystick.
        var buttons: [HandlebarKey.Button] {
            self == .modSet ? HandlebarKey.Button.classic : [.ok, .up, .down, .left, .right]
        }
    }

    /// The buttons of the rider's bike.
    static var savedButtons: [HandlebarKey.Button] {
        saved?.pad.buttons ?? HandlebarKey.Button.classic
    }

    /// Whether CarPlay on the dash itself has a chance on the saved bike (confirmed or on trial).
    /// False for a model the reports say is closed, one with no report yet, or none saved — those
    /// are the riders offered the in-app CarPlay fallback (InAppCarPlayFallback).
    static var savedSupportsDashCarPlay: Bool {
        switch saved?.status {
        case .works, .trial: return true
        default: return false
        }
    }

    /// Whether the bike leaves the factory with cameras. The 150X has none (its owner's word, 2026-12-25),
    /// so nothing that needs one is offered there.
    var hasCamera: Bool { id != "150X" }

    var detail: String {
        let buttons = pad == .joystick ? String(localized: "จอย OK") : "MOD / SET"
        switch status {
        case .works: return buttons
        case .trial: return String(localized: "ทดลอง · \(buttons)")
        case .closed: return String(localized: "ยังไม่รองรับ")
        case .unknown: return String(localized: "ยังไม่มีข้อมูล")
        }
    }

    /// Supabase's list once fetched, else the app's own.
    static var all: [DashModel] { DashConfig.models ?? bundled }

    static let bundled: [DashModel] = [
        DashModel(id: "368G", status: .works, pad: .modSet),
        // the same ETC dash, sold under two names
        DashModel(id: "368G ETC (2026)", status: .trial, pad: .joystick),
        DashModel(id: "368E ETC", status: .closed, pad: .joystick),
        DashModel(id: "368K", status: .trial, pad: .modSet),
        DashModel(id: "368D", status: .trial, pad: .modSet),
        DashModel(id: "703F", status: .unknown, pad: .joystick),
        DashModel(id: "350E", status: .closed, pad: .modSet),
        DashModel(id: "350D", status: .closed, pad: .modSet),
        DashModel(id: "150X", status: .closed, pad: .modSet),
    ]

    private static let savedKey = "dashModel"

    /// The model the rider said they ride, in the first-run set-up or the installer.
    static var saved: DashModel? {
        get {
            UserDefaults.standard.string(forKey: savedKey).flatMap { id in
                all.first { $0.id == id } ?? bundled.first { $0.id == id }
            }
        }
        set { UserDefaults.standard.set(newValue?.id, forKey: savedKey) }
    }

    /// The model whose colour the rider picked, by the Thai line-up the colour belongs to.
    static func model(of style: MotorStyle?, in catalog: [MotorCategory]) -> DashModel? {
        guard let style,
              let category = catalog.first(where: { $0.styles.contains { $0.itemCode == style.itemCode } })
        else { return nil }
        return all.first { $0.id == category.name }
    }
}
