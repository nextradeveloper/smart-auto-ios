import XCTest
@testable import SmartAuto

/// Finding the dash again: quick at first, then backing off while the bike stays off.
final class DashReconnectTests: XCTestCase {
    func testRetriesQuicklyThenBacksOff() {
        XCTAssertEqual(DashSession.retryDelay(afterMisses: 1), 1)
        XCTAssertEqual(DashSession.retryDelay(afterMisses: 2), 1)
        XCTAssertEqual(DashSession.retryDelay(afterMisses: 3), 2)
        XCTAssertEqual(DashSession.retryDelay(afterMisses: 4), 2)
        XCTAssertEqual(DashSession.retryDelay(afterMisses: 5), 4)
        XCTAssertEqual(DashSession.retryDelay(afterMisses: 50), 4)
    }
}
