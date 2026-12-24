import XCTest
@testable import SmartAuto

/// Handlebar keys the dash forwards over EasyConn (0x10350).
final class DashButtonTests: XCTestCase {
    func testParsesTheOfficialAppsButtonBody() throws {
        let key = try XCTUnwrap(DashSession.parseButtonEvent(Data(#"{"code":4359,"type":2}"#.utf8)))
        XCTAssertEqual(key.code, 4359)
        XCTAssertEqual(key.type, 2)
        XCTAssertNil(DashSession.parseButtonEvent(Data("not json".utf8)))
        XCTAssertNil(DashSession.parseButtonEvent(Data(#"{"type":2}"#.utf8)))
    }
}
