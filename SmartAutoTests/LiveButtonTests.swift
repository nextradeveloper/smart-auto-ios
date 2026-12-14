import XCTest
@testable import SmartAuto

final class LiveButtonTests: XCTestCase {
    @MainActor
    func testV1TrialRejectsWiFiOnlyAndNeverLearnsTheLegacySender() throws {
        let model = try XCTUnwrap(DashModel.all.first { $0.is368GV1 })
        let store = BikeDataStore()
        store.chooseModel(model)
        let feed = BikeDataFeed(store: store)
        let preview = UUID()
        store.forwardedButtons.beginPreview(preview)
        for message in [DashKeyMessage.hello(version: 4), .status(.ready)] {
            store.receivePreview(message, id: preview)
            feed.receive(message)
        }
        XCTAssertTrue(store.profile.installed)
        XCTAssertFalse(store.forwardedButtons.canStartPairing(for: model))
        store.forwardedButtons.startPairing(for: model)
        XCTAssertNil(store.forwardedButtons.testID)
        store.forwardedButtons = ForwardedButtonSession(connected: true)
        store.forwardedButtons.beginPreview(preview)
        store.forwardedButtons.senderStatus(.hello(version: 4))
        store.forwardedButtons.senderStatus(.status(.ready))
        store.forwardedButtons.startPairing(for: model)
        let attempt = try XCTUnwrap(store.forwardedButtons.testID)
        XCTAssertEqual(store.forwardedButtons.pairing?.prompts, [.mod, .set])
        for button in [HandlebarKey.Button.mod, .set] {
            let key = HandlebarKey(button: button, press: .short)
            store.observeButton(.sender(key))
            store.forwardedButtons.captureSender(key)
            store.forwardedButtons.changePairing(attempt) { $0.confirmAgain() }
            store.forwardedButtons.captureSender(key)
            store.forwardedButtons.changePairing(attempt) { $0.advance(skip: false) }
        }
        store.observeButton(.appStatusAck)
        store.observeButton(.raw(1))
        store.observeButton(.rejected(.sender, .wrongProtocol))
        XCTAssertNil(store.forwardedButtons.pairing?.hint)
        XCTAssertEqual(store.forwardedButtons.pairing?.senderClicks, 4)
        XCTAssertNil(store.receiveForwardedButton(try XCTUnwrap(ForwardedButton(code: 4208, type: 4))))
        XCTAssertNil(store.receiveForwardedButton(try XCTUnwrap(ForwardedButton(code: 4208, type: 2)),
                                                   allowsControl: false))
        XCTAssertEqual(store.forwardedButtons.pairing?.hint, .menu)
        XCTAssertEqual(store.forwardedButtons.pairing?.projectionClicks, 0)
        XCTAssertEqual(store.forwardedButtons.pairing?.stage, .listening)
        XCTAssertNil(store.forwardedButtons.pairing?.source)
        XCTAssertFalse(store.savePairing(attempt))
        store.forwardedButtons.finish()
        XCTAssertTrue(store.profile.installed)
        XCTAssertEqual(store.profile.senderVersion, 4)
        XCTAssertNil(store.pairedButtons)
    }

