import Network
import XCTest
@testable import SmartAuto

final class DashConnectionTests: XCTestCase {
    func testSetupFailuresKeepTheirWiFiReasonInsteadOfAnOpaqueZero() {
        for failure in [DashSetupWiFi.Failure.joinDenied, .invalidCredentials, .joinTimedOut,
                        .networkNameUnavailable, .noAddress, .savedCredentialsUnavailable] {
            XCTAssertEqual(DashDiagnostics.reason(failure), failure.rawValue)
            XCTAssertNotNil(failure.errorDescription)
        }
        XCTAssertEqual(DashDiagnostics.reason(DashWiFi.SetupJoinError(code: 0)), "hotspot_code=0")
    }

    func testEasyConnAndCollectionCanHaveDifferentResults() throws {
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "350D" })
        var report = DashDiagnostics(model: model)
        let refused = ClusterShell.Failure.connectTimeout(.posix(.ECONNREFUSED))
        report.failedStep = "connect"
        XCTAssertEqual(report.guidance(for: refused), refused.localizedDescription)
        report.easyConnLinked = true
        report.buttonTestCount = 0
        XCTAssertTrue(report.guidance(for: refused).contains("ปฏิเสธ"))
        XCTAssertNotEqual(report.guidance(for: refused), refused.localizedDescription)
        let denied = ClusterShell.Failure.network(.posix(.EACCES))
        XCTAssertEqual(report.guidance(for: denied), denied.localizedDescription)

        report.senderState = "connecting"
        report.senderIssue = "posix=61"
        report.wifiAction = DashSetupWiFi.Action.connected.rawValue
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: report.data()) as? [String: Any])
        XCTAssertEqual(fields["senderState"] as? String, "unconfirmed")
        XCTAssertEqual(fields["senderIssue"] as? String, "posix=61")
        XCTAssertEqual(fields["wifiAction"] as? String, "connected")
        XCTAssertEqual(fields["buttonTestCount"] as? Int, 0)
        XCTAssertEqual(report.senderState, "connecting")
        for state in ["not_checked", "ready", "unsupported", "waiting"] {
            report.senderState = state
            XCTAssertEqual(report.snapshot.senderState, state)
        }
    }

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
