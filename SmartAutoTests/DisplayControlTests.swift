import XCTest
@testable import SmartAuto

final class DisplayControlTests: XCTestCase {
    func testControlsRequireMatchingProtocolReadyAndProfile() throws {
        let header = try XCTUnwrap(DashKeyMessage(line: "CONTROLS 1 368D 7"))
        let press = try XCTUnwrap(DashKeyMessage(line: "CONTROL 92 SHORT"))
        var installer = DashSenderSession()
        XCTAssertFalse(installer.accept(header))
        XCTAssertFalse(installer.accept(.status(.ready)))
        XCTAssertFalse(installer.accept(press))
        var session = DashSenderSession(allowButtons: true)
        XCTAssertFalse(session.accept(press))
        XCTAssertTrue(session.accept(header))
        XCTAssertNil(session.version)
        XCTAssertFalse(session.accept(press))
        XCTAssertTrue(session.accept(.status(.ready)))
        XCTAssertTrue(session.accept(press))
        XCTAssertFalse(session.accept(.key(.init(button: .mod, press: .short))))
        XCTAssertFalse(session.accept(.data(["field": "10"])))
        XCTAssertFalse(session.accept(.raw(42)))
        XCTAssertFalse(session.accept(.mode(0)))
        XCTAssertTrue(session.accept(.status(.waiting)))
        XCTAssertFalse(session.accept(press))
        for line in ["CONTROLS 1 368G 7", "CONTROLS 2 368D 1", "CONTROLS 1 368K 0",
                     "CONTROLS 1 368K -1", "CONTROLS 1 368D 65536", "CONTROLS 1 368D", "CONTROLS"] {
            XCTAssertTrue(session.accept(header))
            XCTAssertTrue(session.accept(.status(.ready)))
            XCTAssertFalse(session.accept(try XCTUnwrap(DashKeyMessage(line: line))))
            XCTAssertFalse(session.accept(press))
            XCTAssertNil(session.controlLayout)
        }
        for line in ["CONTROL 0 SHORT", "CONTROL 65536 SHORT", "CONTROL +1 SHORT", "CONTROL 1 DOWN"] {
            XCTAssertNil(DashKeyMessage(line: line))
        }
        XCTAssertTrue(session.accept(.buttons(version: 1, model: "368K")))
        XCTAssertTrue(session.accept(.status(.ready)))
        XCTAssertFalse(session.accept(press))
        XCTAssertTrue(session.accept(.hello(version: 4)))
        XCTAssertTrue(session.accept(.status(.ready)))
        XCTAssertFalse(session.accept(press))
    }

