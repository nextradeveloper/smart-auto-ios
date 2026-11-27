import Foundation
import Security

/// Provisions an authorized MFi P-256 private key (X9.63, 97 bytes) for a bundled leaf certificate
/// without embedding private credentials in the application binary or repository.
protocol MFiIdentityProvider {
    func provisionPrivateKey(for leafCertificate: Data, leafFingerprintSHA256: String) async throws -> Data
}

enum MFiProviderError: LocalizedError, Equatable {
    case notConfigured
    case insecureTransport
    case httpStatus(Int)
    case invalidResponse
    case invalidKeyLength(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "MFi identity provider URL is not configured"
        case .insecureTransport:
            return "MFi identity provider requires HTTPS"
        case .httpStatus(let code):
            return "MFi identity provider returned HTTP \(code)"
        case .invalidResponse:
            return "MFi identity provider returned an unreadable response"
        case .invalidKeyLength(let count):
            return "MFi identity provider returned an invalid key size (\(count) bytes)"
        }
    }
}

/// HTTPS client that requests an authorized MFi private key from a configured identity provider
/// and optionally authenticates with a bearer token stored in the iOS Keychain.
struct RemoteMFiIdentityProvider: MFiIdentityProvider {
    static let endpointDefaultsKey = "carplay.mfiIdentityProviderURL"
    static let infoPlistKey = "MFiIdentityProviderURL"
    private static let tokenService = "local.tds.carkit.mfi-identity"
    private static let tokenAccount = "provider-bearer-token"

    private let endpointURLProvider: () -> URL?
    private let tokenProvider: () -> String?
    private let session: URLSession

    init(
        endpointURLProvider: @escaping () -> URL? = RemoteMFiIdentityProvider.configuredEndpointURL,
        tokenProvider: @escaping () -> String? = RemoteMFiIdentityProvider.storedBearerToken,
        session: URLSession = .shared
    ) {
        self.endpointURLProvider = endpointURLProvider
        self.tokenProvider = tokenProvider
        self.session = session
    }

    static func configuredEndpointURL() -> URL? {
        if let raw = Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let url = URL(string: trimmed) {
                return url
            }
        }
        if let raw = UserDefaults.standard.string(forKey: endpointDefaultsKey) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let url = URL(string: trimmed) {
                return url
            }
        }
        return nil
    }

    static func validateTransport(_ url: URL) throws {
        let scheme = url.scheme?.lowercased()
        let host = url.host?.lowercased()
        if scheme == "https" { return }
        if scheme == "http", host == "localhost" || host == "127.0.0.1" { return }
        throw MFiProviderError.insecureTransport
    }

    static func saveBearerToken(_ token: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: tokenService,
            kSecAttrAccount: tokenAccount
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecValueData] = Data(token.utf8)
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func storedBearerToken() -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: tokenService,
            kSecAttrAccount: tokenAccount,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    func provisionPrivateKey(for leafCertificate: Data, leafFingerprintSHA256: String) async throws -> Data {
        guard let url = endpointURLProvider() else {
            throw MFiProviderError.notConfigured
        }
        try Self.validateTransport(url)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, application/octet-stream", forHTTPHeaderField: "Accept")
        if let token = tokenProvider(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let payload = ProvisionRequest(
            leafFingerprint: leafFingerprintSHA256,
            leafCertificateBase64: leafCertificate.base64EncodedString(),
            bundleID: Bundle.main.bundleIdentifier ?? ""
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MFiProviderError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw MFiProviderError.httpStatus(http.statusCode)
        }

        let keyData = try Self.extractKeyData(from: data)
        guard keyData.count == 97 else {
            throw MFiProviderError.invalidKeyLength(keyData.count)
        }
        return keyData
    }

    static func extractKeyData(from data: Data) throws -> Data {
        if data.count == 97 {
            return data
        }
        if let decoded = try? JSONDecoder().decode(ProvisionResponse.self, from: data),
           let base64 = decoded.privateKeyX963Base64 ?? decoded.privateKeyBase64,
           let raw = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return raw
        }
        throw MFiProviderError.invalidResponse
    }

    private struct ProvisionRequest: Encodable {
        let leafFingerprint: String
        let leafCertificateBase64: String
        let bundleID: String
    }

    private struct ProvisionResponse: Decodable {
        let privateKeyX963Base64: String?
        let privateKeyBase64: String?
    }
}
