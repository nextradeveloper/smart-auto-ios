import CryptoKit
import XCTest
@testable import SmartAuto

final class MFiIdentityTests: XCTestCase {
    func testBundledCertificatesExistWithoutPrivateKey() throws {
        let bundled = try AccessoryIdentityStore.loadBundledCertificates()
        XCTAssertFalse(bundled.chain.isEmpty)
        XCTAssertFalse(bundled.leaf.isEmpty)
        XCTAssertNil(Bundle.main.url(forResource: "private", withExtension: "x963"),
                     "Private key must never be bundled in the application artifact")
    }

    func testLeafFingerprintFormat() throws {
        let bundled = try AccessoryIdentityStore.loadBundledCertificates()
        let fingerprint = AccessoryIdentity.leafFingerprintSHA256(bundled.leaf)
        XCTAssertEqual(fingerprint.count, 64)
        XCTAssertTrue(fingerprint.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    func testMismatchedPrivateKeyIsRejected() throws {
        let bundled = try AccessoryIdentityStore.loadBundledCertificates()
        let randomKey = P256.Signing.PrivateKey()
        XCTAssertThrowsError(
            try AccessoryIdentity(
                certificateChain: bundled.chain,
                leafCertificate: bundled.leaf,
                privateKeyX963: randomKey.x963Representation
            )
        )
    }

    func testInvalidKeyLengthIsRejected() throws {
        let bundled = try AccessoryIdentityStore.loadBundledCertificates()
        XCTAssertThrowsError(
            try AccessoryIdentity(
                certificateChain: bundled.chain,
                leafCertificate: bundled.leaf,
                privateKeyX963: Data(repeating: 0x01, count: 32)
            )
        )
    }

    func testRemoteProviderTransportValidation() throws {
        XCTAssertNoThrow(try RemoteMFiIdentityProvider.validateTransport(URL(string: "https://mfi.example.com/provision")!))
        XCTAssertNoThrow(try RemoteMFiIdentityProvider.validateTransport(URL(string: "http://localhost:8443/provision")!))
        XCTAssertThrowsError(try RemoteMFiIdentityProvider.validateTransport(URL(string: "http://mfi.example.com/provision")!)) { error in
            XCTAssertEqual(error as? MFiProviderError, .insecureTransport)
        }
    }

    func testRemoteProviderExtractsRawAndJSONKeys() throws {
        let sampleKey = P256.Signing.PrivateKey().x963Representation
        XCTAssertEqual(sampleKey.count, 97)
        XCTAssertEqual(try RemoteMFiIdentityProvider.extractKeyData(from: sampleKey), sampleKey)

        let json = try JSONSerialization.data(withJSONObject: [
            "privateKeyX963Base64": sampleKey.base64EncodedString()
        ])
        XCTAssertEqual(try RemoteMFiIdentityProvider.extractKeyData(from: json), sampleKey)
    }

    func testRemoteProviderNotConfiguredThrows() async {
        let provider = RemoteMFiIdentityProvider(endpointURLProvider: { nil }, tokenProvider: { nil })
        do {
            _ = try await provider.provisionPrivateKey(for: Data([0x01, 0x02]), leafFingerprintSHA256: "abcd")
            XCTFail("Expected notConfigured error")
        } catch let error as MFiProviderError {
            XCTAssertEqual(error, .notConfigured)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
