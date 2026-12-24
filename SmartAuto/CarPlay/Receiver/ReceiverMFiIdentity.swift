import Foundation

/// The MFi accessory identity for the in-app CarPlay fallback: the pair CarPlay on the dash signs
/// with (EmbeddedMFiIdentity), and its leaf certificate on its own.
enum ReceiverMFiIdentity {
    // MARK: - Leaf certificate (leaf.cer)
    static let leafCertificateBase64 = """
    MIICKjCCAdGgAwIBAgIQJKy7SGRvgHf3RjUjCFtg0jAKBggqhkjOPQQDAjCBiTEL\
    MAkGA1UEBhMCVVMxEzARBgNVBAoTCkFwcGxlIEluYy4xJjAkBgNVBAsTHUFwcGxl\
    IENlcnRpZmljYXRpb24gQXV0aG9yaXR5MT0wOwYDVQQDEzRBcHBsZSBBY2Nlc3Nv\
    cmllcyBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eSAtIDAwMDAwMDAyMB4XDTE4MDYx\
    MzA4MzI1OVoXDTQ5MTIzMTIzNTk1OVowbTELMAkGA1UEBhMCVVMxEzARBgNVBAoT\
    CkFwcGxlIEluYy4xGjAYBgNVBAsTEUFwcGxlIEFjY2Vzc29yaWVzMS0wKwYDVQQD\
    FCRJUEFfMjRBQ0JCNDg2NDZGODA3N0Y3NDYzNTIzMDg1QjYwRDIwWTATBgcqhkjO\
    PQIBBggqhkjOPQMBBwNCAAT0mPfItJFateYmSe89Z9Bpf4HwogWewlz3ZfUgQkbu\
    xvuvw9vGmuyMlitYkr7QNJM9/J4shFRgN1GesptbVnEpozYwNDAyBgkqhkiG92Nk\
    BiQBAf8EIgQgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIwCgYIKoZIzj0E\
    AwIDRwAwRAIgaYL03y8Xje/EKdEqhBoRJLB071JCP69YmNOQXVv+qfkCIFngsPKa\
    cTAAVavi1E47l28ltIQslTc7ABuQ5c+lt47A
    """

    /// The public certificates.
    static func certificates() throws -> (chain: Data, leaf: Data) {
        guard let chain = Data(base64Encoded: EmbeddedMFiIdentity.certificateChainBase64, options: .ignoreUnknownCharacters),
              let leaf = Data(base64Encoded: leafCertificateBase64, options: .ignoreUnknownCharacters)
        else { throw AccessoryIdentityStore.StoreError.bundledCertificatesMissing }
        return (chain, leaf)
    }

    /// Builds a ready-to-use AccessoryIdentity from the embedded data.
    static func load() throws -> AccessoryIdentity {
        let (chain, leaf) = try certificates()
        guard var key = Data(base64Encoded: EmbeddedMFiIdentity.privateKeyX963Base64) else {
            throw AccessoryIdentityStore.StoreError.identityMissing
        }
        defer { key.resetBytes(in: 0..<key.count) }
        return try AccessoryIdentity(certificateChain: chain, leafCertificate: leaf, privateKeyX963: key)
    }
}
