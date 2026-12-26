import Foundation
import Network

/// The handlebar buttons through zt_keyd, a small read-only program this app installs on the dash
/// (bundled in ztkeyd/, built and tested in the Zontes project's tools/zt_keyd). The stock dash
/// keeps MOD and SET to itself; zt_keyd reads them from the dashboard program's memory and serves
/// them on TCP 7790.
enum HandlebarKeys {
    static let port: UInt16 = 7790
    private static let installedKey = "handlebarKeysInstalled"

    /// Set by the installer; the app listens for the buttons only then.
    static var isInstalled: Bool {
        get { UserDefaults.standard.bool(forKey: installedKey) }
        set { UserDefaults.standard.set(newValue, forKey: installedKey) }
    }

    /// The dash: the `.1` of its own Wi-Fi.
    static var dashHost: String {
        let override = SharedStore.dashAddressOverride
        if !override.isEmpty { return override }
        return DashLocator.wifiGatewayGuess() ?? "192.168.3.1"
    }
}

struct HandlebarKey: Equatable {
    /// MOD and SET (all a V1 switch has), OK, BACK, and the four ways of the ETC dash's joystick.
    enum Button: String, CaseIterable {
        case mod = "MOD", set = "SET", ok = "OK", back = "BACK"
        case up = "UP", down = "DOWN", left = "LEFT", right = "RIGHT"

        /// The buttons of a bike without the joystick, and of one whose model is not known.
        static let classic: [Button] = [.mod, .set, .ok, .back]

        var isDirection: Bool { !Self.classic.contains(self) }

        var title: String {
            switch self {
            case .mod, .set, .ok, .back: rawValue
            case .up: String(localized: "โยกขึ้น")
            case .down: String(localized: "โยกลง")
            case .left: String(localized: "โยกซ้าย")
            case .right: String(localized: "โยกขวา")
            }
        }
    }
    enum Press: String { case short = "SHORT", long = "LONG" }

    let button: Button
    let press: Press

    /// zt_keyd names the pairs of the buttons byte (MOD, SET, OK, BACK; 1 short, 2 long each). Both
    /// bits of a pair is a switch this app does not know yet.
    static func isUnknown(raw: UInt8) -> Bool {
        [0, 2, 4, 6].contains { shift in ((raw >> shift) & 0x03) == 0x03 }
    }
}

/// The turn signals, as zt_keyd 8 reports them (byte 31 of the MCU frame): `both` is the hazards.
enum TurnSignal: String, Equatable {
    case off, left, right, both
}

/// zt_keyd's state, as it reports it.
enum DashKeyStatus: String {
    case ready        // reading the buttons
    case waiting      // the dashboard program is not running
    case searching    // it is still starting
    case unsupported  // a dashboard program zt_keyd does not know: it reads nothing
}

/// One line from zt_keyd.
enum DashKeyMessage: Equatable {
    case hello(version: Int)
    /// The set of the profile file zt_keyd read; 0 when it uses only the builds it was made with
    /// (zt_keyd 6 and later).
    case profiles(Int)
    case status(DashKeyStatus)
    case key(HandlebarKey)
    /// One of the joystick's four signals (`KEY J1`…`J4`, zt_keyd 8); JoystickWays says which way.
    case joystick(Int, HandlebarKey.Press)
    /// The turn signals (`TURN …`, zt_keyd 8), sent to every client on connect and on change.
    case turn(TurnSignal)
    case raw(UInt8)
    /// The page the dash shows, byte 20 of the MCU's frame (zt_keyd 2 and later).
    case mode(Int)
    /// What the dash shows of the bike, `name=value` raw (zt_keyd 3 and later): BikeReading.
    case data([String: String])
    /// What zt_keyd 7 reports to a phone that asked to watch (`WATCH`): the dash's values as they
    /// change (`FIELD …`, `SD …`), its input devices (`INPUT …`) and a summary (`WATCHING …`); and
    /// zt_keyd 8's joystick byte (`JOY …`) and turn signals (`TURN …`). Kept as written for the team.
    case watch(String)
    case alive

