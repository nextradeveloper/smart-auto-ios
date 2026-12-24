import CryptoKit
import UIKit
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
        XCTAssertEqual(DashKeyMessage(line: "PROFILES 3"), .profiles(3))
        XCTAssertNil(DashKeyMessage(line: "PROFILES -1"))
        XCTAssertNil(DashKeyMessage(line: "PROFILES x"))
        XCTAssertEqual(DashKeyMessage(line: "KEY UP SHORT"), .key(HandlebarKey(button: .up, press: .short)))
        XCTAssertEqual(DashKeyMessage(line: "KEY RIGHT LONG"), .key(HandlebarKey(button: .right, press: .long)))
        // zt_keyd 7, to a phone that asked WATCH
        XCTAssertEqual(DashKeyMessage(line: "WATCHING fields 41 inputs 2"), .watch("WATCHING fields 41 inputs 2"))
        XCTAssertEqual(DashKeyMessage(line: "FIELD 23 0100 00"), .watch("FIELD 23 0100 00"))
        XCTAssertEqual(DashKeyMessage(line: "INPUT 1 1 103 1"), .watch("INPUT 1 1 103 1"))
        // zt_keyd 8
        XCTAssertEqual(DashKeyMessage(line: "KEY J1 SHORT"), .joystick(1, .short))
        XCTAssertEqual(DashKeyMessage(line: "KEY J4 LONG"), .joystick(4, .long))
        XCTAssertNil(DashKeyMessage(line: "KEY J5 SHORT"))
        XCTAssertEqual(DashKeyMessage(line: "JOY 04"), .watch("JOY 04"))
        XCTAssertEqual(DashKeyMessage(line: "TURN left"), .turn(.left))
        XCTAssertEqual(DashKeyMessage(line: "TURN off"), .turn(.off))
        XCTAssertEqual(DashKeyMessage(line: "TURN both"), .turn(.both))
        XCTAssertNil(DashKeyMessage(line: "TURN sideways"))
        XCTAssertEqual(DashKeyMessage(line: "SD 4d8 00000004"), .watch("SD 4d8 00000004"))
        XCTAssertNil(DashKeyMessage(line: "FIELD"))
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

    /// The joystick works as on add-on CarPlay modules: OK held takes it, up and down step,
    /// OK picks, left goes back. Other switches keep OK held for back.
    func testJoystickDefaults() {
        func action(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> HandlebarAction {
            HandlebarMapping.defaultAction(button, gesture, joystick: true)
        }
        XCTAssertEqual(action(.ok, .long), .controlMode)
        XCTAssertEqual(action(.ok, .short), .select)
        XCTAssertEqual(action(.up, .short), .previous)
        XCTAssertEqual(action(.down, .long), .next)
        XCTAssertEqual(action(.left, .short), .back)
        XCTAssertEqual(action(.right, .short), .right)
        XCTAssertEqual(action(.up, .double), .none)
        XCTAssertEqual(HandlebarMapping.defaultAction(.ok, .long, joystick: false), .back)
        XCTAssertNil(HandlebarAction.controlMode.control)
        XCTAssertEqual(HandlebarAction.right.control, .nudgeRight)
        XCTAssertEqual(HandlebarAction.up.control, .nudgeUp)
    }

    /// The rider is asked for each way; a held push is one answer, a signal has one way.
    func testJoystickLesson() {
        var lesson = JoystickLesson()
        XCTAssertEqual(lesson.asking, .up)
        XCTAssertEqual(lesson.hear(3, at: 10), .learned)
        XCTAssertEqual(lesson.asking, .down)
        XCTAssertEqual(lesson.hear(3, at: 10.5), .ignored)      // still the same push
        XCTAssertEqual(lesson.hear(3, at: 12), .taken(.up))
        XCTAssertEqual(lesson.hear(1, at: 13), .learned)
        lesson.skip()                                            // left gives no signal
        XCTAssertEqual(lesson.asking, .right)
        XCTAssertEqual(lesson.step, 4)
        XCTAssertEqual(lesson.hear(4, at: 20), .learned)
        XCTAssertNil(lesson.asking)
        XCTAssertEqual(lesson.hear(2, at: 30), .ignored)
        XCTAssertFalse(lesson.ways.isComplete)
        XCTAssertEqual(lesson.ways.text, "UP=3 DOWN=1 RIGHT=4")
        XCTAssertEqual(JoystickWays(text: lesson.ways.text), lesson.ways)
        XCTAssertEqual(lesson.ways.key(4, .long), HandlebarKey(button: .right, press: .long))
        XCTAssertNil(lesson.ways.key(2, .short))
        // damaged or doubled: only what makes sense
        XCTAssertEqual(JoystickWays(text: "UP=1 DOWN=1 LEFT=9 OK=2 x").text, "UP=1")
    }

    func testTaughtJoystickSignalsBecomePresses() {
        let router = HandlebarRouter()
        router.ways = { JoystickWays(text: "UP=2") }
        router.actionFor = { HandlebarMapping.defaultAction($0, $1, joystick: true) }
        var seen: [HandlebarAction] = []
        router.onAction = { _, _, action in seen.append(action) }
        router.receive(.joystick(2, .short))
        router.receive(.joystick(3, .short))   // not taught
        XCTAssertEqual(seen, [.previous])
    }

    func testJoystickReachesCarPlayOnlyOnceTaken() {
        let router = HandlebarRouter()
        router.usesControlMode = true
        router.actionFor = { HandlebarMapping.defaultAction($0, $1, joystick: true) }
        var actions: [HandlebarAction] = [], left: [HandlebarKey.Button] = [], modes: [Bool] = []
        router.onAction = { _, _, action in actions.append(action) }
        router.onLeftToDash = { button, _ in left.append(button) }
        router.onControlMode = { modes.append($0) }
        func press(_ button: HandlebarKey.Button, _ press: HandlebarKey.Press = .short) {
            router.receive(.key(HandlebarKey(button: button, press: press)))
        }

        press(.down)                       // the dash's own until taken
        XCTAssertEqual(left, [.down])
        XCTAssertEqual(actions, [])
        press(.ok, .long)
        XCTAssertEqual(modes, [true])
        press(.down); press(.ok); press(.left)
        XCTAssertEqual(actions, [.next, .select, .back])
        press(.ok, .long)                  // given back
        XCTAssertEqual(modes, [true, false])
        press(.up)
        XCTAssertEqual(left, [.down, .up])
        press(.ok, .long)
        router.reset()                     // a new ride starts with the dash
        XCTAssertFalse(router.controlling)

        // other switches: no mode, every press goes to CarPlay
        let plain = HandlebarRouter()
        plain.actionFor = { _, _ in .next }
        var count = 0
        plain.onAction = { _, _, _ in count += 1 }
        plain.receive(.key(HandlebarKey(button: .mod, press: .short)))
        XCTAssertEqual(count, 1)
    }

    func testJoystickCheckKeepsOnlyRealLevelChanges() {
        var levels: [String: Int] = [:]
        let keep = { (line: String) in HandlebarKeysSetup.keepsInput(line, levels: &levels) }
        XCTAssertTrue(keep("INPUT 1 4 4 3274"))      // first level
        XCTAssertFalse(keep("INPUT 1 4 4 3345"))     // ADC noise
        XCTAssertFalse(keep("INPUT 1 4 4 3261"))
        XCTAssertTrue(keep("INPUT 1 4 4 1500"))      // pushed
        XCTAssertFalse(keep("INPUT 1 4 4 1520"))
        XCTAssertTrue(keep("INPUT 1 4 4 3270"))      // let go
        XCTAssertTrue(keep("INPUT 0 4 4 3200"))      // another device has its own level
        XCTAssertTrue(keep("INPUT 1 1 28 1"))        // keys always
        XCTAssertTrue(keep("INPUT 1 1 28 1"))
        XCTAssertTrue(keep("FIELD 23 00 00"))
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

    /// A dash that keeps refusing the installer is told apart from a phone that cannot reach it,
    /// and a connection that waits for the network and then comes up is not given up on.
    func testRefusedDashIsToldApartFromNoNetwork() {
        let refused = DashConnectionWait(refusedFor: 0)
        refused.update(.waiting(.posix(.ECONNREFUSED)))
        XCTAssertThrowsError(try refused.wait(seconds: 1)) { error in
            guard let failure = error as? ClusterShell.Failure, case .refused = failure else { return XCTFail("\(error)") }
        }
        let down = DashConnectionWait()
        down.update(.waiting(.posix(.ENETDOWN)))
        XCTAssertThrowsError(try down.wait(seconds: 0.6)) { error in
            guard let failure = error as? ClusterShell.Failure, case .network(.some(.posix(.ENETDOWN))) = failure else {
                return XCTFail("\(error)")
            }
        }
        let settles = DashConnectionWait()
        settles.update(.waiting(.posix(.ENETDOWN)))
        settles.update(.ready)
        XCTAssertNoThrow(try settles.wait(seconds: 1))
        let denied = DashConnectionWait()
        denied.fail(.localNetworkDenied)
        XCTAssertThrowsError(try denied.wait(seconds: 1)) { error in
            guard let failure = error as? ClusterShell.Failure, case .localNetworkDenied = failure else {
                return XCTFail("\(error)")
            }
        }
    }

    /// Only a press the app cannot name shows its code; MOD, SET and OK never do.
    func testOnlyUnknownSwitchesShowTheirCode() {
        for known: UInt8 in [0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x05] {
            XCTAssertFalse(HandlebarKey.isUnknown(raw: known), String(format: "%02x", known))
        }
        for unknown: UInt8 in [0x40, 0x80, 0x03, 0x0C, 0x30] {
            XCTAssertTrue(HandlebarKey.isUnknown(raw: unknown), String(format: "%02x", unknown))
        }
    }

    /// The V1 switch has no OK, so its rider is never shown one; the joystick has no MOD or SET.
    func testButtonsFollowTheSwitch() {
        XCTAssertEqual(DashModel.Pad.modSet.buttons, [.mod, .set])
        XCTAssertEqual(DashModel.Pad.joystick.buttons, [.ok, .up, .down, .left, .right])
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
        // the app's own profile file goes along, signed and checked like the rest
        let profiles = try XCTUnwrap(payload.profiles)
        XCTAssertTrue(sums.contains("\(ClusterShell.md5(profiles))  zt_keyd.prof\n"))
        XCTAssertEqual(payload.files.map(\.name), ["zt_keyd", "S97ztkeyd", "ztkeyd_setup.sh", "zt_keyd.prof", "md5.txt"])
        XCTAssertFalse(profiles.contains(0x0D))
    }

    /// The rear camera's files too, listed with the md5 its script checks.
    func testBundleCarriesTheRearCameraFiles() throws {
        let files = try RearCamera.files()
        XCTAssertEqual(files.map(\.name), ["zt_cam", "zt_dvr.so", "S98ztcam", "ztcam_setup.sh", "md5.txt"])
        for program in files[0 ... 1] {
            XCTAssertEqual(program.data.prefix(4), Data([0x7F, 0x45, 0x4C, 0x46]))   // ELF
            XCTAssertEqual(program.data[18], 0xB7)                                      // e_machine AArch64
        }
        for script in files[2 ... 3] {
            XCTAssertTrue(script.data.starts(with: Data("#!/bin/sh\n".utf8)))
            XCTAssertFalse(script.data.contains(0x0D))
        }
        XCTAssertEqual(String(decoding: files[4].data, as: UTF8.self),
                       files[0 ... 2].map { "\(ClusterShell.md5($0.data))  \($0.name)\n" }.joined())
    }

    /// An installed camera is offered again when the app brings other files than it put on the dash.
    func testRearCameraKnowsWhatItInstalled() {
        let defaults = UserDefaults.standard
        let kept = ["rearCameraInstalled", "rearCameraSums"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in kept { defaults.set(value, forKey: key) } }

        RearCamera.note(installed: true)
        XCTAssertTrue(RearCamera.isInstalled)
        XCTAssertFalse(RearCamera.isOutdated)
        // put there by a build that did not note its files
        defaults.removeObject(forKey: "rearCameraSums")
        XCTAssertTrue(RearCamera.isInstalled)
        XCTAssertTrue(RearCamera.isOutdated)
        RearCamera.note(installed: false)
        XCTAssertFalse(RearCamera.isInstalled)
        XCTAssertFalse(RearCamera.isOutdated)
    }

    /// The rider is told what they can do about it, in words of their own.
    func testRearCameraAdvice() {
        let causes = ["nocamera", "nopicture", "nodraw", "nostart"].map { RearCamera.advice(for: "FAIL \($0)") }
        let other = RearCamera.advice(for: "FAIL no room: 3 kB free")
        XCTAssertEqual(Set(causes + [other]).count, 5)
        XCTAssertEqual(RearCamera.advice(for: ""), other)
    }

    /// Every model shows a picture of its own switch, in the app, with its buttons inside it.
    func testEveryModelHasItsSwitchPicture() throws {
        for dash in DashModel.bundled {
            let photo = try XCTUnwrap(HandlebarPhoto(model: dash), dash.id)
            let wanted: [HandlebarKey.Button] = dash.pad == .joystick ? [.ok] : [.mod, .set]
            for button in wanted {
                let face = try XCTUnwrap(photo.face(of: button), "\(dash.id) \(button)")
                XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(face), "\(dash.id) \(button)")
            }
        }
        for photo in HandlebarPhoto.allCases {
            let image = try XCTUnwrap(UIImage(named: photo.rawValue), photo.rawValue)
            XCTAssertEqual(image.size.width / image.size.height, photo.aspect, accuracy: 0.01, photo.rawValue)
        }
        XCTAssertNil(HandlebarPhoto(model: nil))
        XCTAssertEqual(HandlebarPhoto(model: DashModel(id: "NEW", status: .trial, pad: .joystick)), .okFuel)
        XCTAssertEqual(HandlebarPhoto(model: DashModel(id: "NEW", status: .trial, pad: .modSet)), .v1)
        // a model whose row says another switch than its picture would: the row wins
        XCTAssertEqual(HandlebarPhoto(model: DashModel(id: "703F", status: .unknown, pad: .modSet)), .v1)
        XCTAssertNil(HandlebarPhoto.v2.face(of: .set), "the cruise rocker's SET is not the dash's")
    }

    func testWithoutProfilesNoneAreListed() {
        let payload = HandlebarKeysPayload(binary: Data([1]), initScript: Data([2]), setupScript: Data([3]))
        XCTAssertFalse(String(decoding: payload.checksums, as: UTF8.self).contains("zt_keyd.prof"))
        XCTAssertEqual(payload.files.map(\.name), ["zt_keyd", "S97ztkeyd", "ztkeyd_setup.sh", "md5.txt"])
    }

    /// The update is offered when it helps: an older zt_keyd, or a dash it cannot read while the
    /// app has newer profiles than the dash.
    func testUpdateOnlyWhenItHelps() {
        var check = DashKeyUpdateCheck(latestProfiles: 3)
        XCTAssertFalse(check.needsUpdate)
        check.receive(.hello(version: 5))
        XCTAssertTrue(check.needsUpdate)
        check.receive(.hello(version: DashKeyClient.currentVersion))
        check.receive(.profiles(1))
        check.receive(.status(.ready))
        XCTAssertFalse(check.needsUpdate)
        check.receive(.status(.unsupported))
        XCTAssertTrue(check.needsUpdate)
        check.receive(.hello(version: DashKeyClient.currentVersion))
        check.receive(.profiles(3))
        check.receive(.status(.unsupported))
        XCTAssertFalse(check.needsUpdate)
    }

    // MARK: CarPlay on the dash

    /// The app brings the build it names, and md5.txt has the sums of what the dash unpacks.
    func testDashCarPlayFilesAreWhole() throws {
        var sums = ""
        for name in DashCarPlay.fileNames where name != "md5.txt" && name != "carplay368_setup.sh" {
            let data = try DashCarPlay.file(name)
            guard name.hasSuffix(".gz") else {
                sums += "\(ClusterShell.md5(data))  \(name)\n"
                continue
            }
            // gzip: a raw deflate stream between a head of 10 bytes and a tail of 8
            let packed = Data(data.dropFirst(10).dropLast(8)) as NSData
            let program = try packed.decompressed(using: .zlib) as Data
            sums += "\(ClusterShell.md5(program))  \(name.dropLast(3))\n"
        }
        XCTAssertEqual(String(decoding: try DashCarPlay.file("md5.txt"), as: UTF8.self), sums)
        XCTAssertTrue(String(decoding: try DashCarPlay.file("carplay368_setup.sh"), as: UTF8.self).hasPrefix("#!/bin/sh\n"))
        XCTAssertThrowsError(try DashCarPlay.file("missing"))
    }

    /// An update is offered when the app brings another build than it put on the dash.
    func testDashCarPlayKnowsWhatItInstalled() {
        let kept = DashCarPlay.installedBuild
        defer { DashCarPlay.installedBuild = kept }
        DashCarPlay.installedBuild = nil
        XCTAssertFalse(DashCarPlay.isInstalled)
        XCTAssertFalse(DashCarPlay.isOutdated)
        DashCarPlay.installedBuild = DashCarPlay.build
        XCTAssertTrue(DashCarPlay.isInstalled)
        XCTAssertFalse(DashCarPlay.isOutdated)
        DashCarPlay.installedBuild = "1"
        XCTAssertTrue(DashCarPlay.isInstalled)
        XCTAssertTrue(DashCarPlay.isOutdated)
    }

    /// The app's identity goes to the dash as the two files rx368 reads, and they belong together.
    func testDashCarPlayBringsItsIdentity() throws {
        let files = try DashCarPlay.identityFiles()
        XCTAssertEqual(files.map(\.name), ["certificate.p7b", "key.pem"])
        XCTAssertEqual(files[0].data, try AccessoryIdentityStore.loadBundledCertificates().chain)
        let pem = String(decoding: files[1].data, as: UTF8.self)
        XCTAssertTrue(pem.hasPrefix("-----BEGIN PRIVATE KEY-----\n"))
        let key = try P256.Signing.PrivateKey(pemRepresentation: pem)
        XCTAssertNotNil(files[0].data.range(of: key.publicKey.x963Representation))
    }

    func testDashCarPlayReportHasNoAddresses() {
        XCTAssertEqual(DashCarPlay.withoutAddresses("BLUETOOTH ok address A4:55:66:77:88:02 maker 1"),
                       "BLUETOOTH ok address - maker 1")
    }

    func testDashCarPlayStage() {
        func stage(_ name: String) -> DashCarPlay.Stage {
            .init(status: "phone known\n{\"stage\":\"\(name)\",\"last_wireless_result\":-17}")
        }
        XCTAssertEqual(stage("WAIT_PAGE"), .openPage)
        XCTAssertEqual(stage("SEARCH"), .openSettings)
        XCTAssertEqual(stage("BLUETOOTH"), .calling)
        XCTAssertEqual(stage("CONFIRM"), .pair)
        for name in ["IAP2_READY", "AUTHENTICATED", "WAIT_WIFI"] { XCTAssertEqual(stage(name), .allow) }
        for name in ["CONTROL", "WIFI_IAP2"] { XCTAssertEqual(stage(name), .starting) }
        XCTAssertEqual(stage("PICTURE"), .showing)
        XCTAssertEqual(stage("PAIRING_REFUSED"), .problem("PAIRING_REFUSED"))
        XCTAssertEqual(stage("NO_KEY_READER"), .problem("NO_KEY_READER"))
        XCTAssertEqual(DashCarPlay.Stage(status: ""), .stopped)
        XCTAssertEqual(DashCarPlay.Stage(status: "running no\n{\"stage\":\"PICTURE\"}"), .stopped)

        XCTAssertTrue(DashCarPlay.knowsPhone("phone known\n{\"stage\":\"BLUETOOTH\"}"))
        XCTAssertFalse(DashCarPlay.knowsPhone("{\"stage\":\"SEARCH\"}"))
    }

    /// The step the dash is at is the one that runs; all before it are ticked off.
    func testDashCarPlaySteps() {
        func way(_ stage: DashCarPlay.Stage, newPhone: Bool) -> String {
            let marks: [HandlebarKeysSetup.StepState: String] = [.done: "+", .running: "?"]
            return DashCarPlay.steps(at: stage, newPhone: newPhone).map { $0.id + (marks[$0.state] ?? "") }.joined(separator: " ")
        }
        XCTAssertEqual(way(.openPage, newPhone: true), "page? settings pair allow show")
        XCTAssertEqual(way(.openSettings, newPhone: true), "page+ settings? pair allow show")
        XCTAssertEqual(way(.pair, newPhone: true), "page+ settings+ pair? allow show")
        XCTAssertEqual(way(.allow, newPhone: true), "page+ settings+ pair+ allow? show")
        XCTAssertEqual(way(.starting, newPhone: true), "page+ settings+ pair+ allow+ show?")
        XCTAssertEqual(way(.showing, newPhone: true), "page+ settings+ pair+ allow+ show+")
        // an iPhone the dash knows is not asked again
        XCTAssertEqual(way(.openPage, newPhone: false), "page? call show")
        XCTAssertEqual(way(.calling, newPhone: false), "page+ call? show")
        XCTAssertEqual(way(.allow, newPhone: false), "page+ call+ show?")
        XCTAssertEqual(way(.showing, newPhone: false), "page+ call+ show+")
    }

    /// The file rx368 checks before it shows anything (guide368.c): a line, then one picture a message.
    func testDashCarPlayGuide() throws {
        let place = DashCarPlayGuide.place
        let packed = try DashCarPlayGuide.file()
        XCTAssertEqual(Array(packed.prefix(3)), [0x1F, 0x8B, 8])
        let inside = Data(packed.dropFirst(10).dropLast(8)) as NSData
        let data = try inside.decompressed(using: .zlib) as Data
        let line = Data("G368 \(place.x) \(place.y) \(place.width) \(place.height) 5\n".utf8)
        XCTAssertEqual(data.prefix(line.count), line)
        let size = place.width * place.height
        XCTAssertEqual(data.count, line.count + 5 * size)
        let pictures = (0 ..< 5).map { Data(data.dropFirst(line.count + $0 * size).prefix(size)) }
        XCTAssertEqual(Set(pictures).count, 5)
        for picture in pictures {
            XCTAssertEqual(picture.first, 0)            // black around
            XCTAssertEqual(picture.max(), 255)          // white letters
            // the message is in the lower half, and nothing touches the edges
            let rows = (0 ..< place.height).filter { row in picture.dropFirst(row * place.width).prefix(place.width).contains { $0 > 0 } }
            XCTAssertGreaterThan(try XCTUnwrap(rows.first), 4)
            XCTAssertLessThan(try XCTUnwrap(rows.last), place.height - 4)
            XCTAssertGreaterThan(try XCTUnwrap(rows.last), place.height / 2)
        }
        // inside CarPlay's part of the screen
        XCTAssertGreaterThanOrEqual(place.y, 66)
        XCTAssertLessThanOrEqual(place.y + place.height, 66 + 524)
        XCTAssertLessThanOrEqual(place.x + place.width, 1280)
    }

    func testDashCarPlayGzip() throws {
        // the well-known check value of CRC-32
        let packed = try DashCarPlayGuide.gzip(Data("123456789".utf8))
        XCTAssertEqual(Array(packed.suffix(8)), [0x26, 0x39, 0xF4, 0xCB, 9, 0, 0, 0])
    }

    func testDashCarPlaySettings() {
        var ways = JoystickWays()
        XCTAssertTrue(ways.learn(.up, signal: 3))
        XCTAssertTrue(ways.learn(.left, signal: 1))
        XCTAssertEqual(String(decoding: DashCarPlay.settings(for: ways), as: UTF8.self),
                       "# Smart Auto\nkey=J3 SHORT up\nkey=J1 SHORT left\n")
    }
}
