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

/// A root shell on the dash over telnet, the way the Zontes project's tools/rcmd.py drives it:
/// busybox telnetd on port 23, root without a password on stock firmware. Each command is wrapped
/// in begin/end markers so its output and exit status stand apart from the prompt and the echo.
/// Blocking: use it off the main thread.
final class ClusterShell {
    enum Failure: LocalizedError {
        case unreachable(String)
        case passwordProtected
        case noShell
        case timeout(String)
        case closed
        case uploadFailed(String)
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .unreachable: String(localized: "ต่อจอไม่ได้ ตรวจว่า iPhone ต่อ Wi-Fi ของรถอยู่และเปิดกุญแจแล้ว")
            case .passwordProtected: String(localized: "จอนี้ตั้งรหัสผ่าน telnet ไว้ ตัวติดตั้งรองรับเฉพาะจอที่ไม่ได้ตั้งรหัส")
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
        tcp.connectionTimeout = 5
        tcp.noDelay = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw Failure.unreachable("port") }
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredInterfaceType = .wifi   // the dash is only ever on its own Wi-Fi
        connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)

        let ready = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var outcome: String??   // nil: no answer yet; .some(nil): ready; .some(text): failed
        connection.stateUpdateHandler = { state in
            func finish(_ result: String?) {
                lock.lock()
                defer { lock.unlock() }
                guard outcome == nil else { return }
                outcome = .some(result)
                ready.signal()
            }
            switch state {
            case .ready: finish(nil)
            case let .waiting(error), let .failed(error): finish("\(error)")
            default: break
            }
        }
        connection.start(queue: queue)
        _ = ready.wait(timeout: .now() + 8)
        lock.lock()
        let result = outcome
        lock.unlock()
        guard case .some(.none) = result else {
            connection.cancel()
            throw Failure.unreachable(result.flatMap { $0 } ?? "timeout")
        }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.markClosed()
            default: break
            }
        }
        receiveLoop()
        do {
            try login()
        } catch {
            connection.cancel()
            throw error
        }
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
                        var output = String(decoding: buffer[start..<found.lowerBound], as: UTF8.self)
                            .replacingOccurrences(of: "\r\n", with: "\n")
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
        if let failure { throw Failure.unreachable("\(failure)") }
    }
}