    @MainActor
    func testLearnedControlsAreLocalToBikeAndLayout() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let bike = BikeDataStore(defaults: defaults)
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368D" })
        let mirror = try XCTUnwrap(ForwardedButton(code: 4359, type: 2))
        func attach(_ id: String, layout: UInt16 = 7) {
            bike.selectVehicle(id)
            bike.chooseModel(model)
            bike.forwardedButtons = ForwardedButtonSession(connected: true)
            bike.forwardedButtons.senderStatus(.controls(model: model.reportKey, layout: layout))
            bike.forwardedButtons.senderStatus(.status(.ready))
        }
        attach("A")
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        XCTAssertEqual(bike.receiveForwardedButton(mirror), mirror.defaultAction.control)
        bike.forwardedButtons.startPairing(for: model)
        let id = try XCTUnwrap(bike.forwardedButtons.testID)
        bike.forwardedButtons.beginPreview(UUID())
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short, allowsControl: false))
        XCTAssertEqual(bike.forwardedButtons.live.last, .control(31, .short))
        XCTAssertEqual(bike.forwardedButtons.pairing?.stage, .listening)
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .long))
        XCTAssertEqual(bike.forwardedButtons.pairing?.stage, .listening)
        for code: UInt16 in [31, 92] {
            XCTAssertNil(bike.receiveDisplayControl(code: code, press: .short))
            XCTAssertNil(bike.receiveDisplayControl(code: code, press: .short))
            bike.forwardedButtons.changePairing(id) { $0.advance(skip: false) }
            XCTAssertFalse(bike.savePairing(id))
            bike.forwardedButtons.changePairing(id) { $0.confirmAgain() }
            XCTAssertNil(bike.receiveForwardedButton(mirror))
            XCTAssertNil(bike.receiveDisplayControl(code: code, press: .short))
            bike.forwardedButtons.changePairing(id) { $0.advance(skip: false) }
        }
        bike.forwardedButtons.changePairing(id) { $0.setAction(.playPause, at: 0) }
        XCTAssertTrue(bike.savePairing(id))
        XCTAssertNil(bike.profile.pairedButtons)
        XCTAssertFalse(bike.profile.installed)
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short, allowsControl: false))
        XCTAssertEqual(bike.receiveDisplayControl(code: 31, press: .short), .playPause)
        XCTAssertEqual(bike.receiveDisplayControl(code: 92, press: .short), .select)
        XCTAssertNil(bike.receiveDisplayControl(code: 92, press: .long))
        XCTAssertNil(bike.receiveForwardedButton(mirror))
        bike.setPairedAction(.back, for: .mod)
        attach("B")
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        attach("A", layout: 8)
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        attach("A")
        XCTAssertEqual(bike.receiveDisplayControl(code: 31, press: .short), .back)
        bike.forwardedButtons.startPairing(for: model)
        let cancelled = try XCTUnwrap(bike.forwardedButtons.testID)
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        bike.forwardedButtons.senderStatus(.status(.waiting))
        XCTAssertFalse(bike.savePairing(cancelled))
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        bike.forwardedButtons.senderStatus(.status(.ready))
        XCTAssertEqual(bike.receiveDisplayControl(code: 31, press: .short), .back)
        bike.forwardedButtons.senderStatus(.controls(model: "368K", layout: 7))
        bike.forwardedButtons.senderStatus(.status(.ready))
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        bike.resetPairing()
        attach("B")
        attach("A")
        XCTAssertNil(bike.pairedButtons)
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
    }

    @MainActor
    func testControlGreetingNeverEnablesBikeData() {
        let bike = BikeDataStore()
        let feed = BikeDataFeed(store: bike)
        feed.receive(.hello(version: 4))
        feed.receive(.controls(model: "368D", layout: 7))
        feed.receive(.status(.ready))
        feed.receive(.data(["odo": "12340"]))
        XCTAssertNil(feed.version)
        XCTAssertFalse(bike.profile.installed)
        XCTAssertNil(bike.reading)
        XCTAssertFalse(bike.isLive())
    }

    func testInterruptedLearningCannotCombineTwoSessions() throws {
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368K" })
        for change: DashKeyMessage in [.status(.waiting), .status(.unsupported), .controls(model: "368K", layout: 8),
                                       .buttons(version: 1, model: "368K"), .hello(version: 4)] {
            var input = ForwardedButtonSession(connected: true)
            input.senderStatus(.controls(model: "368K", layout: 7))
            input.senderStatus(.status(.ready))
            input.startPairing(for: model)
            let id = try XCTUnwrap(input.testID)
            input.captureControl(code: 31)
            input.changePairing(id) { $0.confirmAgain() }
            input.captureSender(.init(button: .mod, press: .short))
            input.captureControl(code: 31)
            input.changePairing(id) { $0.advance(skip: false) }
            input.captureControl(code: 31)
            XCTAssertEqual(input.pairing?.stage, .duplicate)
            input.senderStatus(change)
            XCTAssertNil(input.testID)
            XCTAssertNil(input.pairing)
        }
    }

    @MainActor
    func testSurveyCanObserveWithoutLearningOrFiring() throws {
        let bike = BikeDataStore()
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368K" })
        var report = DashButtonTrial(model: model, outcome: .running)
        bike.forwardedButtons = ForwardedButtonSession(connected: true)
        bike.forwardedButtons.senderStatus(.controls(model: "368K", layout: 9))
        bike.forwardedButtons.begin(model: model) { report.record($0, at: 100) }
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        XCTAssertTrue(report.current?.events.isEmpty == true)
        bike.forwardedButtons.senderStatus(.status(.ready))
        XCTAssertNil(bike.receiveDisplayControl(code: 31, press: .short))
        XCTAssertEqual(report.current?.events.first?.source, "control")
        XCTAssertEqual(report.current?.events.first?.code, 31)
        XCTAssertFalse(report.permitsCollection)
        XCTAssertNil(bike.pairedButtons)
        XCTAssertFalse(bike.profile.installed)
    }
}
