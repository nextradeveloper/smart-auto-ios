import XCTest
@testable import SmartAuto

final class CarPlayMenuPositionTests: XCTestCase {
    func testMenuEdgeAndDriverSideInDisplayInfo() throws {
        for right in [false, true] {
            for bottom in [false, true] {
                var config = ReceiverConfiguration(address: "127.0.0.1", ssid: "Test",
                                                   password: "", deviceID: "02:00:00:00:00:01")
                config.rightHandDrive = right
                config.bottomStatusBar = bottom
                let info = CarPlayInfo.build(config)
                let displays = try XCTUnwrap(info["displays"] as? [[String: Any]])
                let areas = try XCTUnwrap(displays.first?["viewAreas"] as? [[String: Any]])
                XCTAssertEqual(areas.first?["viewAreaStatusBarEdge"] as? Int, bottom ? 1 : 2)
                XCTAssertEqual(info["rightHandDrive"] as? Bool, right)
            }
        }
    }
}
