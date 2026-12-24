import Foundation
import Security

/// Manages the CarPlay MFi accessory identity:
/// - Public certificates (`certificate.p7b` and `leaf.cer`) are bundled as application resources.
/// - The private key (`private.x963`) is never bundled; it is provisioned into the iOS Keychain
///   via an `MFiIdentityProvider` or imported manually as a fallback.
enum AccessoryIdentityStore {
    private static let service = "local.tds.carkit.mfi-identity"
    private static let chainAccount = "certificate-chain"
    private static let leafAccount = "leaf-certificate"
    private static let keyTag = Data("local.tds.carkit.mfi-identity.private-key".utf8)
    private static let maximumIdentityFileSize = 65_536

    static func load() throws -> AccessoryIdentity {
        let key = try readPrivateKey()
        let chain: Data
        let leaf: Data
        if let storedChain = try? readData(account: chainAccount),
           let storedLeaf = try? readData(account: leafAccount) {
            chain = storedChain
            leaf = storedLeaf
        } else {
            let bundled = try loadBundledCertificates()
            chain = bundled.chain
            leaf = bundled.leaf
        }
        return try AccessoryIdentity(certificateChain: chain, leafCertificate: leaf, privateKey: key)
    }

    /// The public MFi certificates: the files in the app (`certificate.p7b` and `leaf.cer`) when a
    /// build carries them, else the ones compiled in.
    static func loadBundledCertificates() throws -> (chain: Data, leaf: Data) {
        guard let chainURL = Bundle.main.url(forResource: "certificate", withExtension: "p7b"),
              let leafURL = Bundle.main.url(forResource: "leaf", withExtension: "cer") else {
            return try ReceiverMFiIdentity.certificates()
        }
        let chain = try readBounded(chainURL)
        let leaf = try readBounded(leafURL)
        guard let certificate = SecCertificateCreateWithData(nil, leaf as CFData),
              SecCertificateCopyKey(certificate) != nil else {
            throw StoreError.invalidStoredIdentity
        }
        return (chain, leaf)
    }

    /// Automatically loads the MFi identity from Keychain or the embedded credentials.
    static func loadOrProvision(
        using provider: MFiIdentityProvider = RemoteMFiIdentityProvider(),
        log: (String) -> Void = { _ in }
    ) async throws -> AccessoryIdentity {
        // 1. Try Keychain (fastest: already provisioned on a previous launch).
        do {
            let existing = try load()
            log("Loaded MFi identity from Keychain.")
            return existing
        } catch StoreError.identityMissing {
            log("MFi private key not in Keychain.")
        } catch {
            log("Stored identity invalid (\(error.localizedDescription)).")
        }

        // 2. Try embedded identity (compiled into the app).
        do {
            let embedded = try ReceiverMFiIdentity.load()
            log("Loaded embedded MFi identity; persisting to Keychain.")
            try persistIdentity(
                chain: embedded.certificateChain,
                leaf: embedded.leafCertificate,
                privateKeyX963: Data(base64Encoded: EmbeddedMFiIdentity.privateKeyX963Base64)!
            )
            return embedded
        } catch {
            log("Embedded identity failed: \(error.localizedDescription)")
        }

        // 3. Try bundle files (sideloaded builds may carry all three files).
        if let bundled = try? loadFromBundle() {
            log("Loaded MFi identity from app bundle; persisting to Keychain.")
            return bundled
        }

        // 4. Try remote identity provider (last resort).
        let (chain, leaf) = try loadBundledCertificates()
        let fingerprint = AccessoryIdentity.leafFingerprintSHA256(leaf)
        log("Requesting key from provider (SHA-256: \(fingerprint.prefix(12))…).")

        var keyData = try await provider.provisionPrivateKey(for: leaf, leafFingerprintSHA256: fingerprint)
        defer { keyData.resetBytes(in: 0..<keyData.count) }

        _ = try AccessoryIdentity(certificateChain: chain, leafCertificate: leaf, privateKeyX963: keyData)
        try persistIdentity(chain: chain, leaf: leaf, privateKeyX963: keyData)
        let identity = try load()
        log("Provisioned MFi key into Keychain.")
        return identity
    }

    /// Loads the full MFi identity from the app bundle (certificate.p7b, leaf.cer, private.x963).
    /// Sideloaded builds include private.x963; CI/TestFlight builds do not (gitignored).
    /// On success, persists the key into Keychain so the bundle file is not needed again.
    static func loadFromBundle() throws -> AccessoryIdentity {
        guard let chainURL = Bundle.main.url(forResource: "certificate", withExtension: "p7b"),
              let leafURL = Bundle.main.url(forResource: "leaf", withExtension: "cer"),
              let keyURL = Bundle.main.url(forResource: "private", withExtension: "x963") else {
            throw StoreError.identityMissing
        }
        let chain = try readBounded(chainURL)
        let leaf = try readBounded(leafURL)
        var keyData = try readBounded(keyURL)
        defer { keyData.resetBytes(in: 0..<keyData.count) }
        let identity = try AccessoryIdentity(certificateChain: chain, leafCertificate: leaf, privateKeyX963: keyData)
        try persistIdentity(chain: chain, leaf: leaf, privateKeyX963: keyData)
        return identity
    }

