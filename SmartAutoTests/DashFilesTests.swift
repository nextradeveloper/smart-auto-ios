import XCTest
@testable import SmartAuto

/// What ztkeyd/dashfiles.sh prints, read back.
final class DashFilesTests: XCTestCase {
    private let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)

    func testReadsTheListAndSendsEachBlockOnce() throws {
        let files = try XCTUnwrap(DashFiles(list: """
        S 10 /etc/init.d/rcS
        F 9437189 /usr/bin/Launcher
        B \(a)
        B \(b)
        B \(a)
        S 5 /usr/lib/libEC1.so
        F 100 /dev/mmcblk0p3
        B \(b)
        END

        """))
        XCTAssertEqual(files.small, 15)
        XCTAssertEqual(files.blocks.map(\.size), [4_194_304, 4_194_304, 1_048_581, 100])
        XCTAssertEqual(files.blocks.map(\.index), [0, 1, 2, 0])
        XCTAssertEqual(files.parts.map(\.part), ["part-\(a)", "part-\(b)"])
        XCTAssertTrue(DashReports.isValidName(files.parts[0].part))
    }

    func testTakesNoListThatIsCutShort() {
        XCTAssertNil(DashFiles(list: "F 100 /usr/bin/DVR\nB \(a)\n"))                       // no END
        XCTAssertNil(DashFiles(list: "F 9437189 /usr/bin/Launcher\nB \(a)\nEND"))            // a block missing
        XCTAssertNil(DashFiles(list: "F 9437189 /usr/bin/Launcher\nB \(a)\nS 1 /etc/x\nEND"))
        XCTAssertNil(DashFiles(list: "F 100 /usr/bin/DVR\nB \(a)\nB \(b)\nEND"))             // one too many
        XCTAssertNil(DashFiles(list: "sh: not found"))
        XCTAssertNil(DashFiles(list: "END"))
    }

    func testUnpacksOnlyWhatArrivedWhole() {
        let data = Data("Launcher".utf8)
        let text = "M \(ClusterShell.md5(data))\n" + data.base64EncodedString() + "\n"
        XCTAssertEqual(DashFiles.unpack(text), data)
        XCTAssertNil(DashFiles.unpack(text.replacingOccurrences(of: "M ", with: "M 0")))
        XCTAssertNil(DashFiles.unpack("not one of them\n"))
        XCTAssertNil(DashFiles.unpack(""))
    }

    func testBringsTheScript() throws {
        XCTAssertTrue(String(decoding: try HandlebarKeysPayload.file("dashfiles.sh"), as: UTF8.self).hasPrefix("#!/bin/sh\n"))
    }
}
