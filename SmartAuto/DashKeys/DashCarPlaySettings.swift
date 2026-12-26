import Foundation

/// Brings the rider's button choices to CarPlay on the dash: at once when the phone is on the
/// bike's Wi-Fi, else the next time a page about the buttons is open there.
@MainActor
final class DashCarPlaySettings: ObservableObject {
    enum State { case waiting, sending, there }

    static let shared = DashCarPlaySettings()
    private static let sentKey = "dashCarPlaySettings"

    @Published private(set) var state: State = .waiting
    private var again = false

    private init() { state = isThere(DashCarPlay.settings()) ? .there : .waiting }

    var text: String {
        switch state {
        case .there: String(localized: "บันทึกลงจอแล้ว")
        case .sending: String(localized: "กำลังบันทึกลงจอ")
        case .waiting: String(localized: "จะบันทึกลงจอเมื่อต่อ Wi-Fi รถ")
        }
    }

    private func isThere(_ settings: Data) -> Bool {
        UserDefaults.standard.data(forKey: Self.sentKey) == settings
    }

    func sent(_ settings: Data) {
        UserDefaults.standard.set(settings, forKey: Self.sentKey)
        state = isThere(DashCarPlay.settings()) ? .there : .waiting
    }

    /// Sends them and waits until the dash has them, or did not take them.
    func deliver() async -> Bool {
        send()
        while state == .sending { try? await Task.sleep(nanoseconds: 200_000_000) }
        return state == .there
    }

    /// CarPlay is away for a moment while the dash takes them, so only what is new is sent.
    func send() {
        guard DashCarPlay.isInstalled, !DashCarPlay.isOutdated else { return }   // an update brings them along
        let settings = DashCarPlay.settings()
        guard !isThere(settings) else { return state = .there }
        guard state != .sending else { return again = true }
        guard DashNetwork.shared.isOnDash else { return state = .waiting }
        state = .sending
        Task {
            let done = (try? await HandlebarKeysSetup.offMain { () -> Bool in
                let shell = try HandlebarKeysSetup.connectToDash()
                defer { shell.close() }
                _ = try shell.sh("rm -rf \(DashCarPlay.directory) && mkdir -p \(DashCarPlay.directory)")
                try shell.put(try DashCarPlay.file("carplay368_setup.sh"), to: DashCarPlay.script)
                try shell.put(settings, to: DashCarPlay.directory + "/carplay368.conf")
                let said = try shell.run("sh \(DashCarPlay.script) settings; rm -rf \(DashCarPlay.directory)", timeout: 60).output
                return HandlebarKeysSetup.verdict(said) == "OK settings"
            }) ?? false
            state = .waiting
            if done { sent(settings) }
            if again {
                again = false
                send()
            }
        }
    }
}
