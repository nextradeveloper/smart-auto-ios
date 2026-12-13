import Foundation
import Network

/// Only app and dash compatibility data. No network names, addresses, ride log or vehicle ID.
struct DashDiagnostics: Encodable {
    let schema = DashReports.schema
    let model: String
    let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    let phoneOS = ProcessInfo.processInfo.operatingSystemVersionString
    let bundledSender = DashKeyClient.currentVersion
    let senderPort = HandlebarKeys.port
    var senderState = "not_checked"
    var senderVersion: Int?
    var senderIssue: String?
    var launcherMD5: String?
    var lastCheck: String?
    var connectionMS: Int?
    var wifiAction: String?
    var failedStep: String?
    var failure: String?
    var easyConnLinked = false
    var buttonTestCount: Int?

    init(model: DashModel) { self.model = model.reportKey }

    var diagnosticKey: String {
        let number = Int(build) ?? 0
        let reason = "\(failedStep ?? "unknown")\(failure ?? "")"
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(64)
        return "\(model)-diag-r\(schema)-\(number)-\(reason)"
    }

    static func reason(_ error: Error) -> String {
        switch error {
        case let failure as ClusterShell.Failure: return failure.diagnostic
        case let failure as DashSetupWiFi.Failure: return failure.rawValue
        case let failure as DashWiFi.SetupJoinError: return "hotspot_code=\(failure.code)"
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
                return String(localized: "ขณะเริ่มตรวจ แอปเชื่อมต่อ EasyConn ได้ แต่จอปฏิเสธการเชื่อมต่อเพื่อเก็บข้อมูล แตะ “ส่งเฉพาะผลตรวจให้ทีม” ได้เลย")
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

    init(model: DashModel) {
        report = DashDiagnostics(model: model)
        let session = BikeDataStore.shared.forwardedButtons
        report.easyConnLinked = session.connected
        report.buttonTestCount = session.tested ? session.presses : nil
    }

    func start(host: String) {
        let client = DashKeyClient(host: host, reconnect: false)
        report.senderState = "connecting"
        client.onMessage = { [weak self] message in
            switch message {
            case let .hello(version):
                self?.report.senderVersion = version
                self?.report.senderState = "greeting"
            case let .status(status): self?.report.senderState = status.rawValue
            default: break
            }
        }
        client.onIssue = { [weak self] issue in self?.report.senderIssue = issue }
        self.client = client
        client.start()
    }

    func stop() {
        client?.stop()
        client = nil
    }
}