    init?(line: String) {
        let words = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        switch (words.first ?? "", words.count) {
        case ("ZTKEYD", 2):
            guard let version = Int(words[1]) else { return nil }
            self = .hello(version: version)
        case ("PROFILES", 2):
            guard let set = Int(words[1]), set >= 0 else { return nil }
            self = .profiles(set)
        case ("STATUS", 2):
            guard let status = DashKeyStatus(rawValue: words[1]) else { return nil }
            self = .status(status)
        case ("KEY", 3):
            guard let press = HandlebarKey.Press(rawValue: words[2]) else { return nil }
            if let signal = ["J1", "J2", "J3", "J4"].firstIndex(of: words[1]) {
                self = .joystick(signal + 1, press)
                return
            }
            guard let button = HandlebarKey.Button(rawValue: words[1]) else { return nil }
            self = .key(HandlebarKey(button: button, press: press))
        case ("RAW", 2):
            guard let value = UInt8(words[1], radix: 16) else { return nil }
            self = .raw(value)
        case ("MODE", 2):
            guard let mode = Int(words[1]), (0 ... 255).contains(mode) else { return nil }
            self = .mode(mode)
        case ("ALIVE", 1):
            self = .alive
        case ("TURN", 2):
            guard let turn = TurnSignal(rawValue: words[1]) else { return nil }
            self = .turn(turn)
        case ("FIELD", 2...), ("INPUT", 2...), ("WATCHING", 1...), ("SD", 2...), ("JOY", 2):
            self = .watch(words.joined(separator: " "))
        case ("DATA", 2...):
            var fields: [String: String] = [:]
            for word in words.dropFirst() {
                let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, !pair[0].isEmpty else { return nil }
                fields[pair[0]] = pair[1]
            }
            self = .data(fields)
        default:
            return nil
        }
    }
}

/// Whether the dash should get the installer again: it runs an older zt_keyd than the app
/// carries, or it cannot read this dashboard program while the app has newer profiles than it.
struct DashKeyUpdateCheck {
    private var version: Int?
    private var profiles = 0
    private var unsupported = false
    private let latest: Int
    private let required: Int

    init(latestProfiles: Int? = DashConfig.profiles?.set, requiredVersion: Int = DashKeyClient.requiredVersion) {
        latest = latestProfiles ?? 0
        required = requiredVersion
    }

    mutating func receive(_ message: DashKeyMessage) {
        switch message {
        case let .hello(version):
            self.version = version
            profiles = 0
            unsupported = false
        case let .profiles(set): profiles = set
        case let .status(status): unsupported = status == .unsupported
        default: break
        }
    }

    var needsUpdate: Bool {
        guard let version else { return false }
        return version < required || (unsupported && profiles < latest)
    }
}

/// Stays connected to zt_keyd while a ride or a page needs it, reconnecting by itself.
/// Callbacks come on the main queue.
final class DashKeyClient {
    enum Link: Equatable {
        case offline
        case connecting
        case connected(DashKeyStatus?)
    }

    /// The newest zt_keyd this app carries. An older one on the dash keeps working; the
    /// settings screen offers the update.
    static let currentVersion = 11

    /// The oldest zt_keyd worth asking the rider to replace. Versions 7 and 8 add
    /// only the joystick, and 10 the tyres, service distance and altitude of the ETC dashes that
    /// have it, so only joystick bikes are asked to update for them. The rear camera
    /// and CarPlay on the dash bring the newest by themselves (HandlebarKeysSetup.bringKeys).
    static var requiredVersion: Int { DashModel.saved?.pad == .joystick ? 10 : 6 }

    /// Asks zt_keyd 7 to report the dash's values as they change, on this and every later
    /// connection, until turned off (an older zt_keyd ignores it).
    func watch(_ on: Bool) {
        queue.async { [self] in
            guard watching != on else { return }
            watching = on
            if on, let connection, case .ready = connection.state { sendWatch(on: connection) }
            // off: the next connection simply does not ask; zt_keyd stops when this one closes
        }
    }