    @MainActor
    func testV1EasyConnOptInKeepsOriginalSettingsAndPreventsDoubleActions() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = BikeDataStore(defaults: defaults)
        let model = try XCTUnwrap(DashModel.all.first { $0.is368GV1 })
        store.selectVehicle("V1")
        store.chooseModel(model)
        store.setInstalled(true, version: 4)
        let mode = try XCTUnwrap(ForwardedButton(code: 4208, type: 2))
        let set = try XCTUnwrap(ForwardedButton(code: 4359, type: 2))
        store.setAction(.home, for: mode)
        let original = store.profile
        store.forwardedButtons = ForwardedButtonSession(connected: true)
        XCTAssertEqual(store.receiveForwardedButton(mode), .home)
        store.forwardedButtons.senderStatus(.hello(version: 4))
        store.forwardedButtons.senderStatus(.status(.ready))
        XCTAssertNil(store.receiveForwardedButton(mode))
        store.forwardedButtons.startPairing(for: model)
        let test = try XCTUnwrap(store.forwardedButtons.testID)
        for (input, button) in [(mode, HandlebarKey.Button.mod), (set, .set)] {
            let key = HandlebarKey(button: button, press: .short)
            store.forwardedButtons.captureSender(key)
            XCTAssertNil(store.receiveForwardedButton(input))
            store.forwardedButtons.changePairing(test) { $0.confirmAgain() }
            store.forwardedButtons.captureSender(key)
            XCTAssertEqual(store.forwardedButtons.pairing?.stage, .confirming(.easyConn(input)))
            store.forwardedButtons.clearSource()
            store.forwardedButtons.senderStatus(.hello(version: 4))
            store.forwardedButtons.senderStatus(.status(.ready))
            XCTAssertNil(store.receiveForwardedButton(input))
            store.forwardedButtons.changePairing(test) { $0.advance(skip: false) }
        }
        XCTAssertEqual(store.forwardedButtons.pairing?.projectionClicks, 4)
        XCTAssertEqual(store.forwardedButtons.pairing?.senderClicks, 4)
        XCTAssertEqual(store.profile, original)
        XCTAssertTrue(store.savePairing(test))
        XCTAssertEqual(store.receiveForwardedButton(mode), .knobNext)
        XCTAssertEqual(store.receiveForwardedButton(set), .select)
        XCTAssertNil(store.pairedButtons?.control(for: .sender(.init(button: .mod, press: .short))))
        XCTAssertNil(store.receiveForwardedButton(set, allowsControl: false))
        let reopened = BikeDataStore(defaults: defaults)
        reopened.selectVehicle("V1")
        XCTAssertEqual(reopened.pairedButtons, store.pairedButtons)
        reopened.forwardedButtons = ForwardedButtonSession(connected: true)
        reopened.forwardedButtons.startPairing(for: model)
        let stale = try XCTUnwrap(reopened.forwardedButtons.testID)
        reopened.forwardedButtons = ForwardedButtonSession()
        XCTAssertFalse(reopened.savePairing(stale))
        XCTAssertEqual(reopened.pairedButtons, store.pairedButtons)
        reopened.resetPairing()
        XCTAssertEqual(reopened.profile, original)
        reopened.forwardedButtons = ForwardedButtonSession(connected: true)
        XCTAssertEqual(reopened.receiveForwardedButton(mode), .home)
    }

    func testModeAndSetOnlyLearnShortNavigationAndKeepProfilesSeparate() throws {
        let models = DashModel.all.filter(\.usesModeAndSet)
        XCTAssertEqual(Set(models.map(\.id)), ["368D", "368K"])
        for model in models {
            let other = try XCTUnwrap(models.first { $0 != model })
            var session = ForwardedButtonSession()
            session.beginPreview(UUID())
            session.senderStatus(.buttons(version: 1, model: other.reportKey))
            session.senderStatus(.status(.ready))
            XCTAssertFalse(session.canStartPairing(for: model))
            session.senderStatus(.buttons(version: 1, model: model.reportKey))
            session.senderStatus(.status(.ready))
            session.startPairing(for: model)
            let id = try XCTUnwrap(session.testID)
            XCTAssertEqual(session.pairing?.current?.pairingTitle(for: model), "MODE")
            session.previewKey(.init(button: .set, press: .short), model: model, at: 1)
            XCTAssertEqual(session.pairing?.hint, .wrongButton)
            session.previewKey(.init(button: .mod, press: .long), model: model, at: 2)
            XCTAssertEqual(session.pairing?.hint, .shortPress)
            session.capture(try XCTUnwrap(ForwardedButton(code: 4359, type: 4)))
            XCTAssertNil(session.pairing?.source)
            XCTAssertEqual(session.pairing?.stage, .listening)
            for (i, button) in [HandlebarKey.Button.mod, .set].enumerated() {
                let key = HandlebarKey(button: button, press: .short)
                session.previewKey(key, model: model, at: Double(i + 3))
                session.changePairing(id) { $0.confirmAgain() }
                session.previewKey(key, model: model, at: Double(i + 3) + 0.5)
                session.changePairing(id) { $0.advance(skip: false) }
            }
            let profile = try XCTUnwrap(session.pairing?.result)
            XCTAssertEqual(profile.modelID, model.id)
            XCTAssertEqual(profile.control(for: .sender(.init(button: .mod, press: .short))), .knobNext)
            XCTAssertEqual(profile.control(for: .sender(.init(button: .set, press: .short))), .select)
            XCTAssertNil(profile.control(for: .sender(.init(button: .set, press: .long))))
        }
    }

    func testJoystickGuideShowsTheSelectedEdgeOnTheSameSwitch() throws {
        for pad in HandlebarPad.allCases where pad.usesJoystick {
            let center = try XCTUnwrap(pad.face(for: .ok))
            for direction in [DashButtonTrial.Prompt.left, .right, .up, .down] {
                let edge = try XCTUnwrap(pad.face(for: XCTUnwrap(direction.highlight)))
                XCTAssertTrue(center.contains(edge))
                switch direction {
                case .left: XCTAssertLessThan(edge.maxX, center.midX)
                case .right: XCTAssertGreaterThan(edge.minX, center.midX)
                case .up: XCTAssertLessThan(edge.maxY, center.midY)
                case .down: XCTAssertGreaterThan(edge.minY, center.midY)
                default: XCTFail("Expected direction")
                }
            }
        }
    }

    func testWaitingHintDistinguishesSilentMenuAndUnsupportedWithoutTeaching() throws {
        var session = ForwardedButtonSession(connected: true)
        session.beginPreview(UUID())
        session.startPairing(for: .g368ETC)
        let id = try XCTUnwrap(session.testID)
        session.show(.appStatusAck)
        session.show(.raw(0x10))
        XCTAssertNil(session.pairing?.hint)
        session.show(.rejected(.sender, .focusBlocked))
        XCTAssertEqual(session.pairing?.hint, .menu)
        session.changePairing(id) { $0.choose(.left) }
        XCTAssertNil(session.pairing?.hint)
        session.show(.easyConn(5000, 0))
        XCTAssertEqual(session.pairing?.hint, .unsupported)
        session.show(.rejected(.sender, .differentModel))
        XCTAssertEqual(session.pairing?.hint, .wrongModel)
        session.show(.control(1, .long))
        XCTAssertEqual(session.pairing?.hint, .shortPress)
        XCTAssertNil(session.pairing?.source)
        XCTAssertEqual(session.pairing?.stage, .listening)
        let valid = try XCTUnwrap(ForwardedButton(code: 5500, type: 2))
        session.capture(valid)
        XCTAssertNil(session.pairing?.hint)
        XCTAssertEqual(session.pairing?.stage, .first(.easyConn(valid)))
    }

    @MainActor
    func testExistingSenderNeedsLiveMatchingKeyBeforeWiFiTeaching() throws {
        for model in DashModel.all where model == .g368ETC || ["368D", "368K"].contains(model.id) {
            let store = BikeDataStore()
            store.chooseModel(model)
            let feed = BikeDataFeed(store: store)
            let preview = UUID()
            store.forwardedButtons.beginPreview(preview)
            var stream = DashSenderSession(allowButtons: true)
            func receive(_ line: String) throws {
                let message = try XCTUnwrap(DashKeyMessage(line: line))
                XCTAssertTrue(stream.accept(message))
                feed.receive(message)
                store.receivePreview(message, id: preview)
            }
            try receive("ZTKEYD 4")
            try receive("STATUS ready")
            XCTAssertFalse(store.profile.installed)
            XCTAssertTrue(store.forwardedButtons.awaitingLegacyKey(for: model))
            try receive("RAW 10")
            try receive(model == .g368ETC ? "KEY MOD SHORT" : "KEY OK SHORT")
            let expected: [HandlebarKey.Button] = model == .g368ETC ? [.ok] : [.mod, .set]
            let first = try XCTUnwrap(expected.first)
            try receive("KEY \(first.rawValue) LONG")
            XCTAssertFalse(store.forwardedButtons.canStartPairing(for: model))
            try receive("KEY \(first.rawValue) SHORT")
            XCTAssertTrue(store.forwardedButtons.canStartPairing(for: model))
            XCTAssertFalse(store.forwardedButtons.connected)
            store.forwardedButtons.startPairing(for: model)
            let id = try XCTUnwrap(store.forwardedButtons.testID)
            XCTAssertEqual(store.forwardedButtons.pairing?.stage, .listening)
            XCTAssertEqual(store.forwardedButtons.pairing?.prompts.count, expected.count)
            for key in expected {
                try receive("KEY \(key.rawValue) SHORT")
                XCTAssertFalse(store.savePairing(id))
                store.forwardedButtons.changePairing(id) { $0.confirmAgain() }
                try receive("KEY \(key.rawValue) SHORT")
                store.forwardedButtons.changePairing(id) { $0.advance(skip: false) }
            }
            XCTAssertTrue(store.savePairing(id))
            let saved = try XCTUnwrap(store.pairedButtons)
            XCTAssertEqual(saved.bindings.count, expected.count)
            XCTAssertEqual(saved.control(for: .sender(.init(button: first, press: .short))),
                           model == .g368ETC ? .select : .knobNext)
            XCTAssertNil(saved.control(for: .sender(.init(button: .up, press: .short))))
            XCTAssertFalse(store.profile.installed)
            try receive("STATUS waiting")
            try receive("STATUS ready")
            XCTAssertFalse(store.forwardedButtons.canStartPairing(for: model))
            XCTAssertTrue(store.forwardedButtons.awaitingLegacyKey(for: model))
            store.forwardedButtons.endPreview(preview)
            XCTAssertNil(store.forwardedButtons.legacyPreviewModel)
        }
    }

    func testOldSenderCannotTeachWhileMenuIsOpenOrStealJoystickFocus() throws {
        var session = ForwardedButtonSession()
        session.beginPreview(UUID())
        session.senderStatus(.hello(version: 4))
        session.senderStatus(.status(.ready))
        let ok = HandlebarKey(button: .ok, press: .short)
        session.previewPage(14, at: 0)
        session.previewKey(ok, model: .g368ETC, at: 1)
        session.previewPage(0, at: 2)
        session.previewKey(ok, model: .g368ETC, at: 2.1)
        XCTAssertNil(session.legacyPreviewModel)
        session.previewKey(ok, model: .g368ETC, at: 3)
        XCTAssertTrue(session.canStartPairing(for: .g368ETC))
        session.startPairing(for: .g368ETC)
        session.senderStatus(.status(.unsupported))
        XCTAssertNil(session.pairing)
        XCTAssertNil(session.legacyPreviewModel)
        session = ForwardedButtonSession(connected: true)
        session.senderStatus(.hello(version: 4))
        session.senderStatus(.status(.ready))
        session.startPairing(for: .g368ETC)
        session.capture(try XCTUnwrap(ForwardedButton(code: 4359, type: 2)))
        session.captureSender(ok)
        XCTAssertEqual(session.pairing?.prompts, [.ok, .up, .down, .left, .right])
    }

    func testEasyConnDecoderDistinguishesInvalidInputFromUnknownKeys() {
        let cases: [(String, EasyConnButtonPacket.Failure)] = [
            ("", .empty), ("{", .invalidJSON), ("[]", .notObject),
            (#"{"type":2}"#, .missingCode), (#"{"code":16}"#, .missingType),
            (#"{"code":false,"type":2}"#, .invalidCode),
            (#"{"code":1.5,"type":2}"#, .invalidCode),
            (#"{"code":16,"type":"2.0"}"#, .invalidType),
            (#"{"code":"0x10","type":2}"#, .invalidCode),
            (#"{"code":"1e2","type":2}"#, .invalidCode),
            (#"{"code":"65536","type":2}"#, .codeOutOfRange),
            (#"{"code":16,"type":"256"}"#, .typeOutOfRange),
            (#"{"code":16,"type":null}"#, .invalidType),
            (#"{"code":0,"type":2}"#, .codeOutOfRange),
            (#"{"code":65536,"type":2}"#, .codeOutOfRange),
            (#"{"code":16,"type":256}"#, .typeOutOfRange),
            (String(repeating: "a", count: 4097), .oversized)
        ]
        for (text, reason) in cases {
            let payload = Data(text.utf8)
            XCTAssertEqual(EasyConnButtonPacket(payload), .invalid(reason))
            XCTAssertNil(DashSession.parseButtonEvent(payload))
        }
        XCTAssertEqual(EasyConnButtonPacket(Data(#"{"code":16,"type":2}"#.utf8)), .key(code: 16, type: 2))
        XCTAssertEqual(EasyConnButtonPacket(Data(#"{"code":"4359","type":"2"}"#.utf8)), .key(code: 4359, type: 2))
        XCTAssertEqual(EasyConnButtonPacket(Data(#"{"code":16,"type":9}"#.utf8)), .key(code: 16, type: 9))
        XCTAssertNil(ForwardedButton(code: 16, type: 9))
    }

    @MainActor
    func testEasyConnNavigationWithNoSeparateSender() throws {
        for model in DashModel.all where model.canPairButtons {
            let store = BikeDataStore()
            store.chooseModel(model)
            store.forwardedButtons = ForwardedButtonSession(connected: true)
            store.forwardedButtons.beginPreview(UUID())
            let joystick = try XCTUnwrap(HandlebarPad(model: model)).usesJoystick
            let codes = joystick ? [4359, 4357, 4358, 4355, 4356] : [4208, 4359]
            let expected: [CarPlayControl] = joystick
                ? [.select, .knobPrevious, .knobNext, .back, .home] : [.knobNext, .select]
            let inputs = try codes.map { code -> ForwardedButton in
                let json = Data("{\"code\":\(code),\"type\":2}".utf8)
                let event = try XCTUnwrap(DashSession.parseButtonEvent(json))
                return try XCTUnwrap(ForwardedButton(code: event.code, type: event.type))
            }
            let first = try XCTUnwrap(inputs.first)
            XCTAssertNil(store.receiveForwardedButton(first, allowsControl: false))
            store.forwardedButtons.startPairing(for: model)
            let id = try XCTUnwrap(store.forwardedButtons.testID)
            XCTAssertNil(store.receiveForwardedButton(first, allowsControl: false))
            XCTAssertEqual(store.forwardedButtons.pairing?.stage, .listening)
            for input in inputs {
                XCTAssertNil(store.receiveForwardedButton(input))
                store.forwardedButtons.changePairing(id) { $0.confirmAgain() }
                XCTAssertNil(store.receiveForwardedButton(input))
                store.forwardedButtons.changePairing(id) { $0.advance(skip: false) }
            }
            XCTAssertTrue(store.savePairing(id))
            XCTAssertFalse(store.profile.installed)
            XCTAssertNil(store.forwardedButtons.senderSnapshot)
            XCTAssertEqual(inputs.compactMap { store.receiveForwardedButton($0) }, expected)
            XCTAssertNil(store.receiveForwardedButton(first, allowsControl: false))
            store.forwardedButtons = ForwardedButtonSession()
            XCTAssertNil(store.receiveForwardedButton(first))
        }
    }

    @MainActor
    func testWiFiLiveBytesAreNotBindingsOrExtraPresses() throws {
        let store = BikeDataStore()
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368G" })
        store.chooseModel(model)
        let id = UUID()
        store.forwardedButtons.beginPreview(id)
        var session = DashSenderSession(allowButtons: true)
        for line in ["ZTKEYD 4", "STATUS ready", "RAW 10", "KEY OK SHORT", "RAW 00"] {
            let event = try XCTUnwrap(DashKeyMessage(line: line))
            XCTAssertTrue(session.accept(event))
            store.receivePreview(event, id: id)
        }
        XCTAssertEqual(store.forwardedButtons.live.last, .named(.init(button: .ok, press: .short)))
        XCTAssertEqual(store.forwardedButtons.live.lastNonzeroByte, 0x10)
        XCTAssertEqual(store.forwardedButtons.live.lastByte, 0)
        XCTAssertEqual(store.forwardedButtons.live.sampleCount, 2)
        XCTAssertEqual(store.forwardedButtons.live.count, 1)
        XCTAssertEqual(LiveButtonReading.hex(16), "0x10")
        XCTAssertEqual(LiveButtonReading.hex(1), "0x01")
        store.receivePreview(.raw(0x01), id: id)
        XCTAssertNil(store.forwardedButtons.live.last)
        XCTAssertEqual(store.forwardedButtons.live.count, 1)
        XCTAssertFalse(store.forwardedButtons.connected)
        store.forwardedButtons.begin(model: model)
        XCTAssertNil(store.forwardedButtons.testID)
        XCTAssertNil(store.pairedButtons)
        store.forwardedButtons.endPreview(id)
        store.receivePreview(.raw(0x10), id: id)
        XCTAssertEqual(store.forwardedButtons.live, LiveButtonReading())
    }

    @MainActor
    func testDirectReadyModelCanTeachWithoutDrivingCarPlay() throws {
        for name in ["368D", "368K"] {
            let store = BikeDataStore()
            let model = try XCTUnwrap(DashModel.all.first { $0.id == name })
            store.chooseModel(model)
            let id = UUID()
            store.forwardedButtons.beginPreview(id)
            let greeting = DashKeyMessage.controls(model: model.reportKey, layout: 9)
            store.receivePreview(greeting, id: id)
            XCTAssertFalse(store.forwardedButtons.canStartPairing(for: model))
            store.receivePreview(.status(.ready), id: id)
            store.forwardedButtons.startPairing(for: model)
            let test = try XCTUnwrap(store.forwardedButtons.testID)
            // Synthetic codes only. No meaning is assigned before the two confirmations.
            for code: UInt16 in [16, 1] {
                store.receivePreview(.raw(UInt8(code)), id: id)
                XCTAssertNil(store.forwardedButtons.live.lastNonzeroByte)
                XCTAssertEqual(store.forwardedButtons.pairing?.stage, .listening)
                store.receivePreview(.control(code: code, press: .short), id: id)
                store.forwardedButtons.changePairing(test) { $0.confirmAgain() }
                store.receivePreview(.control(code: code, press: .short), id: id)
                store.forwardedButtons.changePairing(test) { $0.advance(skip: false) }
            }
            XCTAssertEqual(store.forwardedButtons.live.count, 4)
            XCTAssertTrue(store.savePairing(test))
            XCTAssertNil(store.receiveDisplayControl(code: 16, press: .short))
            XCTAssertFalse(store.profile.installed)
            store.forwardedButtons = ForwardedButtonSession(connected: true)
            store.forwardedButtons.senderStatus(greeting)
            store.forwardedButtons.senderStatus(.status(.ready))
            store.receivePreview(.control(code: 16, press: .short), id: id)
            XCTAssertEqual(store.forwardedButtons.live.count, 0)
            XCTAssertEqual(store.receiveDisplayControl(code: 16, press: .short), .knobNext)
            XCTAssertEqual(store.receiveDisplayControl(code: 1, press: .short), .select)
        }
    }

    @MainActor
    func testFiveWayCodesFollowTheLearnedOrderAndStopOnLayoutChange() throws {
        let model = DashModel.g368ETC
        let store = BikeDataStore()
        store.chooseModel(model)
        let id = UUID()
        store.forwardedButtons.beginPreview(id)
        var session = DashSenderSession(allowButtons: true)
        let greeting = try XCTUnwrap(DashKeyMessage(line: "CONTROLS 1 368G-ETC-2026 7"))
        for event in [greeting, .status(.ready)] {
            XCTAssertTrue(session.accept(event))
            store.receivePreview(event, id: id)
        }
        store.forwardedButtons.startPairing(for: model)
        let test = try XCTUnwrap(store.forwardedButtons.testID)
        let codes: [UInt16] = [60000, 513, 31, 92, 12]
        for code in codes {
            let event = try XCTUnwrap(DashKeyMessage(line: "CONTROL \(code) SHORT"))
            XCTAssertTrue(session.accept(event))
            store.receivePreview(event, id: id)
            store.forwardedButtons.changePairing(test) { $0.confirmAgain() }
            store.receivePreview(event, id: id)
            store.forwardedButtons.changePairing(test) { $0.advance(skip: false) }
        }
        XCTAssertTrue(store.savePairing(test))
        store.forwardedButtons = ForwardedButtonSession(connected: true)
        store.forwardedButtons.senderStatus(greeting)
        store.forwardedButtons.senderStatus(.status(.ready))
        let expected: [CarPlayControl] = [.select, .knobPrevious, .knobNext, .back, .home]
        XCTAssertEqual(codes.compactMap { store.receiveDisplayControl(code: $0, press: .short) }, expected)
        store.forwardedButtons.senderStatus(.controls(model: model.reportKey, layout: 8))
        store.forwardedButtons.senderStatus(.status(.ready))
        XCTAssertTrue(codes.allSatisfy { store.receiveDisplayControl(code: $0, press: .short) == nil })
    }

    @MainActor
    func testStaleOrMismatchedMonitorCannotConfirmPairing() throws {
        let store = BikeDataStore()
        let model = DashModel.g368ETC
        store.chooseModel(model)
        let id = UUID()
        store.forwardedButtons.beginPreview(id)
        let down = DashKeyMessage.key(.init(button: .down, press: .short))
        store.receivePreview(.buttons(version: 1, model: "703F"), id: id)
        store.receivePreview(.status(.ready), id: id)
        store.receivePreview(down, id: id)
        XCTAssertFalse(store.forwardedButtons.canStartPairing(for: model))
        XCTAssertNil(store.forwardedButtons.live.last)
        store.receivePreview(.buttons(version: 1, model: model.reportKey), id: id)
        store.receivePreview(.status(.ready), id: id)
        store.forwardedButtons.startPairing(for: model)
        let test = try XCTUnwrap(store.forwardedButtons.testID)
        store.receivePreview(down, id: id)
        store.forwardedButtons.changePairing(test) { $0.confirmAgain() }
        store.receivePreview(down, id: UUID())
        XCTAssertEqual(store.forwardedButtons.live.count, 1)
        store.receivePreview(.status(.waiting), id: id)
        XCTAssertNil(store.forwardedButtons.testID)
        XCTAssertFalse(store.savePairing(test))
        XCTAssertEqual(store.forwardedButtons.live, LiveButtonReading())
    }

    func testSenderRejectionsContainOnlyBoundedCategories() throws {
        var session = DashSenderSession(allowButtons: true)
        var trial = DashButtonTrial(model: .g368ETC, outcome: .running)
        func observe(_ line: String) {
            let message = DashKeyMessage(line: line)
            if let message, session.accept(message) { return }
            if let signal = session.rejectedButton(line: line, message: message) {
                trial.record(signal, at: 1)
            }
        }
        observe("KEY OK SHORT")
        observe("BUTTONS 1 368G-ETC-2026")
        observe("KEY OK SHORT")
        observe("STATUS ready")
        observe("KEY MOD SHORT")
        observe("CONTROL 9 SHORT")
        observe("RAW zz")
        observe("KEY PRIVATE_PAYLOAD SHORT")
        observe("PRIVATE_PAYLOAD")
        observe("DATA private=PRIVATE_PAYLOAD")
        XCTAssertEqual(trial.current?.issues.map(\.reason),
                       ["noGreeting", "notReady", "unsupportedButton", "wrongProtocol", "malformed", "malformed"])
        XCTAssertEqual(trial.current?.events.count, 0)
        let json = try JSONEncoder().encode(trial)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("PRIVATE_PAYLOAD"))
    }

    func testActivityRawInvalidAndDecodedStaySeparateAtCapacity() throws {
        let sender = DashButtonTrial.Sender(legacyVersion: 4, status: "ready")
        var trial = DashButtonTrial(model: .g368ETC, outcome: .running, sender: sender)
        trial.record(.appStatusAck, at: 1)
        trial.record(.otherAppMessage, at: 2)
        for i in 0..<41 {
            trial.record(.raw(UInt8(i)), at: i + 3)
            trial.record(.invalidEasyConn(.missingType), at: i + 3)
        }
        XCTAssertEqual(trial.current?.events.count, 0)
        XCTAssertEqual(trial.current?.samples.count, 32)
        XCTAssertEqual(trial.current?.sampleCount, 41)
        XCTAssertEqual(trial.current?.issues.count, 1)
        XCTAssertEqual(trial.current?.issues.first?.count, 41)
        XCTAssertEqual(trial.current?.issues.first?.firstMS, 3)
        XCTAssertEqual(trial.current?.issues.first?.lastMS, 43)
        XCTAssertEqual(trial.current?.appStatusAcks, 1)
        XCTAssertEqual(trial.current?.otherAppMessages, 1)
        trial.advance(confirmed: true, at: 50)
        trial.record(.raw(7), at: 40)
        trial.record(.easyConn(16, 8), at: 52)
        XCTAssertEqual(trial.current?.sampleCount, 0)
        XCTAssertEqual(trial.current?.issues.first?.reason, "unsupportedGesture")
        XCTAssertEqual(trial.steps[0].senderAtStart?.legacyVersion, 4)
        XCTAssertNil(trial.steps[0].senderAtEnd)
        XCTAssertFalse(trial.permitsCollection)
        XCTAssertEqual(trial.easyConnCount, 1)
    }

    func testEncodedReportDistinguishesActivityFromButtonEvidence() throws {
        var trial = DashButtonTrial(model: .g368ETC, outcome: .running)
        trial.record(.appStatusAck, at: 1)
        trial.record(.raw(16), at: 2)
        trial.record(.raw(0), at: 3)
        trial.record(.invalidEasyConn(.missingType), at: 4)
        trial.advance(confirmed: true, at: 5)
        trial.record(.easyConn(1, 0), at: 6)
        for n in 1..<trial.prompts.count { trial.advance(confirmed: true, at: 6 + n) }
        XCTAssertTrue(trial.permitsCollection)
        var report = DashDiagnostics(model: .g368ETC)
        report.buttonTrial = trial
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: report.data()) as? [String: Any])
        let recorded = try XCTUnwrap(json["buttonTrial"] as? [String: Any])
        XCTAssertEqual(recorded["evidenceVersion"] as? Int, 1)
        let steps = try XCTUnwrap(recorded["steps"] as? [[String: Any]])
        let first = try XCTUnwrap(steps.first)
        XCTAssertEqual(first["appStatusAcks"] as? Int, 1)
        XCTAssertEqual(first["sampleCount"] as? Int, 2)
        XCTAssertEqual((first["samples"] as? [[String: Int]])?.map { $0["value"] }, [16, 0])
        XCTAssertEqual((first["issues"] as? [[String: Any]])?.first?["reason"] as? String, "missingType")
        XCTAssertEqual((first["events"] as? [Any])?.count, 0)
        let second = try XCTUnwrap(steps.dropFirst().first)
        let event = try XCTUnwrap((second["events"] as? [[String: Any]])?.first)
        XCTAssertEqual(event["ms"] as? Int, 6)
        XCTAssertEqual(event["type"] as? Int, 0)
    }

    @MainActor
    func testSilentLocalSetupNeverStartsReportOrSavesGuesses() throws {
        let store = BikeDataStore.shared
        let previous = store.forwardedButtons
        defer { store.forwardedButtons = previous }
        for model in DashModel.all where model.canPairButtons {
            store.forwardedButtons = ForwardedButtonSession(connected: true)
            store.forwardedButtons.beginPreview(UUID())
            store.forwardedButtons.startPairing(for: model)
            let id = try XCTUnwrap(store.forwardedButtons.testID)
            for prompt in try XCTUnwrap(store.forwardedButtons.pairing?.prompts) {
                store.forwardedButtons.changePairing(id) { $0.choose(prompt) }
                store.observeButton(.appStatusAck)
                store.observeButton(.otherAppMessage)
                store.observeButton(.invalidEasyConn(.missingCode))
                store.observeButton(.raw(16))
                store.forwardedButtons.changePairing(id) { $0.reviewBindings() }
                XCTAssertEqual(store.forwardedButtons.pairing?.current, prompt)
                XCTAssertEqual(store.forwardedButtons.pairing?.stage, .listening)
                XCTAssertNil(store.forwardedButtons.pairing?.result)
                XCTAssertNil(store.forwardedButtons.surveySignal)
                XCTAssertFalse(store.savePairing(id))
            }
            let survey = DashSurvey(model: model)
            survey.begin()
            XCTAssertNil(survey.trial)
            XCTAssertEqual(store.forwardedButtons.testID, id)
            store.forwardedButtons.finish()
        }
    }

    @MainActor
    func testPartialDirectionSetupPreviewsLocallyAndReloadsOnlyForThisBike() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bike = BikeDataStore(defaults: defaults)
        bike.selectVehicle("bike-one")
        bike.chooseModel(.g368ETC)
        bike.forwardedButtons = ForwardedButtonSession(connected: true)
        bike.forwardedButtons.startPairing(for: .g368ETC)
        let id = try XCTUnwrap(bike.forwardedButtons.testID)
        let left = try XCTUnwrap(ForwardedButton(code: 5107, type: 2))
        let right = try XCTUnwrap(ForwardedButton(code: 5108, type: 2))
        let unknown = try XCTUnwrap(ForwardedButton(code: 5109, type: 2))
        XCTAssertNil(bike.receiveForwardedButton(unknown))
        bike.forwardedButtons.changePairing(id) { $0.confirmAgain(); $0.choose(.left) }
        XCTAssertEqual(bike.forwardedButtons.pairing?.stage, .listening)
        XCTAssertNil(bike.forwardedButtons.pairing?.source)
        for (prompt, key) in [(DashButtonTrial.Prompt.left, left), (.right, right)] {
            bike.forwardedButtons.changePairing(id) { $0.choose(prompt) }
            XCTAssertNil(bike.receiveForwardedButton(key))
            bike.forwardedButtons.changePairing(id) { $0.confirmAgain() }
            XCTAssertNil(bike.receiveForwardedButton(key))
            bike.forwardedButtons.changePairing(id) { $0.advance(skip: false) }
        }
        bike.forwardedButtons.changePairing(id) { draft in
            draft.choose(.left)
            XCTAssertEqual(draft.remaining, [.ok, .up, .down])
            draft.reviewBindings()
        }
        XCTAssertNil(bike.pairedButtons)
        XCTAssertNil(bike.receiveForwardedButton(left, allowsControl: false))
        XCTAssertNil(bike.forwardedButtons.pairing?.previewInput)
        XCTAssertNil(bike.receiveForwardedButton(left))
        XCTAssertEqual(bike.forwardedButtons.pairing?.previewBinding?.action, .back)
        bike.forwardedButtons.changePairing(id) { $0.setAction(.previousTrack, at: 0) }
        XCTAssertEqual(bike.forwardedButtons.pairing?.previewBinding?.action, .previousTrack)
        XCTAssertNil(bike.receiveForwardedButton(unknown))
        XCTAssertNil(bike.forwardedButtons.pairing?.previewBinding)
        XCTAssertNil(bike.receiveForwardedButton(right))
        XCTAssertEqual(bike.forwardedButtons.pairing?.previewBinding?.prompt, .right)
        XCTAssertTrue(bike.savePairing(id))
        XCTAssertEqual(bike.pairedButtons?.bindings.count, 2)
        let reopened = BikeDataStore(defaults: defaults)
        reopened.selectVehicle("bike-two")
        XCTAssertNil(reopened.pairedButtons)
        reopened.selectVehicle("bike-one")
        reopened.forwardedButtons = ForwardedButtonSession(connected: true)
        XCTAssertEqual(reopened.receiveForwardedButton(left), .previous)
        XCTAssertEqual(reopened.receiveForwardedButton(right), .home)
        XCTAssertNil(reopened.receiveForwardedButton(unknown))
        reopened.forwardedButtons.startPairing(for: .g368ETC)
        reopened.forwardedButtons.finish()
        XCTAssertEqual(reopened.receiveForwardedButton(left), .previous)
    }

    @MainActor
    func testConsentDoesNotTransferBetweenTrials() throws {
        let store = BikeDataStore.shared
        let old = store.forwardedButtons
        defer { store.forwardedButtons = old }
        store.forwardedButtons = ForwardedButtonSession(connected: true)
        store.forwardedButtons.beginPreview(UUID())
        store.observeButton(.easyConn(16, 2))
        store.forwardedButtons.clearSource()
        XCTAssertEqual(store.forwardedButtons.live.count, 1)
        let survey = DashSurvey(model: .g368ETC)
        defer { survey.cancel() }
        survey.begin()
        let stale = try XCTUnwrap(store.forwardedButtons.surveySignal)
        survey.endTrial(.interrupted)
        survey.begin()
        stale(.easyConn(16, 2))
        store.observeButton(.invalidEasyConn(.missingCode))
        store.observeButton(.raw(0x10))
        XCTAssertEqual(survey.trial?.current?.events.count, 0)
        XCTAssertEqual(survey.trial?.current?.sampleCount, 1)
        XCTAssertEqual(survey.trial?.current?.issues.first?.reason, "missingCode")
        XCTAssertEqual(store.forwardedButtons.live, LiveButtonReading())
        survey.cancelByRider()
        XCTAssertNil(survey.trial)
        XCTAssertNil(store.forwardedButtons.surveySignal)
    }
}
