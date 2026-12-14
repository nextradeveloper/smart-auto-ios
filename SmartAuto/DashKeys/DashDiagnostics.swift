import Foundation
import Network

enum DashReadFailure: String, Error {
    case versionUnavailable, programUnavailable, unexpectedFormat, invalidManifest, tooLarge, incomplete
}

/// Only app and dash compatibility data. No network names, addresses, ride log or vehicle ID.
struct DashDiagnostics: Encodable {
    let schema = DashReports.schema
    /// A new random value for each submission, never a device or owner identifier.
    let reportID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let model: String
    let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    let phoneOS = ProcessInfo.processInfo.operatingSystemVersionString
    let bundledSender = DashKeyClient.currentVersion
    let senderPort = HandlebarKeys.port
    var senderState = "not_checked"
    var senderVersion: Int?
    var buttonSourceModel: String?
    var buttonSourceVersion: Int?
    var controlLayout: UInt16?
    var senderIssue: String?
    var launcherMD5: String?
    var lastCheck: String?
    var connectionMS: Int?
    var wifiAction: String?
    var failedStep: String?
    var failure: String?
    var easyConnLinked = false
    var buttonTestCount: Int?
    var buttonTrial: DashButtonTrial?
    var priorButtons: [ButtonCode]?
    var elapsedMS: [String: Int] = [:]
    var senderHistory: [SenderEvent] = []
    var systemInfo: String?
    var programProgress: Int?
    var readWarnings: [String] = []

    struct ButtonCode: Encodable {
        let code: Int
        let type: Int
    }
    struct SenderEvent: Encodable {
        let ms: Int
        let state: String
    }

    init(model: DashModel) { self.model = model.reportKey }

    var fullKey: String { "\(model)-r\(schema)-\(reportID)" }
    var diagnosticKey: String { "\(model)-diag-r\(schema)-\(reportID)" }

    static func reason(_ error: Error) -> String {
        switch error {
        case let failure as ClusterShell.Failure: return failure.diagnostic
        case let failure as DashSetupWiFi.Failure: return failure.rawValue
        case let failure as DashWiFi.SetupJoinError: return "hotspot_code=\(failure.code)"
        case let failure as DashReadFailure: return failure.rawValue
        case is CancellationError: return "cancelled"
        default: return "error_code=\((error as NSError).code)"
        }
    }

    /// A survey can finish before the sender's watchdog. Don't imply a final verdict.
    var snapshot: Self {
        var result = self
        if senderState == "connecting" { result.senderState = "unconfirmed" }
        return result
    }

    func guidance(for error: Error) -> String {
        if easyConnLinked, failedStep == "connect", let failure = error as? ClusterShell.Failure {
            switch failure {
            case .network(.posix(.ECONNREFUSED)), .connectTimeout(.some(.posix(.ECONNREFUSED))):
                return String(localized: "เชื่อมต่อภาพได้ แต่จอปฏิเสธการอ่านข้อมูล")
            default: break
            }
        }
        return error.localizedDescription
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }
}

/// Observe the app's own sender protocol on the selected dash in parallel with collection.
/// Only the greeting, status and transport error go into the report.
@MainActor
final class DashReportObservation {
    private var client: DashKeyClient?
    var report: DashDiagnostics

    private let startTime = ProcessInfo.processInfo.systemUptime

    init(model: DashModel, trial: DashButtonTrial? = nil) {
        report = DashDiagnostics(model: model)
        let session = BikeDataStore.shared.forwardedButtons
        report.easyConnLinked = session.connected
        report.buttonTrial = trial
        if let trial, !trial.steps.isEmpty {
            report.buttonTestCount = trial.easyConnCount
        } else if session.tested {
            report.buttonTestCount = session.presses
            report.priorButtons = session.buttons.map { .init(code: $0.code, type: $0.type) }
        }
    }

    private func record(_ state: String) {
        guard report.senderHistory.count < 24 else { return }
        let ms = Int((ProcessInfo.processInfo.systemUptime - startTime) * 1000)
        report.senderHistory.append(.init(ms: ms, state: state))
    }

    func start(host: String) {
        let client = DashKeyClient(host: host, reconnect: false, allowButtons: true)
        report.senderState = "connecting"
        record("connecting")
        client.onMessage = { [weak self] message in
            switch message {
            case let .controls(model, layout):
                self?.report.buttonSourceModel = model
                self?.report.buttonSourceVersion = 1
                self?.report.controlLayout = layout
                self?.report.senderState = "greeting"
                self?.record("controls")
            case let .buttons(version, model):
                self?.report.controlLayout = nil
                self?.report.buttonSourceModel = model
                self?.report.buttonSourceVersion = version
                self?.report.senderState = "greeting"
                self?.record("buttons")
            case let .hello(version):
                self?.report.buttonSourceModel = nil
                self?.report.buttonSourceVersion = nil
                self?.report.controlLayout = nil
                self?.report.senderVersion = version
                self?.report.senderState = "greeting"
                self?.record("greeting")
            case let .status(status):
                guard let self else { return }
                let mismatch = self.report.buttonSourceModel.map { $0 != self.report.model } ?? false
                self.report.senderState = mismatch ? "model_mismatch" : status.rawValue
                self.record(self.report.senderState)
            default: break
            }
        }
        client.onIssue = { [weak self] issue in
            self?.report.senderIssue = issue
            self?.record(issue ?? "recovered")
        }
        self.client = client
        client.start()
    }

    func stop() {
        client?.stop()
        client = nil
    }
}
