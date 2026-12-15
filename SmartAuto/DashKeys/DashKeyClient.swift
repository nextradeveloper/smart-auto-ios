import Foundation
import Network

/// The handlebar buttons through zt_keyd, a small read-only program this app installs on the dash
/// (bundled in ztkeyd/, built and tested in the Zontes project's tools/zt_keyd). The stock dash
/// keeps MOD and SET to itself; zt_keyd reads them from the dashboard program's memory and serves
/// them on TCP 7790.
enum HandlebarKeys {
    static let port: UInt16 = 7790
    private static let installedKey = "handlebarKeysInstalled"

    /// Set by the installer; CarPlay listens for the buttons only then.
    static var isInstalled: Bool {
        get { UserDefaults.standard.bool(forKey: installedKey) }
        set { UserDefaults.standard.set(newValue, forKey: installedKey) }
    }

    /// The dash, found the way the CarPlay screen finds it.
    static var dashHost: String {
        let override = SharedStore.dashAddressOverride
        if !override.isEmpty { return override }
        return DashLocator.wifiGatewayGuess() ?? "192.168.3.1"
    }
}

struct HandlebarKey: Equatable {
    enum Button: String, CaseIterable { case mod = "MOD", set = "SET", ok = "OK" }
    enum Press: String { case short = "SHORT", long = "LONG" }

    let button: Button
    let press: Press

    /// zt_keyd names bits 0-5 of the buttons byte (MOD, SET, OK; 1 short, 2 long each). Any other
    /// bit, or both bits of a pair, is a switch this app does not know yet.
    static func isUnknown(raw: UInt8) -> Bool {
        if (raw & 0xC0) != 0 { return true }
        return [0, 2, 4].contains { shift in ((raw >> shift) & 0x03) == 0x03 }
    }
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
    case raw(UInt8)
    /// The page the dash shows, byte 20 of the MCU's frame (zt_keyd 2 and later).
    case mode(Int)
    /// What the dash shows of the bike, `name=value` raw (zt_keyd 3 and later): BikeReading.
    case data([String: String])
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
            guard let button = HandlebarKey.Button(rawValue: words[1]),
                  let press = HandlebarKey.Press(rawValue: words[2]) else { return nil }
            self = .key(HandlebarKey(button: button, press: press))
        case ("RAW", 2):
            guard let value = UInt8(words[1], radix: 16) else { return nil }
            self = .raw(value)
        case ("MODE", 2):
            guard let mode = Int(words[1]), (0 ... 255).contains(mode) else { return nil }
            self = .mode(mode)
        case ("ALIVE", 1):
            self = .alive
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

    init(latestProfiles: Int? = DashConfig.profiles?.set) {
        latest = latestProfiles ?? 0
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
        return version < DashKeyClient.currentVersion || (unsupported && profiles < latest)
    }
}

/// Stays connected to zt_keyd while CarPlay or the button test needs it, reconnecting by itself.
/// Callbacks come on the main queue.
final class DashKeyClient {
    enum Link: Equatable {
        case offline
        case connecting
        case connected(DashKeyStatus?)
    }

    /// The newest zt_keyd this app carries. An older one on the dash keeps working; the
    /// settings screen offers the update.
    static let currentVersion = 6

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
            case let .status(status): report(.connected(status))
            default: break
            }
            DispatchQueue.main.async { [weak self] in self?.onMessage?(message) }
        }
        if buffer.count > 4096 { buffer.removeAll() }   // not zt_keyd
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
