import CryptoKit
import Foundation
import Security

/// Uses an X9.63 EC private-key representation and RFC4754 signatures.
/// Keys are supplied via Keychain/provisioning or local import; no private key is embedded in source.
public final class AccessoryIdentity {
    public let certificateChain: Data
    public let leafCertificate: Data
    private let key: SecKey
    private let publicKey: SecKey

    public convenience init(certificateChain: Data, leafCertificate: Data, privateKeyX963: Data) throws {
        guard privateKeyX963.count == 97 else {
            throw ProtocolError.malformed("accessory identity encoding")
        }
        var error: Unmanaged<CFError>?
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256
        ]
        guard let key = SecKeyCreateWithData(privateKeyX963 as CFData, attributes as CFDictionary, &error) else {
            if let error { throw error.takeRetainedValue() }
            throw ProtocolError.malformed("EC private key")
        }
        try self.init(certificateChain: certificateChain, leafCertificate: leafCertificate, privateKey: key)
    }

    public init(certificateChain: Data, leafCertificate: Data, privateKey: SecKey) throws {
        guard !certificateChain.isEmpty, certificateChain.count <= 65536,
              let certificate = SecCertificateCreateWithData(nil, leafCertificate as CFData),
              let publicKey = SecCertificateCopyKey(certificate) else {
            throw ProtocolError.malformed("accessory identity encoding")
        }
        self.key = privateKey
        self.publicKey = publicKey
        self.certificateChain = certificateChain
        self.leafCertificate = leafCertificate
        try verifyMatchesPublicKey(publicKey)
    }

    /// Verifies that this identity's private key corresponds to the given leaf certificate's public key.
    public func verifyMatchesLeaf(_ leafCertificate: Data) throws {
        guard let certificate = SecCertificateCreateWithData(nil, leafCertificate as CFData),
              let leafPublicKey = SecCertificateCopyKey(certificate) else {
            throw ProtocolError.malformed("accessory identity encoding")
        }
        try verifyMatchesPublicKey(leafPublicKey)
    }

    /// SHA-256 hex fingerprint of a DER-encoded leaf certificate (safe for diagnostics and provider lookup).
    public static func leafFingerprintSHA256(_ leafCertificate: Data) -> String {
        SHA256.hash(data: leafCertificate).map { String(format: "%02x", $0) }.joined()
    }

    private func verifyMatchesPublicKey(_ expectedPublicKey: SecKey) throws {
        let challenge = Data(repeating: 0x5a, count: 32)
        let signature = try sign(challenge: challenge)
        var error: Unmanaged<CFError>?
        guard SecKeyVerifySignature(expectedPublicKey, .ecdsaSignatureRFC4754, challenge as CFData, signature as CFData, &error) else {
            throw ProtocolError.malformed("certificate does not match private key")
        }
    }

    /// X9.63 form of the private key: the owner's transfer to their own dash only (DashCarPlay).
    func privateKeyX963() throws -> Data {
        var error: Unmanaged<CFError>?
        guard let data = SecKeyCopyExternalRepresentation(key, &error) else {
            if let error { throw error.takeRetainedValue() }
            throw ProtocolError.malformed("EC private key")
        }
        return data as Data
    }

    public func sign(challenge: Data) throws -> Data {
        guard challenge.count == 32 else { throw ProtocolError.malformed("MFi v3 challenge must be 32 bytes") }
        var error: Unmanaged<CFError>?
        guard let result = SecKeyCreateSignature(key, .ecdsaSignatureRFC4754, challenge as CFData, &error) else {
            if let error { throw error.takeRetainedValue() }
            throw ProtocolError.malformed("ECDSA signing failed")
        }
        return result as Data
    }
}
