import XCTest
@testable import SmartAuto

final class CarPlayLinkRecoveryTests: XCTestCase {
    private var recovery = CarPlayLinkRecovery()

    private func linked(at time: TimeInterval, keyFrames: Int = 1, connected: Bool = true,
                        address: String? = "192.168.3.20") -> CarPlayLinkRecovery.Action {
        recovery.linked(hasEventChannel: connected, receiverAddress: "192.168.3.20",
                        wifiAddress: { address }, keyFrames: keyFrames, now: time)
    }

    func testFirstLinkDoesNotInterruptReceiverStartup() {
        XCTAssertFalse(recovery.linkLost())
        XCTAssertEqual(linked(at: 0, keyFrames: 0, connected: false), .none)
        XCTAssertEqual(linked(at: 10, keyFrames: 0, connected: false), .none)
    }

    func testPowerCycleWithNoCarPlaySessionRestartsOnlyOncePerLink() {
        XCTAssertEqual(linked(at: 0), .none)
        XCTAssertTrue(recovery.linkLost())
        XCTAssertFalse(recovery.linkLost())
        XCTAssertEqual(linked(at: 481, connected: false), .restartReceiver(address: "192.168.3.20"))
        XCTAssertEqual(linked(at: 482, connected: false), .none)
        XCTAssertEqual(linked(at: 490), .none)
        XCTAssertTrue(recovery.linkLost())
        XCTAssertEqual(linked(at: 940, connected: false), .restartReceiver(address: "192.168.3.20"))
    }

    func testWaitsForWiFiAndRestartsWithNewAddress() {
        XCTAssertEqual(linked(at: 0), .none)
        XCTAssertTrue(recovery.linkLost())
        XCTAssertEqual(linked(at: 10, address: nil), .none)
        XCTAssertEqual(linked(at: 11, address: "192.168.3.21"), .restartReceiver(address: "192.168.3.21"))
    }

    func testShortDropRecoversFromFreshPhoneKeyFrameEvenOnAStillScreen() {
        XCTAssertEqual(linked(at: 0), .none)
        XCTAssertTrue(recovery.linkLost())
        XCTAssertEqual(linked(at: 4), .requestKeyFrame)
        XCTAssertEqual(linked(at: 5, keyFrames: 2), .none)
        XCTAssertEqual(linked(at: 120, keyFrames: 2), .none)
    }

    func testUnresponsiveSessionRestartsOnceAfterTimeout() {
        XCTAssertEqual(linked(at: 0), .none)
        XCTAssertTrue(recovery.linkLost())
        // A keyframe sent while the dash was down predates the refresh request.
        XCTAssertEqual(linked(at: 10, keyFrames: 7), .requestKeyFrame)
        XCTAssertEqual(linked(at: 12, keyFrames: 7), .none)
        XCTAssertEqual(linked(at: 13, keyFrames: 7), .restartReceiver(address: "192.168.3.20"))
        XCTAssertEqual(linked(at: 14, keyFrames: 7), .none)
    }

    func testAnotherDisconnectCancelsPendingTimeout() {
        XCTAssertEqual(linked(at: 0), .none)
        XCTAssertTrue(recovery.linkLost())
        XCTAssertEqual(linked(at: 3), .requestKeyFrame)
        XCTAssertTrue(recovery.linkLost())
        XCTAssertEqual(linked(at: 10), .requestKeyFrame)
        XCTAssertEqual(linked(at: 14, keyFrames: 2), .none)
    }
}
