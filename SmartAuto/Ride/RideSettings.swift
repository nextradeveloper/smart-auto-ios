import CoreLocation
import Foundation

/// The rider's choices for trip recording, kept in UserDefaults. The keys predate this file and
/// are kept so existing settings carry over.
enum RideSettings {
    static let recordTripsKey = "ride.recordTrips"
    /// km/h for roads OpenStreetMap has no limit for, in the trip review.
    static let assumedSpeedLimitKey = "ride.assumedSpeedLimit"
    /// A chime when a turn signal is left on (TurnSignalReminder); needs zt_keyd 8 on the dash.
    static let turnSignalReminderKey = "ride.turnSignalReminder"

    /// Rides recorded while CarPlay is on the dash; on unless turned off.
    static var recordTrips: Bool { UserDefaults.standard.object(forKey: recordTripsKey) as? Bool ?? true }

    /// Remind the rider of a turn signal left on; on unless turned off.
    static var turnSignalReminder: Bool { UserDefaults.standard.object(forKey: turnSignalReminderKey) as? Bool ?? true }
}

extension RideFormat {
    /// Rounded for reading at a glance: 10 m steps, then 50 m, then tenths of a kilometre.
    static func distance(_ meters: Double) -> String {
        switch meters {
        case ..<100: return String(localized: "\(String(describing: max(10, Int((meters / 10).rounded()) * 10))) ม.")
        case ..<1000: return String(localized: "\(String(describing: Int((meters / 50).rounded()) * 50)) ม.")
        case ..<10000: return String(format: NSLocalizedString("%.1f กม.", comment: ""), meters / 1000)
        default: return String(localized: "\(String(describing: Int((meters / 1000).rounded()))) กม.")
        }
    }
}

enum RideGeometry {
    /// Where `point` falls on segment a-b (0...1) and how far it is from it, in metres.
    static func project(_ point: CLLocationCoordinate2D, onto a: CLLocationCoordinate2D,
                        _ b: CLLocationCoordinate2D) -> (fraction: Double, meters: Double) {
        let scale = cos(a.latitude * .pi / 180) * 111_320
        let bx = (b.longitude - a.longitude) * scale, by = (b.latitude - a.latitude) * 110_540
        let px = (point.longitude - a.longitude) * scale, py = (point.latitude - a.latitude) * 110_540
        let length = bx * bx + by * by
        let fraction = length > 0 ? min(1, max(0, (px * bx + py * by) / length)) : 0
        let dx = px - bx * fraction, dy = py - by * fraction
        return (fraction, (dx * dx + dy * dy).squareRoot())
    }
}
