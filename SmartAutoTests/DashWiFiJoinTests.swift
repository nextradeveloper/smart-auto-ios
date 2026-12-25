import XCTest
@testable import SmartAuto

final class DashWiFiJoinTests: XCTestCase {
    private let bike = "ZT_TEST01"

    /// A copy re-signed without the entitlement can't join; one without a profile is TestFlight's.
    func testJoiningNeedsTheEntitlementInTheProfile() {
        let key = "<key>com.apple.developer.networking.HotspotConfiguration</key><true/>"
        XCTAssertTrue(DashWiFi.allowsJoining(profile: nil))
        XCTAssertTrue(DashWiFi.allowsJoining(profile: Data([0x30, 0x82, 0xFF]) + Data(key.utf8)))
        XCTAssertTrue(DashWiFi.allowsJoining(profile: Data(key.replacingOccurrences(of: "<true/>", with: "\n\t<true />").utf8)))
        XCTAssertFalse(DashWiFi.allowsJoining(profile: Data(key.replacingOccurrences(of: "<true/>", with: "<false/>").utf8)))
        XCTAssertFalse(DashWiFi.allowsJoining(profile: Data("<key>application-identifier</key>".utf8)))
    }

    func testAlreadyConnectedNeedsNoHotspotRequest() {
        var join = DashWiFiJoin(target: bike)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: true, elapsed: .zero, pending: false), .ready(bike))
    }

    func testQuickDHCPDoesNotReapplyConfiguration() {
        var join = DashWiFiJoin(target: bike)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .zero, pending: false), .waitingForAddress)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: true, elapsed: .milliseconds(500), pending: false), .ready(bike))
    }

    func testReadyBeforeHotspotCallbackButNeverOnHomeWiFi() {
        var join = DashWiFiJoin(target: bike)
        XCTAssertEqual(join.update(ssid: "Home", hasAddress: true, elapsed: .zero, pending: false), .request(bike))
        XCTAssertEqual(join.update(ssid: "Home", hasAddress: true, elapsed: .seconds(1), pending: true), .waitingForNetwork)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(2), pending: true), .waitingForAddress)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(5), pending: true), .waitingForAddress)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: true, elapsed: .seconds(6), pending: true), .ready(bike))
    }

    func testStalledDHCPRetriesOnceThenAcceptsLateAddress() {
        var join = DashWiFiJoin(target: bike)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .zero, pending: false), .waitingForAddress)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(3), pending: false), .retry(bike))
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(7), pending: false), .stalled)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: true, elapsed: .seconds(8), pending: false), .ready(bike))
    }

    func testRejoinOnlyOfferedWhileStillOnTheStalledNetwork() {
        var join = DashWiFiJoin(target: bike)
        _ = join.update(ssid: bike, hasAddress: false, elapsed: .zero, pending: false)
        _ = join.update(ssid: bike, hasAddress: false, elapsed: .seconds(3), pending: false)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(5), pending: true), .waitingForAddress)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(6), pending: false), .stalled)
        XCTAssertEqual(join.update(ssid: "Home", hasAddress: true, elapsed: .seconds(7), pending: false), .waitingForNetwork)
    }

    func testReplacementAlreadyRequestedDoesNotRequestAgainOnDisconnect() {
        var join = DashWiFiJoin(target: bike, requested: true)
        XCTAssertEqual(join.update(ssid: nil, hasAddress: false, elapsed: .zero, pending: true), .waitingForNetwork)
        XCTAssertEqual(join.update(ssid: nil, hasAddress: false, elapsed: .seconds(1), pending: false), .waitingForNetwork)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: true, elapsed: .seconds(2), pending: false), .ready(bike))
    }

    func testDropAfterPrefixMatchRetriesOnlyTheFirstBike() {
        var join = DashWiFiJoin(target: nil)
        XCTAssertEqual(join.update(ssid: nil, hasAddress: false, elapsed: .zero, pending: false), .request(nil))
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(1), pending: false), .waitingForAddress)
        XCTAssertEqual(join.update(ssid: nil, hasAddress: false, elapsed: .seconds(2), pending: false), .waitingForNetwork)
        XCTAssertEqual(join.update(ssid: "ZT_OTHER", hasAddress: true, elapsed: .milliseconds(2500), pending: false), .retry(bike))
        XCTAssertEqual(join.update(ssid: "Home", hasAddress: true, elapsed: .seconds(3), pending: false), .waitingForNetwork)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: true, elapsed: .seconds(4), pending: false), .ready(bike))
    }

    func testSuspensionDoesNotRestartAnExpiredJoinOrForgetTheMatch() {
        var join = DashWiFiJoin(target: bike)
        _ = join.update(ssid: bike, hasAddress: false, elapsed: .zero, pending: false)
        XCTAssertEqual(join.update(ssid: "Home", hasAddress: true, elapsed: .seconds(57), pending: false), .timedOut)
        XCTAssertEqual(join.matchedSSID, bike)
    }

    func testTimeoutWhileWaitingForDHCPOrHotspotResponse() {
        var join = DashWiFiJoin(target: bike)
        _ = join.update(ssid: nil, hasAddress: false, elapsed: .zero, pending: false)
        var stalled = join
        XCTAssertEqual(stalled.update(ssid: nil, hasAddress: false, elapsed: .seconds(30), pending: true), .timedOut)
        XCTAssertNil(stalled.matchedSSID)
        _ = join.update(ssid: bike, hasAddress: false, elapsed: .seconds(8), pending: false)
        XCTAssertEqual(join.update(ssid: bike, hasAddress: false, elapsed: .seconds(23), pending: false), .timedOut)
        XCTAssertEqual(join.matchedSSID, bike)
    }
}
