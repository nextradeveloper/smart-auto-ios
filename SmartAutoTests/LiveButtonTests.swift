import XCTest
@testable import SmartAuto

final class LiveButtonTests: XCTestCase {
    func testEasyConnDecoderDistinguishesInvalidInputFromUnknownKeys() {
        let cases: [(String, EasyConnButtonPacket.Failure)] = [
            ("", .empty), ("{", .invalidJSON), ("[]", .notObject),
            (#"{"type":2}"#, .missingCode), (#"{"code":16}"#, .missingType),
            (#"{"code":false,"type":2}"#, .invalidCode),
            (#"{"code":1.5,"type":2}"#, .invalidCode),
            (#"{"code":16,"type":"2"}"#, .invalidType),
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
        XCTAssertEqual(EasyConnButtonPacket(Data(#"{"code":16,"type":9}"#.utf8)), .key(code: 16, type: 9))
        XCTAssertNil(ForwardedButton(code: 16, type: 9))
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
    func testContinueFromFirstPressNeedsConsentAndDoesNotRepeatOrUploadIt() throws {
        let store = BikeDataStore.shared
        let original = store.forwardedButtons
        defer { store.forwardedButtons = original }
        for model in DashModel.all where model.canPairButtons {
            store.forwardedButtons = ForwardedButtonSession(connected: true)
            store.forwardedButtons.beginPreview(UUID())
            store.forwardedButtons.startPairing(for: model)
            let id = try XCTUnwrap(store.forwardedButtons.testID)
            store.observeButton(.raw(16))
            store.observeButton(.raw(0))
            store.observeButton(.appStatusAck)
            store.observeButton(.invalidEasyConn(.missingType))
            let survey = DashSurvey(model: model)
            defer { survey.cancel() }
            survey.begin()
            XCTAssertNil(survey.trial)
            survey.begin(continuing: UUID())
            XCTAssertNil(survey.trial)
            XCTAssertEqual(store.forwardedButtons.testID, id)
            survey.begin(continuing: id)
            let trial = try XCTUnwrap(survey.trial)
            XCTAssertEqual(survey.phase, .testing)
            XCTAssertNotEqual(store.forwardedButtons.testID, id)
            XCTAssertNil(store.forwardedButtons.pairing)
            XCTAssertEqual(trial.steps.count, 2)
            XCTAssertEqual(trial.current?.prompt, trial.prompts.dropFirst().first)
            XCTAssertEqual(trial.steps.first?.confirmed, true)
            XCTAssertEqual(trial.steps.first?.samples.map(\.value), [16, 0])
            XCTAssertEqual(trial.steps.first?.issues.first?.reason, "missingType")
            XCTAssertEqual(trial.steps.first?.appStatusAcks, 1)
            XCTAssertFalse(trial.permitsCollection)
            survey.start()
            XCTAssertFalse(survey.committing)
            store.observeButton(.easyConn(1, 2))
            XCTAssertEqual(survey.trial?.current?.events.count, 1)
            XCTAssertEqual(survey.trial?.steps.first?.events.count, 0)
            survey.cancelByRider()
            XCTAssertNil(survey.trial)
            XCTAssertNil(store.forwardedButtons.testID)
        }
    }

    func testFirstPressCannotTransferAfterAKeyArrivesOrSessionChanges() throws {
        let model = DashModel.g368ETC
        let other = try XCTUnwrap(DashModel.all.first { $0.id == "368D" })
        for reason in ["model", "pressed", "closed", "skipped", "ended"] {
            var session = ForwardedButtonSession(connected: true)
            let preview = UUID()
            session.beginPreview(preview)
            session.startPairing(for: model)
            let id = try XCTUnwrap(session.testID)
            switch reason {
            case "pressed": session.captureSender(.init(button: .ok, press: .short))
            case "closed": session.endPreview(preview); session.beginPreview(UUID())
            case "skipped": session.changePairing(id) { $0.advance(skip: true) }
            case "ended": session.finish()
            default: break
            }
            XCTAssertNil(session.continueTrial(id, model: reason == "model" ? other : model))
        }
        var wifi = ForwardedButtonSession()
        wifi.beginPreview(UUID())
        wifi.senderStatus(.controls(model: model.reportKey, layout: 1))
        wifi.senderStatus(.status(.ready))
        wifi.startPairing(for: model)
        let id = try XCTUnwrap(wifi.testID)
        XCTAssertFalse(wifi.canContinueTrial)
        XCTAssertNil(wifi.continueTrial(id, model: model))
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
