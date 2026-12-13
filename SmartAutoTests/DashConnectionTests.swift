import Network
import XCTest
@testable import SmartAuto

final class DashConnectionTests: XCTestCase {
    func testWiFiCanRecoverAfterDHCP() throws {
        let attempt = DashConnectionWait()
        attempt.update(.waiting(.posix(.ENETDOWN)))
        attempt.update(.preparing)
        attempt.update(.waiting(.posix(.ENETUNREACH)))
        attempt.update(.ready)
        try attempt.wait(seconds: 0)
    }

    func testFirstTerminalStateWins() {
        let attempt = DashConnectionWait()
        attempt.update(.waiting(.posix(.ENETDOWN)))
        attempt.update(.failed(.posix(.ECONNREFUSED)))
        attempt.update(.cancelled)
        attempt.update(.ready)
        XCTAssertThrowsError(try attempt.wait(seconds: 0)) { error in
            XCTAssertEqual((error as? ClusterShell.Failure)?.diagnostic,
                           "network posix=\(POSIXErrorCode.ECONNREFUSED.rawValue)")
            XCTAssertTrue(error.localizedDescription.contains("ปฏิเสธ"))
        }
    }

    func testDeadlineKeepsLastReasonAndDoesNotLogCommands() {
        let attempt = DashConnectionWait()
        attempt.update(.waiting(.posix(.ENETDOWN)))
        attempt.update(.waiting(.posix(.EACCES)))
        XCTAssertThrowsError(try attempt.wait(seconds: 0)) { error in
            XCTAssertEqual((error as? ClusterShell.Failure)?.diagnostic,
                           "connect_timeout posix=\(POSIXErrorCode.EACCES.rawValue)")
            XCTAssertTrue(error.localizedDescription.contains("Local Network"))
        }
        XCTAssertThrowsError(try DashConnectionWait().wait(seconds: 0)) { error in
            XCTAssertEqual((error as? ClusterShell.Failure)?.diagnostic, "connect_timeout no_state")
        }
        XCTAssertEqual(ClusterShell.Failure.timeout("private command").diagnostic, "response_timeout")
        XCTAssertEqual(ClusterShell.Failure.uploadFailed("private path").diagnostic, "transfer_failed")
    }

    func testWiFiChecksExactBikeAndWaitsForAnAddress() {
        let plan = DashSetupWiFi.action
        XCTAssertEqual(plan("ZT_TEST", nil, true), .connected)
        XCTAssertEqual(plan("ZT_TEST", "ZT_TEST", false), .waitForAddress)
        XCTAssertEqual(plan("CUSTOM", "CUSTOM", true), .connected)
        XCTAssertEqual(plan("ZT_OTHER", "ZT_TEST", true), .otherBike)
        XCTAssertEqual(plan("Home", "ZT_TEST", true), .joinSaved)
        XCTAssertEqual(plan(nil, "ZT_TEST", false), .joinSaved)
        XCTAssertEqual(plan(nil, nil, false), .chooseNetwork)
        XCTAssertEqual(plan("Home", nil, true), .verifyGateway)
        XCTAssertEqual(plan(nil, "ZT_TEST", true), .verifyGateway)
    }
}
