import AudioToolbox
import Foundation
import UIKit

/// Reminds the rider when a turn signal has been left on. zt_keyd 8 reports the signals
/// (`TURN off|left|right|both`); the stock dash does not auto-cancel the way a car does, so a
/// signal can blink a whole ride unnoticed. Hazard lights (`both`) are never warned about.
///
/// Pure decision logic, so it is tested without a clock or a bike: the caller feeds the signal,
/// the odometer when it has one, and the time, and asks whether a chime is due.
struct TurnSignalReminder: Equatable {
    /// How long one signal stays on before the first chime.
    var warnAfter: TimeInterval = 25
    /// Then how often, while it is still on.
    var repeatEvery: TimeInterval = 15
    /// When the odometer is known, the bike must also have gone this far since the signal came on,
    /// so a signal held on purpose at a standstill (a junction) is not nagged about.
    var requireMetres: Double = 250

    private var side: TurnSignal = .off          // left or right while tracking, else off
    private var since: TimeInterval = 0
    private var metresAtStart: Double?
    private var metresNow: Double?
    private var lastChime: TimeInterval = -.greatestFiniteMagnitude

    /// A turn-signal state. Only a single signal (left or right) is tracked; off and hazard clear it.
    mutating func signal(_ turn: TurnSignal, at now: TimeInterval) {
        let tracked: TurnSignal = (turn == .left || turn == .right) ? turn : .off
        guard tracked != side else { return }
        side = tracked
        since = now
        metresAtStart = metresNow
        lastChime = -.greatestFiniteMagnitude
    }

    /// The latest odometer reading, in metres (any origin; only differences are used).
    mutating func odometer(metres: Double) { metresNow = metres }

    /// Whether a chime is due now, at most once per `repeatEvery`.
    mutating func due(at now: TimeInterval) -> Bool {
        guard side != .off, now - since >= warnAfter else { return false }
        if let start = metresAtStart, let here = metresNow, here - start < requireMetres { return false }
        guard now - lastChime >= repeatEvery else { return false }
        lastChime = now
        return true
    }
}

/// Runs the reminder during a ride off the dash's messages, and plays the chime. The reminder is
/// polled on every message; `DATA` (about once a second) and `ALIVE` (every five) keep it ticking
/// even when the signal state does not change. Its messages arrive on the main queue, as
/// DashKeyClient delivers them.
final class TurnSignalReminderService {
    private var reminder = TurnSignalReminder()
    private let chime: () -> Void
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(chime: @escaping () -> Void = TurnSignalReminderService.defaultChime) {
        self.chime = chime
    }

    func receive(_ message: DashKeyMessage) {
        guard RideSettings.turnSignalReminder else { return }
        switch message {
        case let .turn(turn):
            reminder.signal(turn, at: now)
        case let .data(fields):
            // the odometer is in tenths of a kilometre, so one unit is 100 m
            if let raw = fields["odo"].flatMap({ Int($0) }) { reminder.odometer(metres: Double(raw) * 100) }
        default:
            break
        }
        if reminder.due(at: now) {
            EventLog.record("DASH", "Turn signal left on; reminding the rider.")
            chime()
        }
    }

    func reset() { reminder = TurnSignalReminder() }

    /// A short alert tone through the phone's normal audio route (a connected helmet intercom, not
    /// the CarPlay channel), with a warning haptic.
    static func defaultChime() {
        AudioServicesPlaySystemSound(1304)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
