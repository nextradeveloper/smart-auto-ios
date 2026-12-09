import XCTest
@testable import SmartAuto

/// The dash's Wi-Fi QR code. Names and passwords are made up.
final class DashWiFiCodeTests: XCTestCase {
    func testKnownDashSSIDIsMatchedExactly() {
        let target = "A004DC0D00000000"
        XCTAssertTrue(DashWiFi.matches(target, target: target))
        XCTAssertFalse(DashWiFi.matches("ZT_OTHER", target: target))
        XCTAssertFalse(DashWiFi.matches("HomeWiFi", target: target))
        XCTAssertTrue(DashWiFi.matches("ZT_TEST01", target: nil))
        XCTAssertFalse(DashWiFi.matches(target, target: nil))
    }

    func testOfficialAppFormGivesNameAndPassword() throws {
        let code = try DashWiFiCode.parse("ssid=ZT_TEST01&pwd=12345678&sn=SN1&mac=00:11:22:33:44:55&machinetype=1&bm=AA:BB\n")
        XCTAssertEqual(code, DashWiFiCode(ssid: "ZT_TEST01", password: "12345678"))
    }

    func testURLWithQueryIsRead() throws {
        let code = try DashWiFiCode.parse("http://example.invalid/app?ssid=ZT_TEST02&pwd=abcdefgh")
        XCTAssertEqual(code, DashWiFiCode(ssid: "ZT_TEST02", password: "abcdefgh"))
    }

    func testStandardWiFiCodeWithEscapes() throws {
        let code = try DashWiFiCode.parse(#"WIFI:T:WPA;S:ZT_TEST\;03;P:pa\:ss\\word;;"#)
        XCTAssertEqual(code, DashWiFiCode(ssid: "ZT_TEST;03", password: #"pa:ss\word"#))
    }

    func testOpenNetworkHasNoPassword() throws {
        XCTAssertEqual(try DashWiFiCode.parse("WIFI:T:nopass;S:ZT_OPEN;;"), DashWiFiCode(ssid: "ZT_OPEN", password: ""))
    }

    func testOtherCodesAreRejected() {
        XCTAssertThrowsError(try DashWiFiCode.parse("125;001;ZT00TESTPKE00001;1;2;3;4;00112233445566778899aabbccddeeff"))
        XCTAssertThrowsError(try DashWiFiCode.parse("ssid=ZT_SHORT&pwd=123"))
        XCTAssertThrowsError(try DashWiFiCode.parse("https://example.invalid"))
    }
}
