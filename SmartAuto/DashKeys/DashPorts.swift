import Foundation
import Network

/// Which TCP ports a dash answers on. For a dash that refuses the installer's telnet: the team
/// needs another way in to run zt_keyd there, and this shows which doors exist. Connects only;
/// sends nothing.
enum DashPorts {
    /// Telnet and its usual stand-ins, ssh, adb, web and RTSP servers, the factory Wi-Fi OTA
    /// receiver (8081, which unpacks and runs an update as root even where telnet is closed), the
    /// dash's own HTTP server (7686: the official app's control and DVR endpoint on 192.168.3.1,
    /// open on the 368G whenever telnet is), the EasyConn port and zt_keyd. 7686 answering where
    /// telnet is refused says the dash is reachable on a model we cannot install on yet.
    static let candidates: [UInt16] = [21, 22, 23, 80, 443, 554, 2323, 4444, 5555, 7686, 7790,
                                       8000, 8080, 8081, 8082, 8089, 8888, 10930]

    enum Answer: String {
        case open, refused, silent
    }

    /// Blocking; call it off the main thread. Every port at once, at most `seconds` in all.
    static func scan(host: String, ports: [UInt16] = candidates, seconds: TimeInterval = 4) -> [UInt16: Answer] {
        let lock = NSLock()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "smartauto.dash-ports")
        var answers: [UInt16: Answer] = [:]
        var connections: [NWConnection] = []

        for port in ports {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = Int(seconds)
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort,
                                          using: ClusterShell.parameters(tcp))
            connections.append(connection)
            group.enter()
            var answered = false
            func answer(_ value: Answer) {
                lock.lock()
                defer { lock.unlock() }
                guard !answered else { return }
                answered = true
                answers[port] = value
                group.leave()
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: answer(.open)
                case .waiting(.posix(.ECONNREFUSED)), .failed(.posix(.ECONNREFUSED)): answer(.refused)
                case .failed, .cancelled: answer(.silent)
                default: break
                }
            }
            connection.start(queue: queue)
        }
        _ = group.wait(timeout: .now() + seconds + 1)
        connections.forEach { $0.cancel() }
        lock.lock()
        defer { lock.unlock() }
        var result = answers
        for port in ports where result[port] == nil { result[port] = .silent }
        return result
    }

    /// "22 open, 23 refused, …" in port order.
    static func summary(_ answers: [UInt16: Answer]) -> String {
        answers.keys.sorted().map { "\($0) \(answers[$0]!.rawValue)" }.joined(separator: ", ")
    }
}
