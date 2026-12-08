import Foundation
import XCTest
@testable import SmartAuto

/// Pairing by QR code, for ZONTES Smart releases without email accounts. All identities are made up.
@MainActor
final class VehiclePairingTests: XCTestCase {
    private let label = "125;001;ZT00TESTPKE00001;1;2;3;4;00112233445566778899aabbccddeeff;520990000000001"

    /// Encrypted by Python's `cryptography` (AES-256-CBC, zero IV, PKCS7, key zero-padded), as the
    /// official app's share screen does; the label inside is the one above.
    private let shareCode = #"{ "type" : "ZontesShare", "motoData" : "SbQI0+RT9BJB+/Q80WECcfMDlB+oEnGYujYq1kY8y8154/cloMuozU4itnBCi4bFDIftlwd76QWcLxcV4floy+oHRjeUnkl/vuz0h3SyvPpfn3nOKStgAe6VntRdqawVXPM/AKaAbMD9s5CLUwx7USHr8sc2LaNWKYb9gUmb4YhQU27lq8H0bvWxfS1C6NdSBzJkGkUux/KyZCJ0tDQ8cQ=="}"#

    func testPKELabelGivesPKECodeAndMCUID() throws {
        let code = try VehiclePairingCode.parse(" \(label)\n")
        XCTAssertEqual(code.pkeCode, "ZT00TESTPKE00001")
        XCTAssertEqual(code.mcuID, "00112233445566778899AABBCCDDEEFF")
        XCTAssertEqual(code.imsi, "520990000000001")
    }

    /// The same, with `"blePwd": "135790"` inside (encrypted with openssl the same way).
    private let shareCodeWithPassword = #"{ "type" : "ZontesShare", "motoData" : "SbQI0+RT9BJB+/Q80WECcZMeUSEDT/U8v2QovRwshgMatewjuSLz8w/qwZkger0XSoOwOTD2p0+dIWpRkCTSnpCD/GyGuP9EECIOjSRp3gnaPn/Np2cNY6r3dumfY3y+GwSfvpQw5NRJNRqXS+pgy5EXPa5QmNrEZ4rITd9/PN84VfVtt9QcnazAdTW4itFJMi7KzSatSbF9FMNRZN0Y2g=="}"#

    func testShareCodeFromOfficialAppDecrypts() throws {
        let shared = try VehiclePairingCode.parse(shareCode)
        let scanned = try VehiclePairingCode.parse(label)
        XCTAssertEqual(shared.pkeCode, scanned.pkeCode)
        XCTAssertEqual(shared.mcuID, scanned.mcuID)
        XCTAssertEqual(shared.imsi, scanned.imsi)
        XCTAssertEqual(shared.bluetoothPassword, "000000")
        XCTAssertNil(scanned.bluetoothPassword)
    }

    func testShareCodeCarriesTheOwnersBluetoothPassword() throws {
        let shared = try VehiclePairingCode.parse(shareCodeWithPassword)
        XCTAssertEqual(shared.pkeCode, "ZT00TESTPKE00001")
        XCTAssertEqual(shared.bluetoothPassword, "135790")
    }

    func testShareCodeKeepsArtworkIdentityEvenWithoutBluetoothPassword() throws {
        let inner = try JSONSerialization.data(withJSONObject: [
            "scanData": label,
            "motoCode": "7645676-000101",
            "motoName": "368G Pearl White"
        ])
        let encrypted = try LegacyRemoteProtocol.aesCBC(inner, key: VehiclePairingCode.shareKeyData, encrypt: true)
        let outer = try JSONSerialization.data(withJSONObject: [
            "type": "ZontesShare",
            "motoData": encrypted.base64EncodedString()
        ])
        let code = try VehiclePairingCode.parse(String(decoding: outer, as: UTF8.self))
        XCTAssertEqual(code.session.artworkItemCode, "7645676-000101")
        XCTAssertEqual(code.session.artworkModelName, "368G Pearl White")
        XCTAssertNil(code.bluetoothPassword)
    }

    func testModelMatchingRequiresAnExactUnambiguousModel() {
        let categories = ["368G", "368D", "400G", "250G"].map { MotorCategory(name: $0, styles: []) }
        XCTAssertEqual(MotorCategory.match(name: "ZONTES 368 G Pearl White", in: categories)?.name, "368G")
        XCTAssertEqual(MotorCategory.match(name: "G368 Gray", in: categories)?.name, "368G")
        XCTAssertNil(MotorCategory.match(name: "020", in: categories))
        XCTAssertNil(MotorCategory.match(name: "368G / 400G", in: categories))
        XCTAssertNil(MotorCategory.match(name: "368GT", in: categories))
    }

    func testOtherCodesAreRejected() {
        let rejected = [
            "",
            "https://www.zontes.com",
            "125;001;ZT00TESTPKE00001;1;2", // too few fields
            "125;001;ZT00TESTPKE00001;1;2;3;4;NOT-HEX-0123456789ABCDEF012345;5", // MCU ID not hex
            "125;001;;1;2;3;4;00112233445566778899AABBCCDDEEFF;5", // no PKE code
            #"{"type":"ZontesShare","motoData":"bm90IGVuY3J5cHRlZA=="}"#,
        ]
        for text in rejected {
            XCTAssertThrowsError(try VehiclePairingCode.parse(text), text)
        }
    }

    func testPairedVehicleIsBluetoothOnlyAndNeverAsksTheCloud() async throws {
        var cloudCalls = 0
        let session = try VehiclePairingCode.parse(label).session
        XCTAssertTrue(session.isBluetoothOnly)

        let model = ZontesAppModel(session: session, automaticallyRefresh: true, sessionClearer: {}) { _ in
            cloudCalls += 1
            throw ZontesError.authenticationRequired
        }
        XCTAssertEqual(model.vehicle?.carCode, "ZT00TESTPKE00001")
        XCTAssertEqual(model.vehicle?.mcuID, "00112233445566778899AABBCCDDEEFF")

        await model.refresh()
        await model.refreshQuietly()
        XCTAssertEqual(cloudCalls, 0)
        XCTAssertNotNil(model.session, "no account means nothing can sign the owner out")
        XCTAssertNil(model.message)
    }
}
