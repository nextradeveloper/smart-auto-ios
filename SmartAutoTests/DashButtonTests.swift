import XCTest
@testable import SmartAuto

/// Handlebar keys the dash forwards over EasyConn (0x10350) drive CarPlay's knob.
final class DashButtonTests: XCTestCase {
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
