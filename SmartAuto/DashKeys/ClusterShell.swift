import CryptoKit
import Foundation
import Network

/// Strips telnet negotiation from what the dash's busybox telnetd sends, refusing every option
/// (busybox carries on regardless). Kept apart from the socket so it can be tested.
struct TelnetDecoder {
    private static let iac: UInt8 = 255
    private static let dont: UInt8 = 254
    private static let doOption: UInt8 = 253
    private static let wont: UInt8 = 252
    private static let will: UInt8 = 251
    private static let subnegotiation: UInt8 = 250
    private static let subnegotiationEnd: UInt8 = 240

    /// Bytes not yet decoded: a chunk may end in the middle of a sequence.
    private var pending: [UInt8] = []

    /// The shell output in `data`, and the refusals to send back.
    mutating func decode(_ data: Data) -> (output: Data, replies: Data) {
        let bytes = pending + [UInt8](data)
        var output = [UInt8]()
        var replies = [UInt8]()
        output.reserveCapacity(bytes.count)
        var i = 0
        let n = bytes.count
        scanning: while i < n {
            guard bytes[i] == Self.iac else {
                output.append(bytes[i])
                i += 1
                continue
            }
            guard i + 1 < n else { break }
            let command = bytes[i + 1]
            switch command {
            case Self.iac:
                output.append(Self.iac)
                i += 2
            case Self.doOption, Self.dont, Self.will, Self.wont:
                guard i + 2 < n else { break scanning }
                if command == Self.doOption { replies += [Self.iac, Self.wont, bytes[i + 2]] }
                if command == Self.will { replies += [Self.iac, Self.dont, bytes[i + 2]] }
                i += 3
            case Self.subnegotiation:
                var j = i + 2
                while j + 1 < n, !(bytes[j] == Self.iac && bytes[j + 1] == Self.subnegotiationEnd) { j += 1 }
                guard j + 1 < n else { break scanning }
                i = j + 2
            default:
                i += 2
            }
        }
        pending = Array(bytes[i...])
        return (Data(output), Data(replies))
    }
}

/// Waits for a dash connection to become ready. A connection that is "waiting" is not lost: the
/// phone may still be settling on the bike's Wi-Fi, and Network framework tries again by itself.
/// A refusal that lasts means the dash has no such service.
final class DashConnectionWait {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var result: Result<Void, ClusterShell.Failure>?
    private var waiting: NWError?
    private var refusedSince: Date?
    private let refusedFor: TimeInterval

    /// `refusedFor`: how long a steady refusal is given before it counts (the dash may still be
    /// starting its services just after the key is turned).
    init(refusedFor: TimeInterval = 6) {
        self.refusedFor = refusedFor
    }

    func update(_ state: NWConnection.State) {
        lock.lock()
        defer { lock.unlock() }
        guard result == nil else { return }
        switch state {
        case let .waiting(error):
            waiting = error
            if case .posix(.ECONNREFUSED) = error {
                let since = refusedSince ?? Date()
                refusedSince = since
                guard Date().timeIntervalSince(since) >= refusedFor else { return }
                result = .failure(.refused)
            } else {
                refusedSince = nil
                return
            }
        case .ready: result = .success(())
        case let .failed(error):
            if case .posix(.ECONNREFUSED) = error { result = .failure(.refused) }
            else { result = .failure(.network(error)) }
        case .cancelled: result = .failure(.closed)
        default: return
        }
        done.signal()
    }

    /// Ends the wait with `failure`, for a cause the state alone does not tell.
    func fail(_ failure: ClusterShell.Failure) {
        lock.lock()
        defer { lock.unlock() }
        guard result == nil else { return }
        result = .failure(failure)
        done.signal()
    }

