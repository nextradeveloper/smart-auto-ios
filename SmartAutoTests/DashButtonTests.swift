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
}
