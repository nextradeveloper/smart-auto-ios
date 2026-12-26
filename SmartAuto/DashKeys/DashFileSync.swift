import CryptoKit
import Foundation

/// The dash's system files (zt_keyd, the camera set, the on-dash CarPlay payload, …) are kept in our
/// Supabase bucket `dash-files`, so they can be updated on the dash WITHOUT a new app on TestFlight.
/// (This is the download side; the separate "send dash files" feature in DashFiles.swift is upload.)
///
/// `manifest.json` lists every component, its version, the lowest app build that may use it, and each
/// file with its md5. `manifest.sig` is an Ed25519 signature of the manifest's bytes; the app checks it
/// with the public key below before trusting anything (the files run as root on the dash). Each file is
/// downloaded from the public bucket and its md5 checked. Whatever is missing or cannot be verified
/// falls back to the copy built into the app (the `ztkeyd`/`carplay368` resources), so the app always
/// works, even with no internet — as on the bike's own Wi-Fi.
///
/// The private signing key lives only in ~/.smartauto (tools/dashfiles/dashfiles.mjs); never in the app.
enum DashFileSync {
    /// Raw 32-byte Ed25519 public key (base64), the pair of ~/.smartauto/dashfiles_ed25519.key.
    static let publicKeyBase64 = "EKRzv0CK6dPxO+nFgGP3SMpWkishdsToETXSAzSh1Qs="

    static let bucket = "dash-files"

    /// The component versions built into THIS app: the floor the bucket must beat to be worth fetching.
    /// Raise these whenever a newer file is bundled, so the app never downloads what it already carries.
    static let bundledVersion: [String: Int] = ["zt_keyd": 11, "ztcam": 1, "carplay368": 9]

    // MARK: Manifest

    struct Manifest: Decodable {
        let schema: Int
        let components: [String: Component]
    }

    struct Component: Decodable {
        let version: Int
        let minBuild: Int
        let files: [Entry]
    }

    struct Entry: Decodable {
        let name: String
        let path: String
        let md5: String
        var size: Int?
    }

    private static var cachedManifest: Manifest?

    /// The build number of this app.
    static var appBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    /// Fetches `manifest.json` + `manifest.sig`, checks the signature, decodes. nil when offline or the
    /// signature does not match (then the app just uses the files it was built with).
    static func manifest(force: Bool = false) async -> Manifest? {
        if !force, let cachedManifest { return cachedManifest }
        guard let key = publicKey else { return nil }
        do {
            let json = try await download("manifest.json")
            let sig = try await download("manifest.sig")
            guard key.isValidSignature(sig, for: json) else {
                EventLog.record("DASHFILES", "manifest signature did not match; using the built-in files")
                return nil
            }
            let manifest = try JSONDecoder().decode(Manifest.self, from: json)
            cachedManifest = manifest
            return manifest
        } catch {
            return nil
        }
    }

    private static var publicKey: Curve25519.Signing.PublicKey? {
        guard let raw = Data(base64Encoded: publicKeyBase64) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    // MARK: What is newer

    /// The newest version of `component` the bucket offers that this app build may use, when it beats the
    /// built-in one; nil when there is nothing newer to fetch.
    static func newer(_ component: String, in manifest: Manifest) -> Component? {
        guard let c = manifest.components[component], c.minBuild <= appBuild,
              c.version > max(bundledVersion[component] ?? 0, downloadedVersion[component] ?? 0)
        else { return nil }
        return c
    }

    /// Components that have a newer, usable version waiting in the bucket.
    static func updates(in manifest: Manifest) -> [String] {
        manifest.components.keys.filter { newer($0, in: manifest) != nil }.sorted()
    }

    // MARK: Fetch into the cache

    /// Downloads and verifies every component that has a newer usable version, into the on-disk cache that
    /// `data(for:)` reads. Returns the components it refreshed. Safe to call on launch and from a button.
    @discardableResult
    static func refresh() async -> [String] {
        guard let manifest = await manifest(force: true) else { return [] }
        var done: [String] = []
        for component in updates(in: manifest) {
            guard let c = manifest.components[component] else { continue }
            do {
                var fetched: [(Entry, Data)] = []
                for entry in c.files {
                    let data = try await download(entry.path)
                    guard md5(data) == entry.md5 else { throw URLError(.badServerResponse) }
                    fetched.append((entry, data))
                }
                for (entry, data) in fetched { try write(data, component: component, named: entry.name) }   // all verified, then write
                downloadedVersion[component] = c.version
                done.append(component)
                EventLog.record("DASHFILES", "updated \(component) to v\(c.version) from the bucket")
            } catch {
                EventLog.record("DASHFILES", "could not update \(component): \(error.localizedDescription)")
            }
        }
        return done
    }

    // MARK: The files the install flows read

    /// A dash file by name: the verified copy fetched from the bucket for this component if there is one,
    /// otherwise the copy built into the app from `subdirectory` (so installs always have something to send).
    static func data(for name: String, component: String, bundledIn subdirectory: String, bundle: Bundle = .main) throws -> Data {
        if let cached = try? Data(contentsOf: cacheFile(component, name)) { return cached }
        guard let url = bundle.url(forResource: name, withExtension: nil, subdirectory: subdirectory) else {
            throw SetupError(String(localized: "ไฟล์จอหายไปจากแอป"))
        }
        return try Data(contentsOf: url)
    }

    // MARK: Download (over mobile data while on the bike's Wi-Fi, which has no internet)

    private static func download(_ path: String) async throws -> Data {
        var request = SupabaseProject.request("storage/v1/object/public/\(bucket)/\(path)")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120
        if await DashReports.hasInternet() {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (200 ... 299).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else { throw URLError(.badServerResponse) }
            return data
        }
        let (status, body) = try await MobileData.send(request, body: Data())
        guard (200 ... 299).contains(status) else { throw URLError(.badServerResponse) }
        return body
    }

    private static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: On-disk cache (Application Support, in the phone's backup; not shown to the rider)

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashFiles", isDirectory: true)
    }

    private static func cacheFile(_ component: String, _ name: String) -> URL {
        folder.appendingPathComponent(component, isDirectory: true).appendingPathComponent(name)
    }

    private static func write(_ data: Data, component: String, named name: String) throws {
        let dir = folder.appendingPathComponent(component, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: cacheFile(component, name), options: .atomic)
    }

    /// The version of `component` the app is serving: the one fetched into the cache, else nil (the app
    /// then uses its built-in copy). carplay368 reads this so its build number follows the cached payload.
    static func cachedVersion(_ component: String) -> Int? { downloadedVersion[component] }

    /// The version of each component now in the cache, so the app does not fetch the same one twice.
    private static var downloadedVersion: [String: Int] {
        get { (UserDefaults.standard.dictionary(forKey: "dashFileSyncVersions") as? [String: Int]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "dashFileSyncVersions") }
    }
}
