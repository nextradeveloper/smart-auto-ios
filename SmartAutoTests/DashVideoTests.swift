import XCTest
@testable import SmartAuto

/// Video on the dash plays only while the bike stands still.
final class DashVideoTests: XCTestCase {
    private func kmh(_ value: Double) -> Double { value / 3.6 }

    func testVideoStopsFromTenKilometresAnHour() {
        XCTAssertFalse(StandstillRule.moving(after: kmh(9), accuracy: 10, wasMoving: false))
        XCTAssertTrue(StandstillRule.moving(after: kmh(10), accuracy: 10, wasMoving: false))
        XCTAssertTrue(StandstillRule.moving(after: kmh(60), accuracy: 10, wasMoving: false))
    }

    func testSlowRollingKeepsTheCoverUntilStopped() {
        XCTAssertTrue(StandstillRule.moving(after: kmh(5), accuracy: 10, wasMoving: true))
        XCTAssertFalse(StandstillRule.moving(after: kmh(2), accuracy: 10, wasMoving: true))
        XCTAssertFalse(StandstillRule.moving(after: 0, accuracy: 10, wasMoving: true))
    }

    func testUnknownOrPoorFixesChangeNothing() {
        XCTAssertTrue(StandstillRule.moving(after: -1, accuracy: 10, wasMoving: true))
        XCTAssertTrue(StandstillRule.moving(after: 0, accuracy: 200, wasMoving: true))
        XCTAssertFalse(StandstillRule.moving(after: kmh(40), accuracy: -1, wasMoving: false))
    }
}
