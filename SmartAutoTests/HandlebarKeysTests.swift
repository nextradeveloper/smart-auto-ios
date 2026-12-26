import CryptoKit
import Network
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

    private func emptyDefaults() throws -> UserDefaults {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HandlebarKeysTests.defaults"))
        defaults.removePersistentDomain(forName: "HandlebarKeysTests.defaults")
        return defaults
    }

    func testDefaultButtonsInCarPlay() throws {
        let defaults = try emptyDefaults()
        func action(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> HandlebarAction {
            HandlebarMapping.action(button, gesture, defaults: defaults)
        }
        XCTAssertEqual(action(.mod, .short), .next)
        XCTAssertEqual(action(.mod, .long), .previous)
        XCTAssertEqual(action(.mod, .double), .none)     // MOD answers at once
        XCTAssertEqual(action(.set, .short), .select)
        XCTAssertEqual(action(.set, .double), .back)     // a bike with no other button
        XCTAssertEqual(action(.set, .long), .none)       // the dash's own menu
        XCTAssertEqual(action(.ok, .short), .select)
        XCTAssertEqual(action(.ok, .long), .back)
        XCTAssertEqual(action(.back, .short), .back)
        XCTAssertEqual(action(.back, .long), .home)
        XCTAssertEqual(action(.up, .short), .previous)
        XCTAssertEqual(action(.down, .long), .next)
        XCTAssertEqual(action(.left, .short), .back)
        XCTAssertEqual(action(.right, .short), .right)

        HandlebarMapping.set(.home, for: .mod, .long, defaults: defaults)
        XCTAssertEqual(action(.mod, .long), .home)
        XCTAssertTrue(HandlebarMapping.isChosen(.mod, .long, defaults: defaults))
        HandlebarMapping.set(.previous, for: .mod, .long, defaults: defaults)   // the default again
        XCTAssertNil(defaults.object(forKey: "handlebar.action.mod.long"))
        // what an earlier version of the app knew and the dash does not
        defaults.set("playPause", forKey: "handlebar.action.mod.short")
        XCTAssertEqual(action(.mod, .short), .next)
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

    func testDashPage() {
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

    /// Only a press the app cannot name shows its code; MOD, SET, OK and BACK never do.
    func testOnlyUnknownSwitchesShowTheirCode() {
        for known: UInt8 in [0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x05] {
            XCTAssertFalse(HandlebarKey.isUnknown(raw: known), String(format: "%02x", known))
        }
        for unknown: UInt8 in [0x03, 0x0C, 0x30, 0xC0] {
            XCTAssertTrue(HandlebarKey.isUnknown(raw: unknown), String(format: "%02x", unknown))
        }
    }

    /// The four-button switch of the 368G, or the joystick, which has no MOD or SET.
    func testButtonsFollowTheSwitch() {
        XCTAssertEqual(DashModel.Pad.modSet.buttons, [.mod, .set, .ok, .back])
        XCTAssertEqual(DashModel.Pad.joystick.buttons, [.ok, .up, .down, .left, .right])
    }

    func testReadsTheScriptsAnswers() {
        XCTAssertEqual(HandlebarKeysSetup.verdict("supported: Launcher pid 9, buttons byte 00\nOK check\n"), "OK check")
        XCTAssertEqual(HandlebarKeysSetup.verdict("FAIL no backup yet"), "FAIL no backup yet")
        // What a 368G and a 368K said on 2026-12-25: the picture was on the dash, and the app said it was not.
        let driver = "[   22.376694] AICWFDBG(LOGDEBUG)\trwnx_fill_station_info RSSI:-27 "
        let said = ClusterShell.text(Data("\(driver)\r\r\n\(driver)\r\r\nOK show\r\n".utf8))
        XCTAssertEqual(said, "\(driver)\n\(driver)\nOK show\n")
        XCTAssertEqual(HandlebarKeysSetup.verdict(said), "OK show")
        XCTAssertEqual(HandlebarKeysSetup.verdict("\(driver)\r\nOK show\n"), "OK show")
        XCTAssertEqual(ClusterShell.text(Data("a\r\n\r\nb\rc".utf8).dropFirst()), "\n\nb\rc")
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

    /// The blind-spot program is sold: it comes from the shop, never with the app.
    func testBlindSpotFiles() throws {
        XCTAssertThrowsError(try HandlebarKeysPayload.file("zt_blind", in: .main))
        let goods = BlindSpotShop.Goods(licence: Data("ZTLIC\n".utf8), program: Data([0x7F, 0x45, 0x4C, 0x46]))
        let files = try RearCamera.blindSpotFiles(goods)
        XCTAssertEqual(files.map(\.name), ["zt_blind", "zt_blind.lic", "ztcam_setup.sh", "md5.txt"])
        XCTAssertEqual(String(decoding: files[3].data, as: UTF8.self),
                       files[0 ... 1].map { "\(ClusterShell.md5($0.data))  \($0.name)\n" }.joined())
    }

    /// An installed camera is offered again when the app brings other files than it put on the dash.
    func testRearCameraKnowsWhatItInstalled() {
        let defaults = UserDefaults.standard
        let kept = ["rearCameraInstalled", "rearCameraSums", "rearCameraWaitsForKey"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in kept { defaults.set(value, forKey: key) } }

        RearCamera.note(installed: true)
        XCTAssertTrue(RearCamera.isInstalled)
        XCTAssertFalse(RearCamera.isOutdated)
        // put there by a build that did not note its files
        defaults.removeObject(forKey: "rearCameraSums")
        XCTAssertTrue(RearCamera.isInstalled)
        XCTAssertTrue(RearCamera.isOutdated)
        // removed before the rider has turned the key
        RearCamera.waitsForKey = true
        RearCamera.bringsBlindSpot = true
        XCTAssertEqual(RearCamera.state, String(localized: "รอปิดเปิดกุญแจ"))
        RearCamera.note(installed: false)
        XCTAssertFalse(RearCamera.bringsBlindSpot)
        XCTAssertEqual(RearCamera.state, "")
        XCTAssertFalse(RearCamera.isInstalled)
        XCTAssertFalse(RearCamera.isOutdated)
        XCTAssertFalse(RearCamera.waitsForKey)
    }

    /// The rider is told what they can do about it, in words of their own.
    func testRearCameraAdvice() {
        let causes = ["nocamera", "nopicture", "nodraw", "noroom", "nolicence", "nostart"].map { RearCamera.advice(for: "FAIL \($0)") }
        let other = RearCamera.advice(for: "FAIL no room: 3 kB free")
        XCTAssertEqual(Set(causes + [other]).count, 7)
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
        XCTAssertEqual(stage("SEARCH"), .choose)
        XCTAssertEqual(stage("BLUETOOTH"), .calling)
        XCTAssertEqual(stage("CONFIRM"), .pair)
        for name in ["IAP2_READY", "AUTHENTICATED", "WAIT_WIFI"] { XCTAssertEqual(stage(name), .allow) }
        for name in ["CONTROL", "WIFI_IAP2"] { XCTAssertEqual(stage(name), .starting) }
        XCTAssertEqual(stage("PICTURE"), .showing)
        XCTAssertEqual(stage("PAIRING_REFUSED"), .problem("PAIRING_REFUSED"))
        XCTAssertEqual(stage("NO_KEY_READER"), .problem("NO_KEY_READER"))
        XCTAssertEqual(stage("NO_PICTURE"), .problem("NO_PICTURE"))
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
        XCTAssertEqual(way(.openPage, newPhone: true), "page? choose pair allow show")
        XCTAssertEqual(way(.choose, newPhone: true), "page+ choose? pair allow show")
        XCTAssertEqual(way(.pair, newPhone: true), "page+ choose+ pair? allow show")
        XCTAssertEqual(way(.allow, newPhone: true), "page+ choose+ pair+ allow? show")
        XCTAssertEqual(way(.starting, newPhone: true), "page+ choose+ pair+ allow+ show?")
        XCTAssertEqual(way(.showing, newPhone: true), "page+ choose+ pair+ allow+ show+")
        // an iPhone the dash knows is asked nothing, and called whatever page is open
        XCTAssertEqual(way(.calling, newPhone: false), "call? show")
        XCTAssertEqual(way(.allow, newPhone: false), "call? show")
        XCTAssertEqual(way(.starting, newPhone: false), "call+ show?")
        XCTAssertEqual(way(.showing, newPhone: false), "call+ show+")
    }

    /// The file rx368 checks before it shows anything (guide368.c): for each screen a line, then one picture a message.
    func testDashCarPlayGuide() throws {
        let packed = try DashCarPlayGuide.file()
        XCTAssertEqual(Array(packed.prefix(3)), [0x1F, 0x8B, 8])
        let inside = Data(packed.dropFirst(10).dropLast(8)) as NSData
        var data = Data(try inside.decompressed(using: .zlib) as Data)
        // CarPlay's part of the screen of a 368G and of a 368K, as rx368 has them
        let areas = [CGRect(x: 0, y: 66, width: 1280, height: 524), CGRect(x: 0, y: 60, width: 1024, height: 420)]
        XCTAssertEqual(DashCarPlayGuide.places.count, areas.count)
        for (place, area) in zip(DashCarPlayGuide.places, areas) {
            let line = Data("G368 \(place.x) \(place.y) \(place.width) \(place.height) 7\n".utf8)
            XCTAssertEqual(data.prefix(line.count), line)
            let size = place.width * place.height
            let pictures = (0 ..< 7).map { Data(data.dropFirst(line.count + $0 * size).prefix(size)) }
            data = Data(data.dropFirst(line.count + 7 * size))
            XCTAssertEqual(Set(pictures).count, 7)
            for picture in pictures {
                XCTAssertEqual(picture.count, size)
                XCTAssertEqual(picture.first, 0)            // black around
                XCTAssertEqual(picture.max(), 255)          // white letters
                // the message is in the lower half, and nothing touches the edges
                let rows = (0 ..< place.height).filter { row in picture.dropFirst(row * place.width).prefix(place.width).contains { $0 > 0 } }
                XCTAssertGreaterThan(try XCTUnwrap(rows.first), 2)
                XCTAssertLessThan(try XCTUnwrap(rows.last), place.height - 2)
                XCTAssertGreaterThan(try XCTUnwrap(rows.last), place.height / 2)
            }
            XCTAssertTrue(area.contains(CGRect(x: place.x, y: place.y, width: place.width, height: place.height)))
        }
        XCTAssertTrue(data.isEmpty)
        // the first that fits is taken: a 368K must not get the 368G's
        let large = DashCarPlayGuide.places[0]
        XCTAssertFalse(areas[1].contains(CGRect(x: large.x, y: large.y, width: large.width, height: large.height)))
    }

    func testDashCarPlayGzip() throws {
        // the well-known check value of CRC-32
        let packed = try DashCarPlayGuide.gzip(Data("123456789".utf8))
        XCTAssertEqual(Array(packed.suffix(8)), [0x26, 0x39, 0xF4, 0xCB, 9, 0, 0, 0])
    }

    /// rx368's settings file: every button, the joystick by the signals the rider taught.
    func testDashCarPlaySettings() throws {
        let defaults = try emptyDefaults()
        var ways = JoystickWays()
        XCTAssertTrue(ways.learn(.up, signal: 3))
        XCTAssertTrue(ways.learn(.left, signal: 1))
        HandlebarMapping.set(.siri, for: .back, .long, defaults: defaults)
        func settings() -> [String] {
            String(decoding: DashCarPlay.settings(ways: ways, defaults: defaults), as: UTF8.self).components(separatedBy: "\n")
        }
        XCTAssertEqual(settings(), [
            "# Smart Auto",
            "key=MOD SHORT next", "key=MOD DOUBLE none", "key=MOD LONG previous",
            "key=SET SHORT select", "key=SET LONG none",
            "key=OK SHORT select", "key=OK DOUBLE none", "key=OK LONG back",
            "key=BACK SHORT back", "key=BACK DOUBLE none", "key=BACK LONG siri",
            "key=J3 SHORT previous", "key=J3 LONG previous", "key=J1 SHORT back", "key=J1 LONG back", "",
        ])
        HandlebarMapping.set(.home, for: .set, .double, defaults: defaults)     // the rider's own wish
        XCTAssertTrue(settings().contains("key=SET DOUBLE home"))
    }

    // MARK: The Lock Screen's remote

    /// It takes the names of buttons the bike does not have; the rider's own keep what they do.
    func testRemoteLeavesTheRidersButtonsAlone() throws {
        let defaults = try emptyDefaults()
        var ways = JoystickWays()
        for (signal, way) in JoystickWays.asked.enumerated() { XCTAssertTrue(ways.learn(way, signal: signal + 1)) }
        for hasJoystick in [false, true] {
            func settings(remote: Bool) -> [String] {
                String(decoding: DashCarPlay.settings(ways: ways, defaults: defaults, remote: remote, hasJoystick: hasJoystick),
                       as: UTF8.self).components(separatedBy: "\n").filter { $0.hasPrefix("key=") }
            }
            let names = hasJoystick ? ["MOD", "SET", "BACK"] : ["J1", "J2", "J3"]
            func isRemotes(_ line: String) -> Bool { names.contains { line.hasPrefix("key=\($0) ") } }
            XCTAssertEqual(settings(remote: true).filter { !isRemotes($0) }, settings(remote: false).filter { !isRemotes($0) })
            XCTAssertEqual(settings(remote: true).filter(isRemotes), [
                "key=\(names[0]) SHORT select", "key=\(names[0]) LONG previous",
                "key=\(names[1]) SHORT next", "key=\(names[1]) LONG back",
                "key=\(names[2]) SHORT home", "key=\(names[2]) LONG siri",
                "key=\(names[0]) DOUBLE none", "key=\(names[1]) DOUBLE none", "key=\(names[2]) DOUBLE none",
            ])
        }
        XCTAssertEqual(DashRemoteKeys.press(.voice, hasJoystick: false), "J3 LONG")
        XCTAssertEqual(DashRemoteKeys.press(.select, hasJoystick: true), "MOD SHORT")
    }

    /// App Store Connect refused build 193 for it (90626).
    func testRemoteButtonsAreNotNamedSiri() {
        for button in DashRemoteButton.allCases {
            let title = DashRemoteButton.caseDisplayRepresentations[button].map { String(localized: $0.title) } ?? ""
            XCTAssertFalse(title.isEmpty, button.rawValue)
            XCTAssertFalse((button.rawValue + title).lowercased().contains("siri"), button.rawValue)
        }
    }

    func testRemotePress() async throws {
        func press(_ hello: String, takes: Bool = true) async throws -> (note: DashRemoteNote, heard: String) {
            let dash = try FakeKeyd(hello: hello, takes: takes)
            let port = try await dash.start()
            let note = await DashRemoteKeys.send("J1 SHORT", host: "127.0.0.1", port: port, within: 2)
            return (note, dash.heard)
        }
        var result = try await press("ZTKEYD 11\nPROFILES 4\nSTATUS ready\nMODE 4\n")
        XCTAssertEqual(result.note, .ready)
        XCTAssertEqual(result.heard, "PRESS J1 SHORT\n")
        result = try await press("ZTKEYD 11\nPROFILES 4\nSTATUS ready\nMODE 1\n")
        XCTAssertEqual(result.note, .openPage)
        result = try await press("ZTKEYD 10\nPROFILES 4\nSTATUS ready\nMODE 4\n")
        XCTAssertEqual(result.note, .outdated)
        XCTAssertEqual(result.heard, "")
        result = try await press("ZTKEYD 11\n", takes: false)
        XCTAssertEqual(result.note, .offline)
    }

    func testOnlyThe150XHasNoCamera() {
        XCTAssertEqual(DashModel.bundled.filter { !$0.hasCamera }.map(\.id), ["150X"])
    }

    // MARK: Shop

    func testShopListsEveryModelTheRidersFirst() {
        let own = DashModel.bundled.first { $0.id == "368K" }
        XCTAssertEqual(ShopCatalog.models(in: DashModel.bundled, own: own).map(\.id),
                       ["368K", "368G", "368G ETC (2026)", "368E ETC", "368D", "703F", "350E", "350D", "150X"])
        let closed = DashModel.bundled.first { $0.id == "150X" }
        XCTAssertEqual(ShopCatalog.models(in: DashModel.bundled, own: closed).first?.id, "150X")
    }

    func testShopSearchAndFilter() {
        let models = ShopCatalog.models(in: DashModel.bundled, own: nil)
        func ids(_ query: String, _ id: String? = nil) -> [String] {
            ShopCatalog.search(models, query: query, only: id).map(\.id)
        }
        XCTAssertEqual(ids("  "), models.map(\.id))
        XCTAssertEqual(ids("zontes etc"), ["368G ETC (2026)", "368E ETC"])
        XCTAssertEqual(ids("368g", "368K"), [])
        XCTAssertEqual(ids("", "368D"), ["368D"])
        XCTAssertEqual(ids("999"), [])
    }

    // MARK: Reaching a dash that is slow to open telnet (368G ETC 2026)

    func testConnectKeepsTryingAcrossRefusals() throws {
        var tries = 0
        var clock = Date(timeIntervalSince1970: 0)
        let value = try HandlebarKeysSetup.retrying(until: Date(timeIntervalSince1970: 60),
                                                    now: { clock }, sleep: { clock += $0 }) { () -> Int in
            tries += 1
            if tries < 4 { throw ClusterShell.Failure.refused }   // telnet not up yet while the Launcher boots
            return tries
        }
        XCTAssertEqual(value, 4)
        XCTAssertEqual(tries, 4)
    }

    func testConnectGivesUpAfterTheBudget() {
        var tries = 0
        var clock = Date(timeIntervalSince1970: 0)
        XCTAssertThrowsError(try HandlebarKeysSetup.retrying(until: Date(timeIntervalSince1970: 5),
                                                             now: { clock }, sleep: { clock += $0 }) { () -> Int in
            tries += 1
            throw ClusterShell.Failure.refused
        }) { XCTAssertTrue($0 is ClusterShell.Failure) }
        XCTAssertEqual(tries, 4)   // three sleeps of 2 s reach the 5 s budget, then one last try
    }

    func testConnectDoesNotRetryAPermissionWall() {
        var tries = 0
        XCTAssertThrowsError(try HandlebarKeysSetup.retrying(until: Date(timeIntervalSince1970: 60),
                                                             now: { Date(timeIntervalSince1970: 0) }, sleep: { _ in }) { () -> Int in
            tries += 1
            throw ClusterShell.Failure.localNetworkDenied
        })
        XCTAssertEqual(tries, 1)
        XCTAssertTrue(HandlebarKeysSetup.worthRetrying(.refused))
        XCTAssertTrue(HandlebarKeysSetup.worthRetrying(.network(nil)))
        XCTAssertFalse(HandlebarKeysSetup.worthRetrying(.localNetworkDenied))
        XCTAssertFalse(HandlebarKeysSetup.worthRetrying(.passwordProtected))
    }
}

/// zt_keyd as a phone sees it: says hello, and repeats a press to who asked for it.
private final class FakeKeyd: @unchecked Sendable {
    private let hello: String, takes: Bool
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-keyd")
    private var connection: NWConnection?
    private var received = ""

    init(hello: String, takes: Bool) throws {
        self.hello = hello
        self.takes = takes
        listener = try NWListener(using: .tcp)
    }

    deinit { listener.cancel() }

    var heard: String { queue.sync { received } }

    func start() async throws -> UInt16 {
        let ready = AsyncThrowingStream<UInt16, Error> { stream in
            listener.newConnectionHandler = { [weak self] in self?.take($0) }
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
        connection.send(content: Data(hello.utf8), completion: .idempotent)
        read(connection)
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self, let data, !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            received += text
            if takes, text.hasPrefix("PRESS ") {
                connection.send(content: Data(("KEY " + text.dropFirst(6)).utf8), completion: .idempotent)
            }
            if !isComplete, error == nil { read(connection) }
        }
    }
}
