import XCTest
@testable import SmartAuto

/// The handlebar buttons through zt_keyd on the dash (TCP 7790) and the installer's pieces.
final class HandlebarKeysTests: XCTestCase {
    func testParsesWhatZtKeydSays() {
        XCTAssertEqual(DashKeyMessage(line: "ZTKEYD 1"), .hello(version: 1))
        XCTAssertEqual(DashKeyMessage(line: "STATUS ready\r"), .status(.ready))
        XCTAssertEqual(DashKeyMessage(line: "STATUS unsupported"), .status(.unsupported))
        XCTAssertEqual(DashKeyMessage(line: "KEY MOD SHORT"), .key(HandlebarKey(button: .mod, press: .short)))
        XCTAssertEqual(DashKeyMessage(line: "KEY SET LONG"), .key(HandlebarKey(button: .set, press: .long)))
        XCTAssertEqual(DashKeyMessage(line: "KEY OK SHORT"), .key(HandlebarKey(button: .ok, press: .short)))
        XCTAssertEqual(DashKeyMessage(line: "RAW 0a"), .raw(0x0A))
        XCTAssertEqual(DashKeyMessage(line: "ALIVE"), .alive)
        XCTAssertNil(DashKeyMessage(line: "KEY MODE SHORT"))
        XCTAssertNil(DashKeyMessage(line: "STATUS fine"))
        XCTAssertNil(DashKeyMessage(line: "RAW zz"))
        XCTAssertNil(DashKeyMessage(line: ""))
    }

    func testButtonsInCarPlay() {
        func control(_ button: HandlebarKey.Button, _ press: HandlebarKey.Press) -> CarPlayControl? {
            CarPlayControl(handlebar: HandlebarKey(button: button, press: press))
        }
        XCTAssertEqual(control(.mod, .short), .knobNext)
        XCTAssertEqual(control(.mod, .long), .back)
        XCTAssertEqual(control(.set, .short), .select)   // how a V1 picks
        XCTAssertEqual(control(.ok, .short), .select)
        // SET held opens the dash's own menu and drops the CarPlay picture: never used
        XCTAssertNil(control(.set, .long))
        XCTAssertNil(control(.ok, .long))
    }

    func testTelnetNegotiationIsRefusedAndStripped() {
        var decoder = TelnetDecoder()
        // IAC DO ECHO, text, IAC IAC (a literal 255), IAC WILL SGA
        let (output, replies) = decoder.decode(Data([255, 253, 1, 0x61, 255, 255, 0x62, 255, 251, 3]))
        XCTAssertEqual(output, Data([0x61, 255, 0x62]))
        XCTAssertEqual(replies, Data([255, 252, 1, 255, 254, 3]))
    }

    func testTelnetSequenceSplitAcrossChunks() {
        var decoder = TelnetDecoder()
        let first = decoder.decode(Data([0x61, 255, 253]))
        XCTAssertEqual(first.output, Data([0x61]))
        XCTAssertTrue(first.replies.isEmpty)
        let second = decoder.decode(Data([24, 0x62, 255, 250, 31, 0, 80, 255, 240, 0x63]))
        XCTAssertEqual(second.output, Data([0x62, 0x63]))
        XCTAssertEqual(second.replies, Data([255, 252, 24]))
    }

    func testReadsTheScriptsAnswers() {
        XCTAssertEqual(HandlebarKeysSetup.verdict("supported: Launcher pid 9, buttons byte 00\nOK check\n"), "OK check")
        XCTAssertEqual(HandlebarKeysSetup.verdict("FAIL no backup yet"), "FAIL no backup yet")
        let notes = HandlebarKeysSetup.notes(in: "note gone /etc/init.d/S50x\nnote changed /etc/init.d/S99ztguard\nOK remove\n")
        XCTAssertEqual(notes, [
            .init(kind: .gone, path: "/etc/init.d/S50x"),
            .init(kind: .changed, path: "/etc/init.d/S99ztguard"),
        ])
    }

    /// The files the app puts on the dash are in the bundle, unchanged: scripts with Unix line
    /// ends (sh on the dash fails on CR) and an ARM64 Linux program.
    func testBundleCarriesTheDashFiles() throws {
        let payload = try HandlebarKeysPayload.load()
        XCTAssertEqual(payload.binary.prefix(4), Data([0x7F, 0x45, 0x4C, 0x46]))   // ELF
        XCTAssertEqual(payload.binary[18], 0xB7)                                      // e_machine AArch64
        for script in [payload.initScript, payload.setupScript] {
            XCTAssertTrue(script.starts(with: Data("#!/bin/sh\n".utf8)))
            XCTAssertFalse(script.contains(0x0D))
        }
        let sums = String(decoding: payload.checksums, as: UTF8.self)
        XCTAssertTrue(sums.contains("\(ClusterShell.md5(payload.binary))  zt_keyd\n"))
        XCTAssertTrue(sums.contains("  S97ztkeyd\n"))
    }
}