    static func importFromDocuments() throws -> AccessoryIdentity {
        let directory = try stagingDirectory()
        let chainURL = directory.appendingPathComponent("certificate.p7b")
        let leafURL = directory.appendingPathComponent("leaf.cer")
        let keyURL = directory.appendingPathComponent("private.x963")
        defer { try? FileManager.default.removeItem(at: keyURL) }

        let chain: Data
        let leaf: Data
        if FileManager.default.fileExists(atPath: chainURL.path),
           FileManager.default.fileExists(atPath: leafURL.path) {
            chain = try readBounded(chainURL)
            leaf = try readBounded(leafURL)
        } else {
            let bundled = try loadBundledCertificates()
            chain = bundled.chain
            leaf = bundled.leaf
        }

        var keyData = try readBounded(keyURL)
        defer { keyData.resetBytes(in: 0..<keyData.count) }

        _ = try AccessoryIdentity(certificateChain: chain, leafCertificate: leaf, privateKeyX963: keyData)
        let identity = try persistIdentity(chain: chain, leaf: leaf, privateKeyX963: keyData)
        try? FileManager.default.removeItem(at: chainURL)
        try? FileManager.default.removeItem(at: leafURL)
        try? FileManager.default.removeItem(at: directory)
        return identity
    }

    /// Fallback manual import: accepts `private.x963` (plus optional `certificate.p7b` and `leaf.cer`,
    /// falling back to the bundled public certificates if omitted), verifies the pair, and stores in Keychain.
    static func importFiles(_ urls: [URL]) throws -> AccessoryIdentity {
        let directory = try stagingDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        guard let keySource = urls.first(where: { $0.lastPathComponent.lowercased() == "private.x963" }) else {
            throw StoreError.invalidStagingFile("private.x963")
        }
        try copySecurityScoped(keySource, to: directory.appendingPathComponent("private.x963"))

        for name in ["certificate.p7b", "leaf.cer"] {
            if let source = urls.first(where: { $0.lastPathComponent.lowercased() == name }) {
                try copySecurityScoped(source, to: directory.appendingPathComponent(name))
            }
        }
        return try importFromDocuments()
    }

    @discardableResult
    private static func persistIdentity(chain: Data, leaf: Data, privateKeyX963: Data) throws -> AccessoryIdentity {
        do {
            try replacePrivateKey(privateKeyX963)
            try replaceData(chain, account: chainAccount)
            try replaceData(leaf, account: leafAccount)
            return try load()
        } catch {
            deleteStoredIdentity()
            throw error
        }
    }

    private static func copySecurityScoped(_ source: URL, to target: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
    }

    static func deleteStoredIdentity() {
        SecItemDelete(privateKeyQuery() as CFDictionary)
        for account in [chainAccount, leafAccount] {
            SecItemDelete(dataQuery(account: account) as CFDictionary)
        }
    }

    private static func stagingDirectory() throws -> URL {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw StoreError.documentsUnavailable
        }
        return documents.appendingPathComponent("IdentityImport", isDirectory: true)
    }

    private static func readBounded(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= maximumIdentityFileSize else {
            throw StoreError.invalidStagingFile(url.lastPathComponent)
        }
        let data = try Data(contentsOf: url, options: [.uncached])
        guard !data.isEmpty, data.count <= maximumIdentityFileSize else {
            throw StoreError.invalidStagingFile(url.lastPathComponent)
        }
        return data
    }

    private static func replacePrivateKey(_ representation: Data) throws {
        var error: Unmanaged<CFError>?
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256
        ]
        guard let key = SecKeyCreateWithData(representation as CFData, attributes as CFDictionary, &error) else {
            if let error { throw error.takeRetainedValue() }
            throw StoreError.invalidPrivateKey
        }
        SecItemDelete(privateKeyQuery() as CFDictionary)
        var query = privateKeyQuery()
        query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueRef] = key
        try requireSuccess(SecItemAdd(query as CFDictionary, nil))
    }

    private static func readPrivateKey() throws -> SecKey {
        var query = privateKeyQuery()
        query[kSecReturnRef] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        guard status != errSecItemNotFound else { throw StoreError.identityMissing }
        try requireSuccess(status)
        guard let key = value as! SecKey? else { throw StoreError.invalidPrivateKey }
        return key
    }

    private static func replaceData(_ data: Data, account: String) throws {
        let base = dataQuery(account: account)
        SecItemDelete(base as CFDictionary)
        var query = base
        query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData] = data
        try requireSuccess(SecItemAdd(query as CFDictionary, nil))
    }

    private static func readData(account: String) throws -> Data {
        var query = dataQuery(account: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        guard status != errSecItemNotFound else { throw StoreError.identityMissing }
        try requireSuccess(status)
        guard let data = value as? Data else { throw StoreError.invalidStoredIdentity }
        return data
    }

    private static func privateKeyQuery() -> [CFString: Any] {
        [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTag,
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
    }

    private static func dataQuery(account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
    }

    private static func requireSuccess(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    enum StoreError: LocalizedError {
        case documentsUnavailable
        case bundledCertificatesMissing
        case identityMissing
        case invalidStagingFile(String)
        case invalidPrivateKey
        case invalidStoredIdentity
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .documentsUnavailable: return CWL("App 的 Documents 目录不可用")
            case .bundledCertificatesMissing: return "Bundled MFi certificates (certificate.p7b, leaf.cer) are missing from the app bundle"
            case .identityMissing: return CWL("Keychain 中未存储 MFi 身份")
            case .invalidStagingFile(let name): return CWL("身份导入文件缺失或无效：{1}", [String(describing: name)])
            case .invalidPrivateKey: return CWL("导入的 P-256 私钥无效")
            case .invalidStoredIdentity: return CWL("已存储的 MFi 身份无效")
            case .keychain(let status):
                return (SecCopyErrorMessageString(status, nil) as String?) ?? CWL("Keychain 错误 {1}", [String(describing: status)])
            }
        }
    }
}
