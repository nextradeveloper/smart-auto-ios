import ActivityKit
import Combine
import Foundation
import UIKit

/// The Lock Screen's remote for CarPlay on the dash. A press goes to zt_keyd 11 (`PRESS J1 SHORT`),
/// which tells rx368 of a button exactly as if it were one on the handlebar. The names used are of
/// buttons this bike does not have, so the rider's own buttons keep what they do.
enum DashRemoteKeys {
    private static let enabledKey = "dashRemote"
    /// The first zt_keyd that takes presses.
    static let version = 11
    /// The dash's Connection page, the only one on which rx368 takes keys.
    static let page = 4

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Whether the bike has the joystick; one whose model is not known, if its ways were taught.
    static var hasJoystick: Bool {
        DashModel.saved.map { $0.pad == .joystick } ?? !JoystickWays.saved.signals.isEmpty
    }

    static func names(hasJoystick: Bool) -> [String] { hasJoystick ? ["MOD", "SET", "BACK"] : ["J1", "J2", "J3"] }

    /// What zt_keyd is told, `J1 SHORT`.
    static func press(_ button: DashRemoteButton, hasJoystick: Bool = DashRemoteKeys.hasJoystick) -> String {
        let place = DashRemoteButton.allCases.firstIndex(of: button) ?? 0
        return names(hasJoystick: hasJoystick)[place / 2] + (place % 2 == 0 ? " SHORT" : " LONG")
    }

    /// Their lines in rx368's settings file. Pressed twice they stay two presses.
    static func settings(hasJoystick: Bool) -> [String] {
        DashRemoteButton.allCases.map { "key=\(press($0, hasJoystick: hasJoystick)) \($0.rawValue)" }
            + names(hasJoystick: hasJoystick).map { "key=\($0) DOUBLE none" }
    }

    /// One press, on a connection of its own: the app sleeps between two of them. zt_keyd says the
    /// page as it answers, and repeats the press to all once it has taken it.
    static func send(_ press: String, host: String = HandlebarKeys.dashHost, port: UInt16 = HandlebarKeys.port,
                     within seconds: TimeInterval = 4) async -> DashRemoteNote {
        let client = DashKeyClient(host: host, port: port)
        let (messages, stream) = AsyncStream<DashKeyMessage>.makeStream()
        client.onMessage = { stream.yield($0) }
        client.start()
        let limit = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            stream.finish()
        }
        defer {
            limit.cancel()
            client.stop()
        }
        let taken = DashKeyMessage(line: "KEY " + press)
        var shown: Int?
        for await message in messages {
            switch message {
            case let .hello(version):
                guard version >= Self.version else { return .outdated }
                client.press(press)
            case let .mode(mode): shown = mode
            case _ where message == taken: return shown == page ? .ready : .openPage
            default: break
            }
        }
        return .offline
    }
}

/// Puts the remote on the Lock Screen while the phone is on the bike's Wi-Fi. iOS lets an app start
/// one only while it is open, so the rider opens the app once after key-on.
@MainActor
@available(iOS 18.0, *)
final class DashRemote: ObservableObject {
    static let shared = DashRemote()

    @Published private(set) var isOn = DashRemoteKeys.isEnabled
    @Published private(set) var isWorking = false
    /// Why it could not be turned on.
    @Published private(set) var problem = ""

    private var following: AnyCancellable?
    private var ending: Task<Void, Never>?

    private init() {}

    /// At every launch, also the ones a press on the Lock Screen makes.
    static func install() {
        DashRemoteIntent.send = { await DashRemote.shared.press($0) }
        if DashRemoteKeys.isEnabled { shared.follow() }
    }

    static var isAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    // MARK: On and off

    /// The dash needs zt_keyd 11 and to know what the remote's buttons do.
    func turnOn() async {
        guard !isWorking else { return }
        isWorking = true
        problem = ""
        defer { isWorking = false }
        do {
            try await DashNetwork.shared.reach()
            try await HandlebarKeysSetup.offMain {
                let shell = try HandlebarKeysSetup.connectToDash()
                defer { shell.close() }
                if try !HandlebarKeysSetup.hasKeys(with: shell) { try HandlebarKeysSetup.bringKeys(with: shell) { _ in } }
            }
            DashRemoteKeys.isEnabled = true
            guard await DashCarPlaySettings.shared.deliver() else {
                throw SetupError(String(localized: "บันทึกลงจอไม่สำเร็จ ลองอีกครั้ง"))
            }
            isOn = true
            follow()
        } catch {
            DashRemoteKeys.isEnabled = false
            problem = error.localizedDescription
            EventLog.record("DASH", "Remote: " + error.localizedDescription)
        }
    }

    func turnOff() {
        DashRemoteKeys.isEnabled = false
        isOn = false
        problem = ""
        following = nil
        end()
        DashCarPlaySettings.shared.send()
    }

    // MARK: On the Lock Screen

    private func follow() {
        guard following == nil else { return refresh(isOnDash: DashNetwork.shared.isOnDash) }
        let opened = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in () }.prepend(())
        following = DashNetwork.shared.$isOnDash.combineLatest(opened)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isOnDash, _ in Task { @MainActor in self?.refresh(isOnDash: isOnDash) } }
    }

    private func refresh(isOnDash: Bool) {
        ending?.cancel()
        ending = nil
        guard isOnDash, DashCarPlay.isInstalled else {
            // the Wi-Fi comes and goes for a moment, and one ended while riding cannot come back
            ending = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if !Task.isCancelled { self?.end() }
            }
            return
        }
        guard DashRemoteKeys.isEnabled, UIApplication.shared.applicationState == .active, Self.isAllowed else { return }
        DashCarPlaySettings.shared.send()   // the rider may have changed the bike's model since
        guard !Activity<DashRemoteAttributes>.activities.contains(where: { $0.activityState == .active }) else { return }
        do {
            _ = try Activity.request(attributes: DashRemoteAttributes(),
                                     content: ActivityContent(state: .init(note: .ready), staleDate: nil), pushType: nil)
        } catch {
            EventLog.record("DASH", "Remote: " + error.localizedDescription)
        }
    }

    private func end() {
        for activity in Activity<DashRemoteAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func press(_ button: DashRemoteButton) async {
        let note = await DashRemoteKeys.send(DashRemoteKeys.press(button))
        if note != .ready { EventLog.record("DASH", "Remote \(button.rawValue): \(note.rawValue)") }
        for activity in Activity<DashRemoteAttributes>.activities where activity.content.state.note != note {
            await activity.update(ActivityContent(state: .init(note: note), staleDate: nil))
        }
    }
}
