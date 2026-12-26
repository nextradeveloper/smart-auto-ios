import Network
import XCTest
@testable import SmartAuto

/// The dash-data collector copies a dashboard program without its theme data.
final class DashSurveyTests: XCTestCase {
    private func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        (0..<MemoryLayout<T>.size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    private func entry(name: UInt32, type: UInt32, offset: UInt64, size: UInt64) -> [UInt8] {
        var bytes = le(name) + le(type) + le(UInt64(0)) + le(UInt64(0))    // name, type, flags, addr
        bytes += le(offset) + le(size) + [UInt8](repeating: 0, count: 24)   // offset, size, link…entsize
        return bytes
    }

    func testCopiesEverythingButTheBigThemeSection() throws {
        let rodata: UInt64 = 5 * 1024 * 1024
        let names = Data("\0.text\0.rodata\0.symtab\0.bss\0.shstrtab\0".utf8)
        let fileSize: UInt64 = 0x3000 + rodata + 0x1000
        var table = entry(name: 0, type: 0, offset: 0, size: 0)
        table += entry(name: 1, type: 1, offset: 0x1000, size: 0x2000)           // .text
        table += entry(name: 7, type: 1, offset: 0x3000, size: rodata)           // .rodata: skipped
        table += entry(name: 15, type: 2, offset: 0x3000 + rodata, size: 0x100)  // .symtab
        table += entry(name: 23, type: 8, offset: 0x3000 + rodata, size: 9 << 20) // .bss: no file bytes
        table += entry(name: 28, type: 3, offset: 0x3000 + rodata + 0x100, size: UInt64(names.count))

        var header = [UInt8](repeating: 0, count: 64)
        header[0 ..< 6] = [0x7F, 0x45, 0x4C, 0x46, 2, 1]
        header.replaceSubrange(0x28 ..< 0x30, with: le(UInt64(0x3000) + rodata + 0x200))
        header.replaceSubrange(0x3A ..< 0x3C, with: le(UInt16(64)))
        header.replaceSubrange(0x3C ..< 0x3E, with: le(UInt16(6)))
        header.replaceSubrange(0x3E ..< 0x40, with: le(UInt16(5)))
        let where_ = try XCTUnwrap(LauncherPieces.sectionTable(header: Data(header)))
        XCTAssertEqual(where_.entrySize, 64)
        XCTAssertEqual(where_.count, 6)
        XCTAssertEqual(where_.names, 5)
        XCTAssertNil(LauncherPieces.sectionTable(header: Data(repeating: 0, count: 64)))

        let plan = LauncherPieces.plan(fileSize: fileSize, table: Data(table), entrySize: 64, count: 6, nameTable: names)
        XCTAssertEqual(plan.sections.map(\.name), ["", ".text", ".rodata", ".symtab", ".bss", ".shstrtab"])
        XCTAssertEqual(plan.ranges, [0 ..< 0x3000, (0x3000 + rodata) ..< fileSize])
        XCTAssertEqual(plan.total, 0x4000)
        XCTAssertEqual(plan.blocks, [0, Int((0x3000 + rodata) / 65_536)])
    }

    /// Report names match the bucket's policy: one per model and dashboard-program build.
    func testReportNamesPerBuild() throws {
        let keys = DashModel.bundled.map(\.reportKey)
        XCTAssertEqual(DashModel.bundled.first { $0.id == "368G ETC (2026)" }?.reportKey, "368G-ETC-2026")
        XCTAssertEqual(DashModel.bundled.first { $0.id == "368G" }?.reportKey, "368G")
        XCTAssertEqual(Set(keys).count, keys.count, "two models would share one name")
        let policy = try NSRegularExpression(pattern: "^[A-Za-z0-9]+(-[A-Za-z0-9]+)*\\.zip$")
        let md5 = "088745F08F76C09D6771476C23BF5C02"
        for dash in DashModel.bundled {
            for name in [dash.reportName(build: md5), dash.reportName(build: nil), dash.reportName(build: "not a checksum")] {
                let file = name + ".zip"
                XCTAssertNotNil(policy.firstMatch(in: file, range: NSRange(file.startIndex..., in: file)), file)
                XCTAssertTrue(DashReports.isValidName(name), name)
            }
        }
        XCTAssertEqual(DashModel.bundled[0].reportName(build: md5), "368G-fw-088745f08f76c09d6771476c23bf5c02")
        XCTAssertNotEqual(DashModel.bundled[0].reportName(build: nil), DashModel.bundled[0].reportName(build: nil))
        XCTAssertFalse(DashReports.isValidName("368G--x"))
        XCTAssertFalse(DashReports.isValidName("368G ETC"))
        XCTAssertFalse(DashReports.isValidName("-368G"))
        XCTAssertFalse(DashReports.isValidName("รถ"))
    }

    /// A report kept for later goes out under its own name; other files there are left alone.
    func testPendingReportsKeepTheirNames() throws {
        try FileManager.default.createDirectory(at: DashReports.folder, withIntermediateDirectories: true)
        let build = DashReports.folder.appendingPathComponent("368G-ETC-2026-fw-e0a133c4326860b1c2a0e3a6e67972ee.zip")
        let ports = DashReports.folder.appendingPathComponent("150X-ports-0123456789ab.zip")
        let other = DashReports.folder.appendingPathComponent("not a report.zip")
        defer { [build, ports, other].forEach { try? FileManager.default.removeItem(at: $0) } }
        for file in [build, ports, other] { try Data("PK".utf8).write(to: file) }
        let pending = Set(DashReports.pending().map(\.lastPathComponent))
        XCTAssertTrue(pending.contains(build.lastPathComponent))
        XCTAssertTrue(pending.contains(ports.lastPathComponent))
        XCTAssertFalse(pending.contains(other.lastPathComponent))
    }

    /// Storage answers a name it has with 409 inside a 400; anything else refused is not in.
    func testStorageAnswers() {
        let taken = Data(#"{"statusCode":"409","error":"Duplicate","message":"The resource already exists"}"#.utf8)
        let refused = Data(#"{"statusCode":"403","error":"Unauthorized","message":"new row violates row-level security policy"}"#.utf8)
        XCTAssertEqual(DashReports.outcome(status: 200, answer: Data()), .sent)
        XCTAssertEqual(DashReports.outcome(status: 400, answer: taken), .alreadyHave)
        XCTAssertEqual(DashReports.outcome(status: 409, answer: Data()), .alreadyHave)
        XCTAssertNil(DashReports.outcome(status: 400, answer: refused))
    }

    /// The exchange used over mobile data, with a server on this device in place of Supabase.
    func testReportOverItsOwnConnection() async throws {
        let answer = #"{"statusCode":"409","error":"Duplicate"}"#
        let server = try LocalServer(answer: "HTTP/1.1 400 Bad Request\r\nContent-Length: \(answer.utf8.count)\r\n\r\n\(answer)")
        let port = try await server.start()
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/storage/v1/object/a%20b.zip")))
        request.httpMethod = "POST"
        request.setValue("false", forHTTPHeaderField: "x-upsert")
        request.timeoutInterval = 20
        let report = Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0) })
        let message = try XCTUnwrap(MobileData.message(for: request, body: report))
        server.expected = message.count

        let (status, body) = try await MobileData.send(request, body: report, parameters: .tcp)
        XCTAssertEqual(status, 400)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), answer)
        XCTAssertEqual(server.received, message)
        let head = String(decoding: message.dropLast(report.count), as: UTF8.self).lowercased()
        XCTAssertEqual(head.components(separatedBy: "\r\n"),
                       ["post /storage/v1/object/a%20b.zip http/1.1", "host: 127.0.0.1", "x-upsert: false",
                        "content-length: 300000", "connection: close", "", ""])
    }

    func testOnlyWholeAnswersCount() {
        XCTAssertNil(MobileData.parse(Data()))
        XCTAssertNil(MobileData.parse(Data("HTTP/1.1 200 OK\r\nContent-Le".utf8)))
        XCTAssertNil(MobileData.parse(Data("SSH-2.0-dropbear\r\n\r\n".utf8)))
        XCTAssertEqual(MobileData.parse(Data("HTTP/1.1 200 OK\r\n\r\n".utf8))?.status, 200)
    }

    /// The two names of the ETC dash have the same joystick; only the 368G ETC lets the installer in.
    func testEveryModelIsCheckedLive() {
        let etc = DashModel.bundled.filter { $0.id == "368G ETC (2026)" || $0.id == "368E ETC" }
        XCTAssertEqual(etc.count, 2)
        XCTAssertEqual(Set(etc.map(\.pad)), [.joystick])
        XCTAssertEqual(etc.map(\.status), [.trial, .closed])     // the 368E ETC refuses the installer
        XCTAssertEqual(DashModel.bundled.first { $0.id == "368G" }?.status, .works)
        XCTAssertEqual(DashModel.bundled.first { $0.id == "368G" }?.pad, .modSet)
        for dash in DashModel.bundled { XCTAssertFalse(dash.detail.isEmpty, dash.id) }
    }
}

/// Takes one request of `expected` bytes on this device, answers and closes.
private final class LocalServer: @unchecked Sendable {
    var expected = 0
    private(set) var received = Data()
    private let answer: Data
    private let listener: NWListener
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "local-server")

    init(answer: String) throws {
        self.answer = Data(answer.utf8)
        listener = try NWListener(using: .tcp)
    }

    deinit { listener.cancel() }

    /// The port it listens on.
    func start() async throws -> UInt16 {
        let ready = AsyncThrowingStream<UInt16, Error> { stream in
            listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: stream.yield(self?.listener.port?.rawValue ?? 0)
                case let .failed(error): stream.finish(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        for try await port in ready { return port }
        throw URLError(.cannotConnectToHost)
    }

    private func take(_ connection: NWConnection) {
        self.connection = connection
        connection.start(queue: queue)
        read(connection)
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { received.append(data) }
            if received.count >= expected {
                connection.send(content: answer, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
            } else if !isComplete, error == nil {
                read(connection)
            }
        }
    }
}
