import Foundation

/// Our Supabase project: the Thai line-up's pictures and the riders' dash reports. The app uses
/// only the publishable key; what it may do is set by the project's policies
/// (supabase/dash_reports.sql).
enum SupabaseProject {
    static let url = URL(string: "https://hhoccgagqcqzxxajncqw.supabase.co")!
    static let publishableKey = "sb_publishable_KWhL71r9eRjYwF2dJMYt9A_xJoQ_UsG"

    static func request(_ path: String, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url.appendingPathComponent(path), timeoutInterval: 60)
        request.httpMethod = method
        request.setValue(publishableKey, forHTTPHeaderField: "apikey")
        return request
    }
}

/// Dash reports in Supabase Storage (bucket dash-reports): one per model, the first one sent.
/// A report that could not be sent (the phone had no internet on the bike's Wi-Fi) waits in
/// Documents/DashReports until it is.
enum DashReports {
    enum Outcome: Equatable {
        case sent
        /// Another rider's report of this model got there first.
        case alreadyHave
    }

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashReports", isDirectory: true)
    }

    /// The models a report is in for, by `DashModel.reportKey`.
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

    static func upload(_ file: URL, model: DashModel) async throws -> Outcome {
        var request = SupabaseProject.request("storage/v1/object/dash-reports/\(model.reportKey).zip", method: "POST")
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

    /// Reports kept on the phone that have not gone out yet, with the model each is for.
    static func pending() -> [(file: URL, model: DashModel)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // dash-<reportKey>-yyyyMMdd-HHmmss.zip
        return files.filter { $0.pathExtension == "zip" }.compactMap { file in
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("dash-"), name.count > 5 + 16 else { return nil }
            let key = String(name.dropFirst(5).dropLast(16))
            return DashModel.all.first { $0.reportKey == key }.map { (file, $0) }
        }
    }

    /// Sends what waits; a report Supabase already has for that model is dropped too.
    @discardableResult
    static func sendPending() async -> Int {
        var sent = 0
        for (file, model) in pending() {
            guard let outcome = try? await upload(file, model: model) else { continue }
            try? FileManager.default.removeItem(at: file)
            if outcome == .sent { sent += 1 }
        }
        return sent
    }
}

extension DashModel {
    /// The report's name in Supabase: letters, digits and dashes ("368G ETC (2026)" → 368G-ETC-2026).
    var reportKey: String {
        id.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .joined(separator: "-")
    }
}
