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

/// Offline compatibility with saved files from earlier releases. Local pairing
/// never reads, queues, recovers or uploads a report.
enum DashReports {
    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashReports", isDirectory: true)
    }

    static let schema = 3

    /// Staging stays outside the upload queue until the final report exists.
    static func staging(in folder: URL) -> URL {
        folder.appendingPathComponent("InProgress", isDirectory: true)
    }

    /// Explicit recovery for legacy archives only.
    static func recoverInterrupted(in folder: URL = DashReports.folder) {
        let files = FileManager.default
        guard let drafts = try? files.contentsOfDirectory(at: staging(in: folder), includingPropertiesForKeys: nil),
              let queued = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let completed = Set(queued.compactMap { Report(file: $0)?.key })
        for draft in drafts {
            guard let report = Report(file: draft), report.key.contains("-diag-r3-") else { continue }
            let full = report.key.replacingOccurrences(of: "-diag-r3-", with: "-r3-")
            if completed.contains(full) || completed.contains(report.key) {
                try? files.removeItem(at: draft)
            } else {
                try? files.moveItem(at: draft, to: folder.appendingPathComponent(draft.lastPathComponent))
            }
        }
    }

    /// Build 143 could queue or upload a 368G ETC report under the V2 label.
    static func canonicalKey(_ key: String) -> String {
        let legacy = "368G-V2"
        guard key == legacy || key.hasPrefix(legacy + "-") else { return key }
        return "\(DashModel.g368ETC.reportKey)\(key.dropFirst(legacy.count))"
    }

    struct Report {
        let file: URL
        let model: DashModel
        let key: String

        /// Keep pre-upgrade reports deliverable without assigning them a guessed version.
        init?(file: URL) {
            guard file.pathExtension == "zip" else { return nil }
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("dash-"), name.count > 21,
                  String(name.suffix(16)).range(of: #"^-[0-9]{8}-[0-9]{6}$"#, options: .regularExpression) != nil
            else { return nil }
            let key = DashReports.canonicalKey(String(name.dropFirst(5).dropLast(16)))
            let session = key.components(separatedBy: "-r3-")
            if session.count > 1 {
                guard session.count == 2, session[1].range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil,
                      let model = DashModel.all.first(where: { session[0] == $0.reportKey || session[0] == $0.reportKey + "-diag" })
                else { return nil }
                self.model = model
                self.file = file
                self.key = key
                return
            }
            let diagnostic = key.components(separatedBy: "-diag-r2-")
            if diagnostic.count == 2 {
                guard let model = DashModel.all.first(where: { $0.reportKey == diagnostic[0] }),
                      diagnostic[1].range(of: #"^[0-9]+-[A-Za-z0-9]{1,64}$"#, options: .regularExpression) != nil
                else { return nil }
                self.model = model
                self.file = file
                self.key = key
                return
            }
            let versioned = key.hasSuffix("-r2")
            let parts = (versioned ? String(key.dropLast(3)) : key).components(separatedBy: "-fw-")
            guard let model = DashModel.all.first(where: { $0.reportKey == parts[0] }) else { return nil }
            if parts.count == 1 && !versioned {
                self.key = model.reportKey
            } else if parts.count == 2, let variant = DashVariant(model: model, checksum: parts[1]) {
                self.key = versioned ? variant.reportKey + "-r2" : variant.reportKey
            } else { return nil }
            self.model = model
            self.file = file
        }
    }

    static func pending() -> [Report] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap(Report.init(file:))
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
