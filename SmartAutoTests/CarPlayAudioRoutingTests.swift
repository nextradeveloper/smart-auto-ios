import XCTest
@testable import SmartAuto

final class CarPlayAudioRoutingTests: XCTestCase {
    func testDefaultReceiverRequestsDisplayOnlyAndLeavesAudioOnThePhone() throws {
        let config = ReceiverConfiguration(address: "127.0.0.1", ssid: "Test",
                                           password: "", deviceID: "02:00:00:00:00:01")
        XCTAssertFalse(config.audioEnabled)

        let info = CarPlayInfo.build(config)
        let features = try XCTUnwrap(info["features"] as? NSNumber)
        XCTAssertEqual(features.uint64Value, CarPlayInfo.features(audio: false))
        XCTAssertNotEqual(features.uint64Value, CarPlayInfo.features(audio: true))
        XCTAssertNil(info["audioFormats"])
        XCTAssertNil(info["audioLatencies"])

        let modes = try XCTUnwrap(info["modes"] as? [String: Any])
        let resources = try XCTUnwrap(modes["resources"] as? [[String: Any]])
        XCTAssertEqual(resources.compactMap { $0["resourceID"] as? Int }, [1])
        let displays = try XCTUnwrap(info["displays"] as? [[String: Any]])
        XCTAssertFalse(displays.isEmpty)
    }
}
