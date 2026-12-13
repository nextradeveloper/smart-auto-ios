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

    /// Report names in Supabase match its policy: letters, digits and single dashes.
    func testReportNamesPerModel() throws {
        let keys = DashModel.all.map(\.reportKey)
        XCTAssertEqual(DashModel.all.first { $0.id == "368G ETC (2026)" }?.reportKey, "368G-ETC-2026")
        XCTAssertEqual(DashModel.all.first { $0.id == "368G" }?.reportKey, "368G")
        XCTAssertEqual(Set(keys).count, keys.count, "two models would share one report")
        let policy = try NSRegularExpression(pattern: "^[A-Za-z0-9]+(-[A-Za-z0-9]+)*\\.zip$")
        for key in keys {
            let name = key + ".zip"
            XCTAssertNotNil(policy.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)), name)
        }
    }

    /// A report kept for later is found again by its model, the 368G's apart from the 368G ETC's.
    func testPendingReportsKnowTheirModel() throws {
        try FileManager.default.createDirectory(at: DashReports.folder, withIntermediateDirectories: true)
        let plain = DashReports.folder.appendingPathComponent("dash-368G-20261211-101010.zip")
        let etc = DashReports.folder.appendingPathComponent("dash-368G-ETC-2026-20261211-101011.zip")
        defer { [plain, etc].forEach { try? FileManager.default.removeItem(at: $0) } }
        for file in [plain, etc] { try Data("PK".utf8).write(to: file) }
        let pending = DashReports.pending()
        XCTAssertEqual(pending.first { $0.file.lastPathComponent == plain.lastPathComponent }?.model.id, "368G")
        XCTAssertEqual(pending.first { $0.file.lastPathComponent == etc.lastPathComponent }?.model.id, "368G ETC (2026)")
    }

    func testCompatibilityComesFromLastVerdictOnly() throws {
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368G" })
        let hash = "0123456789ABCDEF0123456789ABCDEF"
        let output = "md5sum /usr/bin/Launcher\n\(hash)  /usr/bin/Launcher\nFAIL unsupported\n"
        let variant = try XCTUnwrap(DashVariant(model: model, output: output))
        XCTAssertEqual(variant.reportKey, "368G-fw-" + hash.lowercased())
        XCTAssertEqual(DashCompatibility(verdict: HandlebarKeysSetup.verdict(output)), .unsupported)
        XCTAssertEqual(DashCompatibility(verdict: "OK check"), .compatible)
        XCTAssertNil(DashCompatibility(verdict: "FAIL starting"))
        XCTAssertNil(DashCompatibility(verdict: "OK install"))
        XCTAssertNil(DashVariant(model: model, output: "\(hash)  /other"))
        XCTAssertNil(DashVariant(model: model, output: "err  /usr/bin/Launcher"))
        XCTAssertNil(DashVariant(model: model, checksum: String(repeating: "g", count: 32)))
    }

    func testOldZipsDoNotHideTheNewDiagnosticsOrAuthorizeInstallation() throws {
        let dash = try XCTUnwrap(DashModel.all.first { $0.id == "368D" })
        let g = try XCTUnwrap(DashModel.all.first { $0.id == "368G" })
        XCTAssertEqual(dash.setup, .trial)
        XCTAssertEqual(g.setup, .tested)
        XCTAssertEqual(Set(DashModel.all.filter(\.canCheck).map(\.id)), ["368D", "368G"])
        let checksum = "e2c80c3fc3f8632bcfaa14ef4fd8ce5c"
        let known = try XCTUnwrap(DashVariant(model: dash, checksum: checksum))
        let old = Set(["368D", "368G", known.reportKey, known.reportKey + "-r2"])
        var first = DashDiagnostics(model: dash)
        first.launcherMD5 = checksum
        var second = DashDiagnostics(model: dash)
        second.launcherMD5 = checksum
        XCTAssertFalse(old.contains(first.fullKey))
        XCTAssertNotEqual(first.fullKey, second.fullKey)
        XCTAssertNotEqual(first.diagnosticKey, second.diagnosticKey)
        XCTAssertNotEqual(first.fullKey, first.diagnosticKey)
        XCTAssertTrue(first.fullKey.hasPrefix("368D-r3-"))
        XCTAssertFalse(first.fullKey.contains(checksum))
        XCTAssertNil(DashModel.all.first { $0.id == "368G V2" })
        XCTAssertEqual(DashModel.all.first { $0.id == "368G ETC (2026)" }?.setup, .reportOnly)
    }

    func testBuild143V2ReportsUseTheETCKeyWithoutChangingTheArchive() throws {
        let checksum = "088745f08f76c09d6771476c23bf5c02"
        for suffix in ["-fw-\(checksum)-r2", "-diag-r2-143-connectnoAddress"] {
            let legacy = "368G-V2" + suffix
            let current = "368G-ETC-2026" + suffix
            let file = DashReports.folder.appendingPathComponent("dash-\(legacy)-20261213-215500.zip")
            let report = try XCTUnwrap(DashReports.Report(file: file))
            XCTAssertEqual(report.file, file)
            XCTAssertEqual(report.model.id, "368G ETC (2026)")
            XCTAssertEqual(report.key, current)
            XCTAssertEqual(Set([legacy, current].map(DashReports.canonicalKey)), [current])
            XCTAssertEqual(DashReports.canonicalKey("368G" + suffix), "368G" + suffix)
        }
        XCTAssertEqual(DashReports.canonicalKey("368G-V20"), "368G-V20")
    }

    func testDiagnosticIsSeparateAndContainsNoCommandText() throws {
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368G ETC (2026)" })
        var report = DashDiagnostics(model: model)
        report.failedStep = "connect"
        report.failure = DashDiagnostics.reason(ClusterShell.Failure.timeout("sensitive command"))
        let json = try report.data()
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("sensitive"))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(fields["schema"] as? Int, 3)
        XCTAssertEqual(fields["senderPort"] as? Int, 7790)
        XCTAssertEqual(fields["failure"] as? String, "response_timeout")
        XCTAssertNil(fields["launcherMD5"])
        XCTAssertTrue(report.diagnosticKey.hasPrefix("368G-ETC-2026-diag-r3-"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try DashSurvey.archive(key: report.diagnosticKey, report: report, directory: directory) { _ in }
        let pending = try XCTUnwrap(DashReports.Report(file: file))
        XCTAssertEqual(pending.model, model)
        XCTAssertEqual(pending.key, report.diagnosticKey)
        let data = try Data(contentsOf: file)
        XCTAssertEqual(data.prefix(2), Data("PK".utf8))
        XCTAssertNotNil(data.range(of: Data("diagnostics.json".utf8)))
        XCTAssertNil(data.range(of: Data("launcher.parts".utf8)))
    }

    func testOfflineReportRetainsExactModelAndLauncherAcrossRetries() throws {
        var keys = Set<String>()
        for model in DashModel.all {
            for digit in ["0", "a"] {
                let variant = try XCTUnwrap(DashVariant(model: model, checksum: String(repeating: digit, count: 32)))
                XCTAssertTrue(keys.insert(variant.reportKey).inserted)
                XCTAssertNotEqual(variant.reportKey, model.reportKey)
                let file = DashReports.folder.appendingPathComponent("dash-\(variant.reportKey)-20261213-215500.zip")
                let report = try XCTUnwrap(DashReports.Report(file: file))
                XCTAssertEqual(report.model, model)
                XCTAssertEqual(report.key, variant.reportKey)
                let current = variant.reportKey + "-r2"
                let currentFile = DashReports.folder.appendingPathComponent("dash-\(current)-20261213-215501.zip")
                XCTAssertEqual(DashReports.Report(file: currentFile)?.key, current)
                let session = DashDiagnostics(model: model)
                for key in [session.fullKey, session.diagnosticKey] {
                    XCTAssertTrue(keys.insert(key).inserted)
                    let zip = DashReports.folder.appendingPathComponent("dash-\(key)-20261213-215502.zip")
                    XCTAssertEqual(DashReports.Report(file: zip)?.key, key)
                    XCTAssertEqual(DashReports.Report(file: zip)?.model, model)
                    XCTAssertNotNil((key + ".zip").range(of: #"^[A-Za-z0-9]+(-[A-Za-z0-9]+)*\.zip$"#, options: .regularExpression))
                }
                XCTAssertNotNil((report.key + ".zip").range(of: #"^[A-Za-z0-9]+(-[A-Za-z0-9]+)*\.zip$"#, options: .regularExpression))
            }
        }
        for name in ["dash-368G-fw-x-20261213-215500.zip", "dash-unknown-20261213-215500.zip",
                     "dash-368G-r3-invalid-20261213-215500.zip", "dash-368G-diag-r3-x-20261213-215500.zip",
                     "dash-368G-20261213-invalid.zip", "dash-368G-20261213-215500.txt"] {
            XCTAssertNil(DashReports.Report(file: DashReports.folder.appendingPathComponent(name)))
        }
    }

    func testRecoveryKeepsACompletedTestOnlyWhenItsFinalUploadIsMissing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let staging = DashReports.staging(in: folder)
        let incomplete = DashDiagnostics(model: .g368ETC)
        let complete = DashDiagnostics(model: .g368ETC)
        let partial = DashDiagnostics(model: .g368ETC)
        for report in [incomplete, complete, partial] {
            _ = try DashSurvey.archive(key: report.diagnosticKey, report: report, directory: staging) { _ in }
        }
        _ = try DashSurvey.archive(key: complete.fullKey, report: complete, directory: folder) { _ in }
        _ = try DashSurvey.archive(key: partial.diagnosticKey, report: partial, directory: folder) { _ in }
        DashReports.recoverInterrupted(in: folder)
        DashReports.recoverInterrupted(in: folder)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let keys = files.compactMap { DashReports.Report(file: $0)?.key }
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(Set(keys), [incomplete.diagnosticKey, complete.fullKey, partial.diagnosticKey])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
    }
}
