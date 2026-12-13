import XCTest
@testable import SmartAuto

/// Handlebar keys the dash forwards over EasyConn (0x10350) drive CarPlay's knob.
final class DashButtonTests: XCTestCase {
    func testGuidedV2TrialRetainsConfirmedSilentAndSkippedSteps() throws {
        var trial = DashButtonTrial(model: .g368ETC, outcome: .running)
        XCTAssertEqual(trial.prompts, [.ok, .up, .down, .left, .right])
        trial.record(.easyConn(4359, 2), at: 70)
        trial.record(.sender(.init(button: .ok, press: .short)), at: 82)
        trial.advance(confirmed: true, at: 1200)
        trial.advance(confirmed: true, at: 2100)
        trial.advance(confirmed: false, at: 2900)
        trial.finish(.disconnected, at: 3000)
        trial.record(.easyConn(4359, 2), at: 3010)
        XCTAssertNil(trial.current)
        XCTAssertEqual(trial.easyConnCount, 1)
        XCTAssertEqual(trial.steps.count, 4)
        XCTAssertEqual(trial.steps[0].events.map(\.source), ["easyConn", "sender"])
        XCTAssertEqual(trial.steps[1].confirmed, true)
        XCTAssertTrue(trial.steps[1].events.isEmpty)
        XCTAssertEqual(trial.steps[2].confirmed, false)
        XCTAssertNil(trial.steps[3].confirmed)
        var report = DashDiagnostics(model: .g368ETC)
        report.buttonTrial = trial
        report.failure = "noAddress"
        report.failedStep = "connect"
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: report.data()) as? [String: Any])
        let test = try XCTUnwrap(body["buttonTrial"] as? [String: Any])
        XCTAssertEqual(test["outcome"] as? String, "disconnected")
        XCTAssertEqual(test["durationMS"] as? Int, 3000)
        XCTAssertEqual((test["steps"] as? [[String: Any]])?.count, 4)
    }

    func testSurveyCapturesOnlyBoundedSignalsDuringExplicitTest() throws {
        let v1 = try XCTUnwrap(DashModel.all.first { $0.id == "368G" })
        var trial = DashButtonTrial(model: v1, outcome: .running)
        XCTAssertEqual(trial.prompts, [.mod, .set])
        var session = ForwardedButtonSession(connected: true)
        XCTAssertNil(session.surveySignal)
        session.begin { trial.record($0, at: 50) }
        session.surveySignal?(.easyConn(-1, 2))
        for _ in 0..<40 { session.surveySignal?(.easyConn(4208, 2)) }
        session.finish()
        XCTAssertNil(session.surveySignal)
        XCTAssertEqual(trial.current?.events.count, 32)
        XCTAssertEqual(trial.current?.dropped, 8)
        trial.advance(confirmed: true, at: 1000)
        trial.advance(confirmed: true, at: 2000)
        XCTAssertEqual(trial.outcome, .completed)
        XCTAssertNil(trial.current)
        XCTAssertTrue(DashButtonTrial(model: v1, outcome: .unavailable).steps.isEmpty)
    }

    func testParsesTheOfficialAppsButtonBody() throws {
        let key = try XCTUnwrap(DashSession.parseButtonEvent(Data(#"{"code":4359,"type":2}"#.utf8)))
        XCTAssertEqual(key.code, 4359)
        XCTAssertEqual(key.type, 2)
        XCTAssertNil(DashSession.parseButtonEvent(Data("not json".utf8)))
        XCTAssertNil(DashSession.parseButtonEvent(Data(#"{"type":2}"#.utf8)))
    }

    func testModStepsAndSetSelects() {
        XCTAssertEqual(CarPlayControl(dashKey: 4208, press: 2), .knobNext)   // MODE
        XCTAssertEqual(CarPlayControl(dashKey: 4356, press: 2), .knobNext)   // focus right
        XCTAssertEqual(CarPlayControl(dashKey: 4355, press: 2), .knobPrevious)
        XCTAssertEqual(CarPlayControl(dashKey: 4359, press: 2), .select)     // SET
    }

    func testLongPressGoesBackOrHome() {
        XCTAssertEqual(CarPlayControl(dashKey: 4208, press: 4), .back)
        XCTAssertEqual(CarPlayControl(dashKey: 4359, press: 4), .home)
    }

    func testDoubleClicksAndUnknownKeysDoNothing() {
        XCTAssertNil(CarPlayControl(dashKey: 4359, press: 3))
        XCTAssertNil(CarPlayControl(dashKey: 4192, press: 2))
        XCTAssertNil(CarPlayControl(dashKey: 4359, press: 0))
    }

    @MainActor
    func testListeningSuppressesActionsAndLearnsOnlyObservedGestures() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = BikeDataStore(defaults: defaults)
        store.selectVehicle("bike-a")
        let enter = try XCTUnwrap(ForwardedButton(code: 4359, type: 2))
        let unknown = try XCTUnwrap(ForwardedButton(code: 4192, type: 2))
        let held = try XCTUnwrap(ForwardedButton(code: 4192, type: 4))
        XCTAssertNil(ForwardedButton(code: 4359, type: 0))
        XCTAssertNil(ForwardedButton(code: -1, type: 2))
        store.forwardedButtons.begin()
        XCTAssertNil(store.forwardedButtons.testID)
        XCTAssertNil(store.receiveForwardedButton(enter))

        store.forwardedButtons = ForwardedButtonSession(connected: true)
        XCTAssertEqual(store.receiveForwardedButton(enter), .select)
        XCTAssertNil(store.receiveForwardedButton(unknown))
        store.forwardedButtons.begin()
        XCTAssertNil(store.receiveForwardedButton(unknown))
        XCTAssertNil(store.receiveForwardedButton(enter))
        XCTAssertNil(store.receiveForwardedButton(unknown))
        XCTAssertEqual(store.forwardedButtons.buttons, [unknown, enter])
        XCTAssertEqual(store.forwardedButtons.presses, 3)
        store.forwardedButtons.finish()
        store.setAction(.back, for: unknown)
        store.setAction(.none, for: enter)
        XCTAssertEqual(store.receiveForwardedButton(unknown), .back)
        XCTAssertNil(store.receiveForwardedButton(held))
        XCTAssertNil(store.receiveForwardedButton(enter))
        XCTAssertFalse(store.profile.installed)

        store.selectVehicle("bike-b")
        XCTAssertFalse(store.forwardedButtons.connected)
        XCTAssertTrue(store.forwardedButtons.buttons.isEmpty)
        XCTAssertEqual(store.action(for: unknown), .none)
        XCTAssertEqual(store.action(for: enter), .select)
        store.selectVehicle("bike-a")
        XCTAssertEqual(store.action(for: unknown), .back)
        store.resetForwardedActions()
        XCTAssertEqual(store.action(for: unknown), .none)
        XCTAssertEqual(store.action(for: enter), .select)
    }

    func testExistingControlsRemainTheDefaultAcrossDashVersions() throws {
        for code in [4208, 4353, 4354, 4355, 4356, 4357, 4358, 4359, 4224, 4610, 4609, 4167, 4161, 4162, 4144, 4192] {
            for type in 2...4 {
                let button = try XCTUnwrap(ForwardedButton(code: code, type: type))
                XCTAssertEqual(button.defaultAction.control, CarPlayControl(dashKey: code, press: type))
            }
        }
    }
}
