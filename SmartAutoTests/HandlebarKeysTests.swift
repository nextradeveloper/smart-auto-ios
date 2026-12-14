import XCTest
import UIKit
@testable import SmartAuto

/// The handlebar buttons through zt_keyd on the dash (TCP 7790) and the installer's pieces.
final class HandlebarKeysTests: XCTestCase {
    func testGuideMatchesTheLeftSwitchesInTheThaiManuals() throws {
        let v1 = try XCTUnwrap(HandlebarPad(model: DashModel.all.first { $0.id == "368G" }))
        let v2 = try XCTUnwrap(HandlebarPad(model: DashModel.all.first { $0.id == "368G ETC (2026)" }))
        XCTAssertEqual(v2, .v2)
        let layouts: [HandlebarPad: Set<String>] = [
            .v1: ["368G", "368D", "368K", "350D", "350E"],
            .v2: ["368G ETC (2026)"],
            .joystickFuel: ["368E ETC", "703F"],
            .x150: ["150X"]
        ]
        for (pad, models) in layouts {
            XCTAssertEqual(Set(DashModel.all.filter { HandlebarPad(model: $0) == pad }.map(\.id)), models)
        }
        for model in DashModel.all {
            let pad = try XCTUnwrap(HandlebarPad(model: model))
            let trial = DashButtonTrial(model: model, outcome: .running)
            let joystick = ["368G ETC (2026)", "368E ETC", "703F"].contains(model.id)
            XCTAssertEqual(trial.prompts, joystick ? [.ok, .up, .down, .left, .right] : [.mod, .set])
            if joystick { XCTAssertNil(pad.face(for: .set)) }
            for prompt in trial.prompts {
                let face = try XCTUnwrap(pad.face(for: XCTUnwrap(prompt.highlight)))
                XCTAssertTrue(CGRect(origin: .zero, size: pad.imageSize).contains(face))
            }
        }
        let set = try XCTUnwrap(v1.face(for: .set))
        let mod = try XCTUnwrap(v1.face(for: .mod))
        XCTAssertLessThan(set.maxY, mod.minY)
        XCTAssertNil(v1.face(for: .ok))
        XCTAssertNil(v2.face(for: .set)) // the V2 SET rocker is cruise control
        XCTAssertNil(v2.face(for: .mod))
        let ok = try XCTUnwrap(v2.face(for: .ok))
        XCTAssertGreaterThan(ok.midX, 627)
        XCTAssertGreaterThan(ok.midY, 627)
        let rocker = HandlebarPad.x150
        let top = try XCTUnwrap(rocker.face(for: .set))
        let bottom = try XCTUnwrap(rocker.face(for: .mod))
        XCTAssertLessThan(top.maxY, bottom.minY)
        XCTAssertLessThan(bottom.maxX, rocker.imageSize.width / 2)
        XCTAssertNil(rocker.face(for: .ok))
        for pad in HandlebarPad.allCases {
            let cg = try XCTUnwrap(UIImage(named: pad.asset)?.cgImage)
            XCTAssertEqual(cg.width, Int(pad.imageSize.width))
            XCTAssertEqual(cg.height, Int(pad.imageSize.height))
        }
    }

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

    func testDefaultButtonsInCarPlay() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HandlebarKeysTests.defaults"))
        defaults.removePersistentDomain(forName: "HandlebarKeysTests.defaults")
        func action(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> HandlebarAction {
            HandlebarMapping.action(button, gesture, defaults: defaults)
        }
        XCTAssertEqual(action(.mod, .short), .next)
        XCTAssertEqual(action(.mod, .long), .previous)
        XCTAssertEqual(action(.set, .short), .select)   // how a V1 picks
        XCTAssertEqual(action(.set, .double), .back)
        XCTAssertEqual(action(.ok, .short), .select)
        // SET held opens the dash's own menu and drops the CarPlay picture: off unless chosen
        XCTAssertEqual(action(.set, .long), .none)
        XCTAssertFalse(HandlebarMapping.usesDouble(.mod, defaults: defaults))   // MOD answers at once
        XCTAssertTrue(HandlebarMapping.usesDouble(.set, defaults: defaults))

        HandlebarMapping.set(.home, for: .mod, .long, defaults: defaults)
        XCTAssertEqual(action(.mod, .long), .home)
        HandlebarMapping.set(.previous, for: .mod, .long, defaults: defaults)   // the default again
        XCTAssertNil(defaults.object(forKey: "handlebar.action.mod.long"))
        XCTAssertEqual(HandlebarAction.previous.control, .knobPrevious)
        XCTAssertNil(HandlebarAction.none.control)
    }

    func testDoublePressIsToldFromTwoSingles() {
        var reader = HandlebarGestureReader()
        let set = HandlebarKey(button: .set, press: .short), mod = HandlebarKey(button: .mod, press: .short)
        let usesDouble: (HandlebarKey.Button) -> Bool = { $0 == .set }
        typealias G = HandlebarGestureReader.Gesture

        // MOD has no double: at once
        XCTAssertEqual(reader.press(mod, at: 0, usesDouble: usesDouble), [G(button: .mod, gesture: .short)])
        // SET waits, then is a single press
        XCTAssertEqual(reader.press(set, at: 1, usesDouble: usesDouble), [])
        XCTAssertEqual(reader.flush(at: 1.2), [])
        XCTAssertEqual(reader.flush(at: 1.4), [G(button: .set, gesture: .short)])
        // two quick SETs: one double
        XCTAssertEqual(reader.press(set, at: 2, usesDouble: usesDouble), [])
        XCTAssertEqual(reader.press(set, at: 2.2, usesDouble: usesDouble), [G(button: .set, gesture: .double)])
        XCTAssertNil(reader.deadline)
        // SET then MOD: the SET is final at once, before the MOD
        _ = reader.press(set, at: 3, usesDouble: usesDouble)
        XCTAssertEqual(reader.press(mod, at: 3.1, usesDouble: usesDouble),
                       [G(button: .set, gesture: .short), G(button: .mod, gesture: .short)])
        // too slow for a double: two singles
        _ = reader.press(set, at: 4, usesDouble: usesDouble)
        XCTAssertEqual(reader.press(set, at: 4.5, usesDouble: usesDouble), [G(button: .set, gesture: .short)])
        XCTAssertEqual(reader.flush(at: 5), [G(button: .set, gesture: .short)])
    }

    func testNothingReachesCarPlayOnTheDashSettingsScreen() {
        var gate = HandlebarGate()
        XCTAssertTrue(gate.allows(at: 0))        // zt_keyd 1 never says the page
        gate.page(1, at: 1)                      // Sport
        XCTAssertTrue(gate.allows(at: 1))
        gate.page(14, at: 2)                     // settings, menu 1
        XCTAssertFalse(gate.allows(at: 2.5))
        gate.page(18, at: 3)
        XCTAssertFalse(gate.allows(at: 3))
        gate.page(4, at: 5)                      // back to the phone page
        XCTAssertFalse(gate.allows(at: 5.3))     // the press that closed it
        XCTAssertTrue(gate.allows(at: 6))
        XCTAssertEqual(DashKeyMessage(line: "MODE 14"), .mode(14))
        XCTAssertNil(DashKeyMessage(line: "MODE x"))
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