    /// Has zt_keyd 11 act as if a button was pressed, `J1 SHORT` (DashRemoteKeys).
    func press(_ press: String) {
        queue.async { [self] in
            connection?.send(content: Data("PRESS \(press)\n".utf8), completion: .contentProcessed { _ in })
        }
    }

    var onLink: ((Link) -> Void)?
    var onMessage: ((DashKeyMessage) -> Void)?

    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "smartauto.dash-keys")
    private var connection: NWConnection?
    private var buffer = Data()
    private var running = false
    private var lastHeard = Date()
    private var startedAt = Date()
    private var failures = 0
    private var link: Link?
    private var watchdog: DispatchSourceTimer?
    private var watching = false

    /// zt_keyd says ALIVE every 5 s; this much silence means the link is gone.
    private static let silence: TimeInterval = 12
    /// A connection not ready by then starts over (a waiting one retries by itself meanwhile).
    private static let connectWindow: TimeInterval = 8
    /// Soon after a drop, then less often while the dash stays away.
    private static func retryDelay(after failures: Int) -> TimeInterval { failures < 3 ? 1 : 3 }

    init(host: String = HandlebarKeys.dashHost, port: UInt16 = HandlebarKeys.port) {
        self.host = host
        self.port = port
    }

    deinit {
        watchdog?.cancel()
        connection?.cancel()
    }

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in self?.checkSilence() }
            timer.resume()
            watchdog = timer
            connect()
        }
    }

    func stop() {
        queue.async { [self] in
            running = false
            watchdog?.cancel()
            watchdog = nil
            connection?.cancel()
            connection = nil
        }
    }

    private func connect() {
        guard running, connection == nil, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        report(.connecting)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 4
        tcp.noDelay = true
        // never over cellular (ClusterShell.parameters)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: ClusterShell.parameters(tcp))
        self.connection = connection
        buffer.removeAll()
        lastHeard = Date()
        startedAt = Date()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready:
                self.lastHeard = Date()
                self.receive(on: connection)
            case .failed, .waiting(.posix(.ECONNREFUSED)):
                // refused: zt_keyd is not listening yet (the dash is still starting). A fresh try
                // in a second beats waiting, as Network framework retries only on a path change.
                self.drop(connection)
            default:
                // .waiting: the phone may still be settling on the bike's Wi-Fi; Network
                // framework tries again when the path changes, the watchdog bounds the wait
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, connection === self.connection else { return }
            if let data, !data.isEmpty {
                self.lastHeard = Date()
                self.buffer.append(data)
                self.readLines()
            }
            if isComplete || error != nil {
                self.drop(connection)
            } else {
                self.receive(on: connection)
            }
        }
    }

    private func readLines() {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let message = DashKeyMessage(line: line) else { continue }
            switch message {
            case .hello:
                failures = 0
                report(.connected(nil))
                if watching, let connection { sendWatch(on: connection) }
            case let .status(status): report(.connected(status))
            default: break
            }
            DispatchQueue.main.async { [weak self] in self?.onMessage?(message) }
        }
        if buffer.count > 4096 { buffer.removeAll() }   // not zt_keyd
    }

    private func sendWatch(on connection: NWConnection) {
        connection.send(content: Data("WATCH\n".utf8), completion: .contentProcessed { _ in })
    }

    private func checkSilence() {
        guard let connection else { return }
        if case .ready = connection.state {
            if Date().timeIntervalSince(lastHeard) > Self.silence { drop(connection) }
        } else if Date().timeIntervalSince(startedAt) > Self.connectWindow {
            drop(connection)
        }
    }

    private func drop(_ connection: NWConnection) {
        guard connection === self.connection else { return }
        connection.cancel()
        self.connection = nil
        report(.offline)
        failures += 1
        queue.asyncAfter(deadline: .now() + Self.retryDelay(after: failures)) { [weak self] in self?.connect() }
    }

    private func report(_ new: Link) {
        guard new != link else { return }
        link = new
        DispatchQueue.main.async { [weak self] in self?.onLink?(new) }
    }
}
