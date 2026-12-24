import Foundation

/// The MFi accessory identity CarPlay on the dash signs with; DashCarPlay sends it to the dash.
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

    // MARK: - Private key (X9.63, 97 bytes)
    static let privateKeyX963Base64 = "BPSY98i0kVq15iZJ7z1n0Gl/gfCiBZ7CXPdl9SBCRu7G+6/D28aa7IyWK1iSvtA0kz38niyEVGA3UZ6ym1tWcSkv4C+7aHy52zIUZMW2bAJVb+f2A+E88wS9ep/vXJi6hg=="
}
