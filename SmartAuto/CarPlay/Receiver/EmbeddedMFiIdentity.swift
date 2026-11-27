import Foundation

/// Hardcoded MFi accessory identity so the app works out of the box without importing any files.
/// All three pieces (certificate chain, leaf certificate, private key) are embedded here.
enum EmbeddedMFiIdentity {
    // MARK: - Certificate chain (certificate.p7b)
    static let certificateChainBase64 = """
    MIICWwYJKoZIhvcNAQcCoIICTDCCAkgCAQExADALBgkqhkiG9w0BBwGgggIuMIIC\
    KjCCAdGgAwIBAgIQJKy7SGRvgHf3RjUjCFtg0jAKBggqhkjOPQQDAjCBiTELMAkG\
    A1UEBhMCVVMxEzARBgNVBAoTCkFwcGxlIEluYy4xJjAkBgNVBAsTHUFwcGxlIENl\
    cnRpZmljYXRpb24gQXV0aG9yaXR5MT0wOwYDVQQDEzRBcHBsZSBBY2Nlc3Nvcmll\
    cyBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eSAtIDAwMDAwMDAyMB4XDTE4MDYxMzA4\
    MzI1OVoXDTQ5MTIzMTIzNTk1OVowbTELMAkGA1UEBhMCVVMxEzARBgNVBAoTCkFw\
    cGxlIEluYy4xGjAYBgNVBAsTEUFwcGxlIEFjY2Vzc29yaWVzMS0wKwYDVQQDFCRJ\
    UEFfMjRBQ0JCNDg2NDZGODA3N0Y3NDYzNTIzMDg1QjYwRDIwWTATBgcqhkjOPQIB\
    BggqhkjOPQMBBwNCAAT0mPfItJFateYmSe89Z9Bpf4HwogWewlz3ZfUgQkbuxvuv\
    w9vGmuyMlitYkr7QNJM9/J4shFRgN1GesptbVnEpozYwNDAyBgkqhkiG92NkBiQB\
    Af8EIgQgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIwCgYIKoZIzj0EAwID\
    RwAwRAIgaYL03y8Xje/EKdEqhBoRJLB071JCP69YmNOQXVv+qfkCIFngsPKacTAA\
    Vavi1E47l28ltIQslTc7ABuQ5c+lt47AoQAxAA==
    """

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

    // MARK: - Private key (X9.63, 97 bytes)
    static let privateKeyX963Base64 = "BPSY98i0kVq15iZJ7z1n0Gl/gfCiBZ7CXPdl9SBCRu7G+6/D28aa7IyWK1iSvtA0kz38niyEVGA3UZ6ym1tWcSkv4C+7aHy52zIUZMW2bAJVb+f2A+E88wS9ep/vXJi6hg=="

    /// Builds a ready-to-use AccessoryIdentity from the embedded data.
    static func load() throws -> AccessoryIdentity {
        guard let chain = Data(base64Encoded: certificateChainBase64.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "")),
              let leaf = Data(base64Encoded: leafCertificateBase64.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "")),
              var key = Data(base64Encoded: privateKeyX963Base64) else {
            fatalError("Embedded MFi identity is corrupted")
        }
        defer { key.resetBytes(in: 0..<key.count) }
        return try AccessoryIdentity(certificateChain: chain, leafCertificate: leaf, privateKeyX963: key)
    }
}