    /// Blocks until ready, refused or `seconds` have passed.
    func wait(seconds: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(seconds)
        // a refusal is re-reported only when Network framework retries: look again now and then
        while done.wait(timeout: .now() + 0.5) == .timedOut, Date() < deadline {
            lock.lock()
            let refused = refusedSince.map { Date().timeIntervalSince($0) >= refusedFor } ?? false
            if refused, result == nil { result = .failure(.refused) }
            lock.unlock()
            if refused { break }
        }
        lock.lock()
        defer { lock.unlock() }
        let final = result ?? .failure(.network(waiting))
        result = final
        try final.get()
    }
}

/// A root shell on the dash over telnet, the way the Zontes project's tools/rcmd.py drives it:
/// busybox telnetd on port 23, root without a password on stock firmware. Each command is wrapped
/// in begin/end markers so its output and exit status stand apart from the prompt and the echo.
/// Blocking: use it off the main thread.
final class ClusterShell {
    enum Failure: LocalizedError {
        /// The dash answered but keeps its telnet port closed: nothing can be installed on it.
        case refused
        /// No way through to the dash (no route, no permission, no answer in time).
        case network(NWError?)
        /// The rider turned off Smart Auto's Local Network access (iOS calls it "network down").
        case localNetworkDenied
        case passwordProtected
        case noShell
        case timeout(String)
        case closed
        case uploadFailed(String)
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .refused: String(localized: "จอนี้ล็อกการติดตั้งไว้ ยังติดตั้งไม่ได้")
            case .passwordProtected: String(localized: "Wi-Fi จอมีรหัส ใส่รหัสที่หน้าจอรถ › Wi-Fi รถ")
            case .localNetworkDenied, .network(.some(.posix(.EACCES))), .network(.some(.posix(.EPERM))):
                String(localized: "เปิดสิทธิ์เครือข่ายภายใน (Local Network) ให้ Smart Auto ในการตั้งค่า iPhone")
            case .network: String(localized: "ต่อจอไม่ได้ ตรวจว่า iPhone ต่อ Wi-Fi ของรถอยู่และเปิดกุญแจแล้ว")
            case .noShell: String(localized: "จอตอบกลับไม่เหมือนจอ Zontes ที่รู้จัก")
            case .timeout: String(localized: "จอไม่ตอบสนอง ลองอีกครั้ง")
            case .closed: String(localized: "การเชื่อมต่อกับจอหลุดกลางทาง")
            case .uploadFailed: String(localized: "ส่งไฟล์ไปที่จอไม่สำเร็จ ลองอีกครั้งใกล้ ๆ รถ")
            case let .commandFailed(text): text
            }
        }
    }

    let timeout: TimeInterval
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "smartauto.cluster-shell")
    private let condition = NSCondition()
    private var inbox = Data()     // guarded by condition
    private var isClosed = false   // guarded by condition
    private var decoder = TelnetDecoder()
    private let tag = String(format: "%04x", Int.random(in: 0...0xffff))
    private var sequence = 0
    private var echoOff = false

    init(host: String, port: UInt16 = 23, timeout: TimeInterval = 10) throws {
        self.timeout = timeout
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 6
        tcp.noDelay = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw Failure.network(nil) }
        connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: Self.parameters(tcp))

        let ready = DashConnectionWait()
        connection.stateUpdateHandler = { [weak self] state in
            // A denied Local Network permission looks like "network down"; the path tells it apart.
            if case .waiting = state, self?.connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                ready.fail(.localNetworkDenied)
            } else {
                ready.update(state)
            }
            switch state {
            case .failed, .cancelled: self?.markClosed()
            default: break
            }
        }
        connection.start(queue: queue)
        do {
            try ready.wait(seconds: 12)
            receiveLoop()
            try login()
        } catch {
            connection.cancel()
            throw error
        }
    }

    /// Never over cellular, but not tied to the Wi-Fi interface either: on some dashes (368G ETC
    /// 2026) iOS calls a Wi-Fi-only path "down" while the plain route to the dash works.
    static func parameters(_ tcp: NWProtocolTCP.Options) -> NWParameters {
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    deinit { connection.cancel() }

    func close() { connection.cancel() }

    // MARK: Commands

    /// Runs one shell command line; returns its exit status and output. `stdin` (ASCII lines)
    /// is typed into the command's terminal and closed with Ctrl-D.
    @discardableResult
    func run(_ command: String, timeout: TimeInterval? = nil, stdin: Data? = nil,
             inputProgress: ((Double) -> Void)? = nil) throws -> (status: Int32, output: String) {
        let wait = timeout ?? self.timeout
        sequence += 1
        let id = "\(tag)\(sequence)"
        let begin = Data("__B\(id)__".utf8)
        let end = Data("__E\(id)__".utf8)
        // '' splits the markers so the terminal's echo of this line never matches them
        try send(Data("echo __B''\(id)__; \(command); echo __E''\(id)__$?\n".utf8))
        var buffer = Data()
        var start: Int?
        var scan = 0
        while true {
            if start == nil, let found = buffer.range(of: begin) {
                start = found.upperBound
                scan = found.upperBound
                // the marker shows the shell has left its line editor: the command reads the input now
                if let stdin { try feed(stdin, into: &buffer, progress: inputProgress) }
            }
            if let start {
                if let found = buffer.range(of: end, in: scan..<buffer.endIndex) {
                    if let status = Self.exitStatus(in: buffer, after: found.upperBound) {
                        var output = Self.text(buffer[start..<found.lowerBound])
                        if output.hasPrefix("\n") { output.removeFirst() }
                        return (status, output)
                    }
                    scan = found.lowerBound   // the status line is still arriving
                } else {
                    scan = max(start, buffer.endIndex - 64)
                }
            }
            guard let data = try receive(within: wait) else { throw Failure.timeout(command) }
            buffer.append(data)
        }
    }

    /// What the terminal sent, with plain line ends. The dash's Wi-Fi driver ends its lines in the kernel log
    /// with a CR of its own: after the terminal's there are two, and Swift takes a CR and LF that are left for one
    /// character that is no "\n", so that the script's last line hung on the line before it.
    static func text(_ bytes: Data) -> String {
        var plain = Data()
        plain.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte == 0x0A { while plain.last == 0x0D { plain.removeLast() } }
            plain.append(byte)
        }
        return String(decoding: plain, as: UTF8.self)
    }

    /// Output of a command that must succeed.
    func sh(_ command: String, timeout: TimeInterval? = nil) throws -> String {
        let result = try run(command, timeout: timeout)
        guard result.status == 0 else {
            throw Failure.commandFailed(String(localized: "คำสั่งบนจอไม่สำเร็จ (\(result.status))"))
        }
        return result.output
    }

    /// Writes `data` to a file on the dash as base64 through the terminal, checked by MD5.
    func put(_ data: Data, to remote: String, progress: ((Double) -> Void)? = nil) throws {
        if !echoOff {
            try run("stty -echo")   // otherwise every uploaded byte comes back
            echoOff = true
        }
        let want = Self.md5(data)
        let text = Data(data.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed]).utf8)
        for _ in 0..<3 {
            let result = try run("base64 -d > \(remote)", timeout: 120, stdin: text, inputProgress: progress)
            let sum = try sh("md5sum \(remote)", timeout: 120).split(separator: " ").first.map(String.init)
            if result.status == 0, sum == want { return }
        }
        throw Failure.uploadFailed(remote)
    }

    /// Reads `count` blocks of 64 KiB from a file on the dash, starting at block `block`, as
    /// base64 through the terminal, checked by MD5. Fewer bytes at the end of the file.
    func read(_ remote: String, block: Int, count: Int) throws -> Data {
        if !echoOff {
            try run("stty -echo")
            echoOff = true
        }
        let dd = "dd if=\(remote) bs=65536 skip=\(block) count=\(count) 2>/dev/null"
        for _ in 0..<3 {
            let text = try sh("\(dd) | base64", timeout: 120)
            let sum = try sh("\(dd) | md5sum", timeout: 60).split(separator: " ").first.map(String.init)
            if let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters), Self.md5(data) == sum {
                return data
            }
        }
        throw Failure.commandFailed(String(localized: "อ่านไฟล์จากจอไม่สำเร็จ ลองอีกครั้งใกล้ ๆ รถ"))
    }

    static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The exit status after an end marker, once its whole line has arrived.
    private static func exitStatus(in buffer: Data, after index: Int) -> Int32? {
        var k = index
        var digits = ""
        while k < buffer.endIndex, (0x30...0x39).contains(buffer[k]) {
            digits.append(Character(UnicodeScalar(buffer[k])))
            k += 1
        }
        guard !digits.isEmpty, k < buffer.endIndex else { return nil }
        if buffer[k] == 0x0D {
            guard k + 1 < buffer.endIndex, buffer[k + 1] == 0x0A else { return nil }
        } else if buffer[k] != 0x0A {
            return nil
        }
        return Int32(digits)
    }

    // MARK: Session

    private func login() throws {
        var seen = try expect("ogin: ?$", within: 4)
        if seen.contains("ogin:") {
            try send(Data("root\n".utf8))
            seen = try expect("assword: ?$|[#$>] ?$", within: 3)
            if seen.contains("assword:") { throw Failure.passwordProtected }
        }
        // the prompt's format is unknown, so a marker round trip proves there is a shell
        do {
            try run("true", timeout: 5)
        } catch {
            throw Failure.noShell
        }
    }

    /// Reads until `pattern` matches or the line goes quiet.
    private func expect(_ pattern: String, within seconds: TimeInterval) throws -> String {
        let regex = try NSRegularExpression(pattern: pattern)
        var text = ""
        while regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil {
            guard let data = try receive(within: seconds) else { break }
            text += String(decoding: data, as: UTF8.self)
        }
        return text
    }

    /// Types `text` then Ctrl-D, collecting meanwhile whatever comes back.
    private func feed(_ text: Data, into buffer: inout Data, progress: ((Double) -> Void)?) throws {
        var payload = text
        if let last = payload.last, last != 0x0A { payload.append(0x0A) }   // Ctrl-D ends input only at a line start
        payload.append(0x04)
        let chunk = 16 * 1024
        var offset = 0
        while offset < payload.count {
            let next = min(offset + chunk, payload.count)
            try send(payload.subdata(in: offset..<next))
            offset = next
            progress?(Double(offset) / Double(payload.count))
            while let got = try receive(within: 0) { buffer.append(got) }
        }
    }

    // MARK: Socket

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let ended = isComplete || error != nil
            self.condition.lock()
            if let data, !data.isEmpty { self.inbox.append(data) }
            if ended { self.isClosed = true }
            self.condition.broadcast()
            self.condition.unlock()
            if !ended { self.receiveLoop() }
        }
    }

    private func markClosed() {
        condition.lock()
        isClosed = true
        condition.broadcast()
        condition.unlock()
    }

    /// The next shell output, or nil if nothing came within `seconds`.
    private func receive(within seconds: TimeInterval) throws -> Data? {
        condition.lock()
        let deadline = Date(timeIntervalSinceNow: seconds)
        while inbox.isEmpty, !isClosed {
            if !condition.wait(until: deadline) { break }
        }
        let raw = inbox
        inbox.removeAll()
        let closed = isClosed
        condition.unlock()
        guard !raw.isEmpty else {
            if closed { throw Failure.closed }
            return nil
        }
        let (output, replies) = decoder.decode(raw)
        if !replies.isEmpty { connection.send(content: replies, completion: .idempotent) }
        return output
    }

    private func send(_ data: Data) throws {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var failure: NWError?
        connection.send(content: data, completion: .contentProcessed { error in
            lock.lock()
            failure = error
            lock.unlock()
            done.signal()
        })
        guard done.wait(timeout: .now() + timeout) == .success else { throw Failure.timeout("send") }
        lock.lock()
        defer { lock.unlock() }
        if let failure { throw Failure.network(failure) }
    }
}
