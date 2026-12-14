import Foundation
import Network

/// The handlebar buttons through zt_keyd, a small read-only program this app installs on the dash
/// (bundled in ztkeyd/, built and tested in the Zontes project's tools/zt_keyd). The stock dash
/// keeps MOD and SET to itself; zt_keyd reads them from the dashboard program's memory and serves
/// them on TCP 7790.
enum HandlebarKeys {
    static let port: UInt16 = 7790

    /// The dash, found the way the CarPlay screen finds it.
    static var dashHost: String {
        let override = SharedStore.dashAddressOverride
        if !override.isEmpty { return override }
        return DashLocator.wifiGatewayGuess() ?? "192.168.3.1"
    }
}

struct HandlebarKey: Equatable, Codable {
    enum Button: String, CaseIterable, Codable {
        case mod = "MOD", set = "SET", ok = "OK"
        case up = "UP", down = "DOWN", left = "LEFT", right = "RIGHT"

        var isDirection: Bool {
            switch self {
            case .up, .down, .left, .right: return true
            default: return false
            }
        }

        static func forModel(_ model: DashModel?) -> [Self] {
            guard let pad = HandlebarPad(model: model) else { return [.mod, .set, .ok] }
            return pad.usesJoystick ? [.ok, .up, .down, .left, .right] : [.mod, .set]
        }
    }
    enum Press: String, Codable { case short = "SHORT", long = "LONG" }

    let button: Button
    let press: Press
}

/// zt_keyd's state, as it reports it.
enum DashKeyStatus: String {
    case ready        // reading the buttons
    case waiting      // the dashboard program is not running
    case searching    // it is still starting
    case unsupported  // a dashboard program zt_keyd does not know: it reads nothing
}

/// One line from the vehicle data sender or the button-only display source.
enum DashKeyMessage: Equatable {
    case hello(version: Int)
    /// Dedicated display SDK sender. It never advertises an installed zt_keyd or vehicle telemetry.
    case buttons(version: Int, model: String)
    /// Unnamed projection controls never imply a default action.
    case controls(model: String, layout: UInt16)
    case control(code: UInt16, press: HandlebarKey.Press)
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
        case ("CONTROLS", _):
            // A malformed greeting must also invalidate any previous session.
            guard words.count == 4, words[1] == "1", let layout = UInt16(words[3]),
                  layout != 0, String(layout) == words[3] else {
                self = .controls(model: "", layout: 0)
                return
            }
            self = .controls(model: words[2], layout: layout)
        case ("CONTROL", 3):
            guard let code = UInt16(words[1]), code != 0, String(code) == words[1],
                  let press = HandlebarKey.Press(rawValue: words[2]) else { return nil }
            self = .control(code: code, press: press)
        case ("BUTTONS", 3):
            self = .buttons(version: Int(words[1]) ?? -1, model: words[2])
        case ("ZTKEYD", 2):
            guard let version = Int(words[1]) else { return nil }
            self = .hello(version: version)
        case ("STATUS", 2):
            guard let status = DashKeyStatus(rawValue: words[1]) else { return nil }
            self = .status(status)
        case ("KEY", 3):
            guard let button = HandlebarKey.Button(rawValue: words[1]),
                  let press = HandlebarKey.Press(rawValue: words[2]) else { return nil }
            self = .key(HandlebarKey(button: button, press: press))
        case ("RAW", 2):
            guard words[1].utf8.count == 2, words[1].allSatisfy(\.isHexDigit),
                  let value = UInt8(words[1], radix: 16) else { return nil }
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

/// Require a recognised greeting and a ready sender on every TCP connection.
struct DashSenderSession {
    private(set) var version: Int?
    private(set) var buttonModel: DashModel?
    private(set) var controlLayout: UInt16?
    let allowButtons: Bool
    private(set) var ready = false

    init(allowButtons: Bool = false) {
        self.allowButtons = allowButtons
    }

    /// Only classify rejected button records. Never retain the line or classify DATA as a key.
    func rejectedButton(line: String, message: DashKeyMessage?) -> DashButtonTrial.Signal? {
        let source: DashButtonTrial.Source
        switch line.split(whereSeparator: { $0.isWhitespace }).first {
        case "KEY": source = .sender
        case "CONTROL": source = .control
        case "RAW": source = .raw
        default: return nil
        }
        guard message != nil else { return .rejected(source, .malformed) }
        if version == nil && buttonModel == nil { return .rejected(source, .noGreeting) }
        if !ready { return .rejected(source, .notReady) }
        if (source == .control) != (controlLayout != nil) || (source == .raw && version == nil) {
            return .rejected(source, .wrongProtocol)
        }
        return .rejected(source, .unsupportedButton)
    }

