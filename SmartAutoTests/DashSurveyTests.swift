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

    /// Every model goes to the live check; the two names of the ETC dash are the same dash.
    func testEveryModelIsCheckedLive() {
        let etc = DashModel.bundled.filter { $0.id == "368G ETC (2026)" || $0.id == "368E ETC" }
        XCTAssertEqual(etc.count, 2)
        XCTAssertEqual(Set(etc.map(\.pad)), [.joystick])
        XCTAssertEqual(Set(etc.map(\.status)), [.trial])
        XCTAssertEqual(DashModel.bundled.first { $0.id == "368G" }?.status, .works)
        XCTAssertEqual(DashModel.bundled.first { $0.id == "368G" }?.pad, .modSet)
        for dash in DashModel.bundled { XCTAssertFalse(dash.detail.isEmpty, dash.id) }
    }
}
