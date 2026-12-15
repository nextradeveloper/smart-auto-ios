import CryptoKit
import Foundation

/// What changes without an app update, kept in our Supabase (supabase/dash_config.sql):
///
/// - the models the handlebar installer lists and how far each is supported (table `dash_models`);
/// - the newest zt_keyd profile file (bucket `dash-config`, `zt_keyd.prof`): where each dashboard
///   program build keeps the buttons, so a new build needs a new file, not a new app. The file is
///   signed (tools/zt_keyd/sign_profiles.py in the Zontes project) and used only if the signature
///   is good: the installer sends it to the dash.
///
/// Fetched whenever the phone has internet and kept on the phone, so the installer has it on the
/// bike's Wi-Fi (which has none). Without it the app's own copies are used.
enum DashConfig {
    /// The Ed25519 public key the profile files are signed with.
    static let profilesKey = "DWk6ea/7JEtLD0AjA+OBnIV7J8n5aRUvKd7DHnLu2DM="
    static let profilesPath = "storage/v1/object/public/dash-config/zt_keyd.prof"

    /// A profile file whose signature is good, and the number of its set.
    struct Profiles: Equatable {
        let set: Int
        let file: Data
    }

    // MARK: Profile files

    /// The file if it is a signed profile file this key signed, else nil. The signature is the last
    /// line, `SIG <base64>`, over every byte before it; the first line is `ZTPROF 1 <set>`.
    static func verified(_ file: Data, key: String = profilesKey) -> Profiles? {
        let file = Data(file)   // indices from 0
        guard file.count < 1 << 20,
              let keyData = Data(base64Encoded: key),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        else { return nil }
        var end = file.count
        while end > 0, file[end - 1] == 0x0A { end -= 1 }
        guard let newline = file[0 ..< end].lastIndex(of: 0x0A) else { return nil }
        let signed = file[0 ... newline]
        let last = String(decoding: file[(newline + 1) ..< end], as: UTF8.self)
        guard last.hasPrefix("SIG "),
              let signature = Data(base64Encoded: String(last.dropFirst(4))),
              publicKey.isValidSignature(signature, for: signed)
        else { return nil }
        let header = String(decoding: signed.prefix(while: { $0 != 0x0A }), as: UTF8.self).split(separator: " ")
        guard header.count == 3, header[0] == "ZTPROF", header[1] == "1",
              let set = Int(header[2]), set > 0
        else { return nil }
        return Profiles(set: set, file: file)
    }

    /// The newest good profile file: the one fetched from Supabase when it is newer than the app's.
    static var profiles: Profiles? {
        let bundled = Bundle.main.url(forResource: "zt_keyd", withExtension: "prof", subdirectory: "ztkeyd")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { verified($0) }
        let kept = (try? Data(contentsOf: keptProfiles)).flatMap { verified($0) }
        return [bundled, kept].compactMap { $0 }.max { $0.set < $1.set }
    }

    // MARK: Models

    /// One row of `dash_models`.
    struct ModelRow: Codable, Equatable {
        let id: String
        let status: String
        let pad: String
    }

    /// The rows as the installer's models; unknown words fall back to the cautious ones.
    static func modelList(from rows: [ModelRow]) -> [DashModel] {
        var seen = Set<String>()
        return rows.compactMap { row in
            let id = row.id.trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            return DashModel(id: id, status: DashModel.Status(rawValue: row.status) ?? .unknown,
                             pad: DashModel.Pad(rawValue: row.pad) ?? .modSet)
        }
    }

    private static let lock = NSLock()
    private static var cachedModels: [DashModel]??   // nil: not read from disk yet

    /// The list fetched from Supabase, or nil when there is none yet.
    static var models: [DashModel]? {
        lock.lock()
        defer { lock.unlock() }
        if let cachedModels { return cachedModels }
        let rows = (try? Data(contentsOf: keptModels)).flatMap { try? JSONDecoder().decode([ModelRow].self, from: $0) }
        let list = rows.map(modelList(from:)).flatMap { $0.isEmpty ? nil : $0 }
        cachedModels = .some(list)
        return list
    }

    // MARK: Fetching

    private static var lastRefresh: Date?

    /// Fetches both; at most every ten minutes, and quietly: without internet nothing changes.
    static func refresh() async {
        lock.lock()
        let due = lastRefresh.map { Date().timeIntervalSince($0) > 600 } ?? true
        if due { lastRefresh = Date() }
        lock.unlock()
        guard due else { return }
        async let models: Void = refreshModels()
        async let profiles: Void = refreshProfiles()
        _ = await (models, profiles)
    }

    private static func refreshModels() async {
        var request = SupabaseProject.request("rest/v1/dash_models", query: [
            URLQueryItem(name: "select", value: "id,status,pad"),
            URLQueryItem(name: "order", value: "sort.asc"),
        ])
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let rows = try? JSONDecoder().decode([ModelRow].self, from: data),
              !modelList(from: rows).isEmpty,
              let encoded = try? JSONEncoder().encode(rows)
        else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? encoded.write(to: keptModels, options: .atomic)) != nil else { return }
        lock.lock()
        cachedModels = .some(modelList(from: rows))
        lock.unlock()
    }

    private static func refreshProfiles() async {
        var request = SupabaseProject.request(profilesPath)
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let fetched = verified(data),
              fetched.set > (profiles?.set ?? 0)
        else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if (try? fetched.file.write(to: keptProfiles, options: .atomic)) != nil {
            EventLog.record("DASH", "Handlebar profiles: set \(fetched.set) fetched.")
        }
    }

    // MARK: On the phone

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashConfig", isDirectory: true)
    }
    private static var keptModels: URL { folder.appendingPathComponent("models.json") }
    private static var keptProfiles: URL { folder.appendingPathComponent("zt_keyd.prof") }
}
