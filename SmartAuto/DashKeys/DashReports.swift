import Foundation

/// Our Supabase project: the Thai line-up's pictures and the riders' dash reports. The app uses
/// only the publishable key; what it may do is set by the project's policies
/// (supabase/dash_reports.sql).
enum SupabaseProject {
    static let url = URL(string: "https://hhoccgagqcqzxxajncqw.supabase.co")!
    static let publishableKey = "sb_publishable_KWhL71r9eRjYwF2dJMYt9A_xJoQ_UsG"

    static func request(_ path: String, method: String = "GET", query: [URLQueryItem] = []) -> URLRequest {
        var address = url.appendingPathComponent(path)
        if !query.isEmpty, var parts = URLComponents(url: address, resolvingAgainstBaseURL: false) {
            parts.queryItems = query
            address = parts.url ?? address
        }
        var request = URLRequest(url: address, timeoutInterval: 60)
        request.httpMethod = method
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        return request
    }
}

/// Dash reports in Supabase Storage (bucket dash-reports), each under its own name: one per
/// dashboard-program build (`<model>-fw-<md5>`), so a firmware update is reported again, and the
/// port checks of dashes that refuse the installer. A report that could not be sent (the phone
/// had no internet on the bike's Wi-Fi) waits in Documents/DashReports/<name>.zip until it is.
enum DashReports {
    enum Outcome: Equatable {
        case sent
        /// A report by this name is in already.
        case alreadyHave
    }

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashReports", isDirectory: true)
    }

    /// The names of the reports in already, without ".zip".
    static func collected() async throws -> Set<String> {
        var request = SupabaseProject.request("rest/v1/rpc/dash_report_models", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode),
              let names = try JSONSerialization.jsonObject(with: data) as? [String]
        else { throw URLError(.badServerResponse) }
        return Set(names)
    }

    /// What the bucket's policy takes (supabase/dash_reports.sql): ASCII letters and digits in
    /// parts joined by single dashes.
    static func isValidName(_ name: String) -> Bool {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
    }

    /// Sends Documents/DashReports/<name>.zip as <name>.zip.
    static func upload(_ file: URL) async throws -> Outcome {
        let name = file.deletingPathExtension().lastPathComponent
        guard isValidName(name) else { throw SetupError(String(localized: "ชื่อไฟล์รายงานไม่ถูกต้อง")) }
        var request = SupabaseProject.request("storage/v1/object/dash-reports/\(name).zip", method: "POST")
        request.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        request.setValue("false", forHTTPHeaderField: "x-upsert")
        request.timeoutInterval = 180
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: file)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if (200 ... 299).contains(http.statusCode) { return .sent }
        // Storage answers a taken name with "Duplicate" (409, sometimes inside a 400)
        let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let error = "\(body["error"] ?? "") \(body["statusCode"] ?? "") \(body["message"] ?? "")"
        if http.statusCode == 409 || error.contains("Duplicate") || error.contains("409") || error.contains("already exists") {
            return .alreadyHave
        }
        throw SetupError(String(localized: "ส่งข้อมูลไม่สำเร็จ (\(http.statusCode))"))
    }

    /// Reports kept on the phone that have not gone out yet.
    static func pending() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "zip" && isValidName($0.deletingPathExtension().lastPathComponent) }
    }

    /// Sends what waits; one Supabase has already is dropped too.
    @discardableResult
    static func sendPending() async -> Int {
        var sent = 0
        for file in pending() {
            guard let outcome = try? await upload(file) else { continue }
            try? FileManager.default.removeItem(at: file)
            if outcome == .sent { sent += 1 }
        }
        return sent
    }

    /// Documents/DashReports/<name>.zip holding `files`, zipped by the system: a folder read
    /// "for uploading" comes back as a .zip.
    static func pack(name: String, files: [String: Data]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (file, data) in files {
            try data.write(to: folder.appendingPathComponent(file))
        }
        var zipped: URL?
        var copyError: Error?
        var coordinationError: NSError?
        let destination = self.folder.appendingPathComponent(name + ".zip")
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zip in
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: zip, to: destination)
                zipped = destination
            } catch {
                copyError = error
            }
        }
        if let error = (coordinationError as Error?) ?? copyError { throw error }
        guard let zipped else { throw SetupError(String(localized: "รวมไฟล์ไม่สำเร็จ")) }
        return zipped
    }

    /// A short random part for names that must not collide between riders.
    static func uniquePart() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }
}

extension DashModel {
    /// The model in report names: letters, digits and dashes ("368G ETC (2026)" → 368G-ETC-2026).
    var reportKey: String {
        id.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .joined(separator: "-")
    }

    /// The report of one dashboard-program build, by the md5 of /usr/bin/Launcher.
    func reportName(build md5: String?) -> String {
        if let md5, md5.count == 32, md5.allSatisfy(\.isHexDigit) { return "\(reportKey)-fw-\(md5.lowercased())" }
        return "\(reportKey)-\(DashReports.uniquePart())"
    }
}