    mutating func accept(_ message: DashKeyMessage) -> Bool {
        switch message {
        case let .controls(model, layout):
            ready = false
            version = nil
            buttonModel = allowButtons && layout != 0 && ["368D", "368K", DashModel.g368ETC.reportKey].contains(model)
                ? DashModel.all.first { $0.reportKey == model && $0.canPairButtons } : nil
            controlLayout = buttonModel != nil ? layout : nil
            return buttonModel != nil
        case let .control(code, _):
            return ready && controlLayout != nil && code != 0
        case let .buttons(protocolVersion, model):
            controlLayout = nil
            ready = false
            version = nil
            buttonModel = allowButtons && protocolVersion == 1
                ? DashModel.all.first { $0.reportKey == model && HandlebarPad(model: $0) != nil } : nil
            return buttonModel != nil
        case let .hello(version):
            controlLayout = nil
            ready = false
            buttonModel = nil
            self.version = (1...DashKeyClient.currentVersion).contains(version) ? version : nil
            return self.version != nil
        case let .status(status):
            guard version != nil || buttonModel != nil else { return false }
            ready = status == .ready
            return true
        case .alive: return ready || buttonModel != nil
        case .key(let key):
            guard ready, controlLayout == nil else { return false }
            if let buttonModel { return HandlebarKey.Button.forModel(buttonModel).contains(key.button) }
            return version != nil && !key.button.isDirection
        case .data: return ready && (version ?? 0) >= 3
        case .mode: return ready && (version ?? 0) >= 2
        case .raw: return ready && version != nil
        }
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
    static let currentVersion = 4

    var onLink: ((Link) -> Void)?
    var onMessage: ((DashKeyMessage) -> Void)?
    var onIssue: ((String?) -> Void)?
    var onRejectedButton: ((DashButtonTrial.Signal) -> Void)?

    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "smartauto.dash-keys")
    private var connection: NWConnection?
    private var buffer = Data()
    private var session = DashSenderSession()
    private let reconnect: Bool
    private let allowButtons: Bool
    private var running = false
    private var lastHeard = Date()
    private var waitingReason: String?
    private var link: Link?
    private var watchdog: DispatchSourceTimer?

    /// zt_keyd says ALIVE every 5 s; this much silence means the link is gone.
    private static let silence: TimeInterval = 12
    private static let retryDelay: TimeInterval = 3

    init(host: String = HandlebarKeys.dashHost, port: UInt16 = HandlebarKeys.port, reconnect: Bool = true,
         allowButtons: Bool = false) {
        self.host = host
        self.port = port
        self.reconnect = reconnect
        self.allowButtons = allowButtons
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
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredInterfaceType = .wifi   // never try the dash's address over cellular
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        self.connection = connection
        session = DashSenderSession(allowButtons: allowButtons)
        waitingReason = nil
        buffer.removeAll()
        lastHeard = Date()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready:
                if self.waitingReason != nil { self.reportIssue(nil) }
                self.waitingReason = nil
                self.lastHeard = Date()
                self.receive(on: connection)
            case let .waiting(error):
                // DHCP can finish before the route becomes usable. The watchdog bounds the wait.
                self.waitingReason = ClusterShell.Failure.code(error)
                self.reportIssue(self.waitingReason)
            case let .failed(error):
                self.drop(connection, reason: ClusterShell.Failure.code(error))
            default:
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
                self.drop(connection, reason: error.map(ClusterShell.Failure.code) ?? "closed")
            } else {
                self.receive(on: connection)
            }
        }
    }

    private func readLines() {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            let parsed = DashKeyMessage(line: line)
            guard let message = parsed, session.accept(message) else {
                if allowButtons, let signal = session.rejectedButton(line: line, message: parsed) {
                    DispatchQueue.main.async { [weak self] in self?.onRejectedButton?(signal) }
                }
                guard let message = parsed else { continue }
                switch message {
                case .hello, .buttons, .controls:
                    // Clear any previously advertised source immediately on a bad greeting.
                    if allowButtons { report(.offline) }
                    if case .hello = message { reportIssue("unknown_sender_version") }
                    else { reportIssue("unknown_button_source") }
                default: break
                }
                continue
            }
            switch message {
            case .hello, .buttons, .controls: report(.connected(nil))
            case let .status(status): report(.connected(status))
            default: break
            }
            DispatchQueue.main.async { [weak self] in self?.onMessage?(message) }
        }
        if buffer.count > 4096 { buffer.removeAll() }   // not zt_keyd
    }

    private func checkSilence() {
        guard let connection, Date().timeIntervalSince(lastHeard) > Self.silence else { return }
        drop(connection, reason: waitingReason ?? (session.version == nil && session.buttonModel == nil ? "no_greeting" : "silent"))
    }

    private func reportIssue(_ reason: String?) {
        DispatchQueue.main.async { [weak self] in self?.onIssue?(reason) }
    }

    private func drop(_ connection: NWConnection, reason: String) {
        guard connection === self.connection else { return }
        reportIssue(reason)
        connection.cancel()
        self.connection = nil
        report(.offline)
        guard reconnect else { return }
        queue.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in self?.connect() }
    }

    private func report(_ new: Link) {
        guard new != link else { return }
        link = new
        DispatchQueue.main.async { [weak self] in self?.onLink?(new) }
    }
}
