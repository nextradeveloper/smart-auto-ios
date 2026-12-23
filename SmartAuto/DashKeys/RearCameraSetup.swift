import Foundation

/// The rear camera on the dash while a turn signal is on, through zt_cam: a small program this app
/// installs next to zt_keyd (bundled in ztkeyd/, built and tested in the Zontes project's
/// tools/zt_cam). It follows zt_keyd's TURN lines and asks the dash's own camera program to show
/// or hide the picture. zt_dvr.so, loaded into that program, makes the picture a mirrored box in
/// the middle of the screen, over any theme; the recordings are not touched.
enum RearCamera {
    private static let installedKey = "rearCameraInstalled"

    static var isInstalled: Bool {
        get { UserDefaults.standard.bool(forKey: installedKey) }
        set { UserDefaults.standard.set(newValue, forKey: installedKey) }
    }

    static let directory = "/tmp/ztcam"
    static let script = "/tmp/ztcam/ztcam_setup.sh"
    /// The first zt_keyd that reports the turn signals.
    static let requiredKeyd = 8

    /// The files sent to the dash, in order.
    static func files(from bundle: Bundle = .main) throws -> [(name: String, data: Data)] {
        let binary = try HandlebarKeysPayload.file("zt_cam", in: bundle)
        let library = try HandlebarKeysPayload.file("zt_dvr.so", in: bundle)
        let initScript = try HandlebarKeysPayload.file("S98ztcam", in: bundle)
        let sums = "\(ClusterShell.md5(binary))  zt_cam\n\(ClusterShell.md5(library))  zt_dvr.so\n"
            + "\(ClusterShell.md5(initScript))  S98ztcam\n"
        return [("zt_cam", binary), ("zt_dvr.so", library), ("S98ztcam", initScript),
                ("ztcam_setup.sh", try HandlebarKeysPayload.file("ztcam_setup.sh", in: bundle)),
                ("md5.txt", Data(sums.utf8))]
    }
}

/// What the rider saw during the try. Only a picture that is there and reads like a mirror (left
/// of the bike on the left) may be installed.
struct RearCameraAnswers: Equatable {
    enum Question: String, CaseIterable { case seen, sides }

    private(set) var given: [Question: Bool] = [:]

    var asking: Question? {
        if given[.seen] == false { return nil }   // nothing more to say of it
        return Question.allCases.first { given[$0] == nil }
    }

    var isGood: Bool { Question.allCases.allSatisfy { given[$0] == true } }

    mutating func answer(_ good: Bool) {
        if let asking { given[asking] = good }
    }

    /// For the report: `seen yes`, `sides -`.
    var text: String {
        Question.allCases.map { question in
            "\(question.rawValue) \(given[question].map { $0 ? "yes" : "no" } ?? "-")\n"
        }.joined()
    }
}

/// Drives ztcam_setup.sh on the dash: `try` shows the camera for 8 s from memory and installs
/// nothing; `install` comes only after the rider's answers and their explicit go-ahead.
@MainActor
final class RearCameraSetup: ObservableObject {
    enum Phase: Hashable {
        case intro
        case trying
        case asking(RearCameraAnswers.Question)
        case usable        // the answers are good; waiting for "install"
        case notYet        // nothing installed: offer to send the check
        case noCamera
        case needsUpdate   // zt_keyd on the dash is too old to report the turn signals
        case installing
        case installed
        case removing
        case removed
        case failed(String)
    }

    @Published private(set) var phase: Phase = .intro
    @Published private(set) var steps: [HandlebarKeysSetup.Step] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var report: HandlebarKeysSetup.PortCheck = .idle

    private var answers = RearCameraAnswers()
    /// What the script said of the try, for the report.
    private var tryOutput = ""
    private var packed: URL?
    private var retry: (() -> Void)?
    private var keys: DashKeyClient?
    private var keydVersion: Int?
    private var keydStatus: DashKeyStatus?

    nonisolated init() {}

    var isWorking: Bool { [.trying, .installing, .removing].contains(phase) }

    var activeStep: String? {
        (steps.first { $0.state == .running } ?? steps.last { $0.state == .done })?.id
    }

    func close() {
        keys?.stop()
        keys = nil
    }

    func tryAgain() { retry?() }

    func startOver() { phase = .intro }

    // MARK: Try

    func tryPicture() {
        begin(.trying, retry: { [weak self] in self?.tryPicture() }, last: Self.step("show", String(localized: "แสดงภาพ 8 วินาที")))
        answers = RearCameraAnswers()
        tryOutput = ""
        report = .idle
        packed = nil
        Task {
            do {
                guard let out = try await runScript("try", step: "show") else { return }
                tryOutput = out
                switch HandlebarKeysSetup.verdict(out) {
                case "OK try":
                    ask()
                case "FAIL nocamera":
                    phase = .noCamera
                case "FAIL noanswer", "FAIL nopicture", "FAIL nodraw", "FAIL nohook", "FAIL nostart", "FAIL ended",
                     "FAIL startscript":
                    // the script put the dash back as it was
                    phase = .notYet
                default:
                    throw Self.failure(out, String(localized: "แสดงภาพไม่สำเร็จ ลองอีกครั้ง"))
                }
            } catch {
                fail(error)
            }
        }
    }

    func answer(_ good: Bool) {
        answers.answer(good)
        ask()
    }

    private func ask() {
        if let question = answers.asking {
            phase = .asking(question)
        } else {
            phase = answers.isGood ? .usable : .notYet
        }
    }

    // MARK: Install and remove

    func install() {
        guard answers.isGood else { return }
        begin(.installing, retry: { [weak self] in self?.install() }, last: Self.step("install", String(localized: "ติดตั้งและเปิดใช้งาน")))
        Task {
            do {
                guard let out = try await runScript("install", step: "install") else { return }
                // the script leaves nothing installed when it fails
                guard HandlebarKeysSetup.verdict(out) == "OK install" else {
                    throw Self.failure(out, String(localized: "ติดตั้งไม่สำเร็จ จอยังเหมือนเดิม"))
                }
                RearCamera.isInstalled = true
                await finish(.installed)
            } catch {
                fail(error)
            }
        }
    }

    func remove() {
        phase = .removing
        retry = { [weak self] in self?.remove() }
        progress = 0
        steps = [Self.step("connect", String(localized: "เชื่อมต่อจอ")), Self.step("remove", String(localized: "ถอนกล้องหลัง"))]
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.4
                try await perform("remove") { try Self.remove(with: shell) }
                await finish(.removed)
            } catch {
                fail(error)
            }
        }
    }

    /// Takes zt_cam off the dash, whether it is there or not.
    nonisolated static func remove(with shell: ClusterShell) throws {
        let script = try HandlebarKeysPayload.file("ztcam_setup.sh")
        _ = try shell.sh("mkdir -p \(RearCamera.directory)")
        try shell.put(script, to: RearCamera.script)
        let out = try shell.run("sh \(RearCamera.script) remove; rm -rf \(RearCamera.directory)", timeout: 60).output
        guard HandlebarKeysSetup.verdict(out) == "OK remove" else {
            throw failure(out, String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
        }
        RearCamera.isInstalled = false
    }

    // MARK: Report

    /// The try, the answers and the dash's camera program, sent to the team as
    /// `<model>-cam-<id>.zip` (or kept until the phone has internet).
    func sendReport() {
        guard report == .idle || report == .kept else { return }
        report = .working
        let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let model = DashModel.saved
        let text = "model \(model?.id ?? "?")\napp \(app)\nztkeyd \(keydVersion ?? 0)\n\(answers.text)\n\(tryOutput)\n"
        Task {
            if packed == nil {
                var files = ["camera.txt": Data(text.utf8)]
                if let program = try? await HandlebarKeysSetup.offMain({ try Self.cameraProgram() }) {
                    files["DVR"] = program
                }
                let name = "\(model?.reportKey ?? "unknown")-cam-\(DashReports.uniquePart())"
                packed = try? DashReports.pack(name: name, files: files)
            }
            guard let file = packed else {
                report = .idle
                return
            }
            if (try? await DashReports.upload(file)) != nil {
                try? FileManager.default.removeItem(at: file)
                packed = nil
                report = .sent
            } else {
                report = .kept
            }
        }
    }

    /// /usr/bin/DVR (under 1 MB on the 368G): how it draws the picture is what the team needs.
    private nonisolated static func cameraProgram() throws -> Data {
        let shell = try HandlebarKeysSetup.connectToDash()
        defer { shell.close() }
        let path = "/usr/bin/DVR"
        let count = try shell.sh("wc -c < \(path)").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let size = Int(count), size > 0, size < 8 << 20 else { throw URLError(.cannotOpenFile) }
        var data = Data()
        while data.count < size {
            let part = try shell.read(path, block: data.count / 65536, count: 8)
            guard !part.isEmpty else { throw URLError(.cannotOpenFile) }
            data.append(part)
        }
        return data
    }

    // MARK: Steps

    private static func step(_ id: String, _ title: String) -> HandlebarKeysSetup.Step {
        HandlebarKeysSetup.Step(id: id, title: title)
    }

    private func begin(_ phase: Phase, retry: @escaping () -> Void, last: HandlebarKeysSetup.Step) {
        self.phase = phase
        self.retry = retry
        progress = 0
        steps = [Self.step("connect", String(localized: "เชื่อมต่อจอ")),
                 Self.step("upload", String(localized: "ส่งไฟล์ไปที่จอ")), last]
    }

    /// Connects, checks zt_keyd reports the turn signals, sends the files and runs one command of
    /// the script. Nil when zt_keyd must be updated first (the phase says so).
    private func runScript(_ command: String, step: String) async throws -> String? {
        let files = try RearCamera.files()
        let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
        defer { shell.close() }
        mark("connect", .running)
        do {
            guard try await dashReportsTurns() else {
                phase = .needsUpdate
                return nil
            }
        } catch {
            mark("connect", .failed)
            throw error
        }
        mark("connect", .done)
        progress = 0.2
        try await perform("upload") {
            _ = try shell.sh("rm -rf \(RearCamera.directory) && mkdir -p \(RearCamera.directory)")
            let total = Double(files.reduce(0) { $0 + $1.data.count })
            var sent = 0.0
            for (name, data) in files {
                let before = sent
                try shell.put(data, to: "\(RearCamera.directory)/\(name)") { fraction in
                    let done = 0.2 + 0.5 * (before + fraction * Double(data.count)) / total
                    Task { @MainActor [weak self] in self?.progress = done }
                }
                sent += Double(data.count)
            }
        }
        progress = 0.7
        return try await perform(step) {
            try shell.run("sh \(RearCamera.script) \(command); rm -rf \(RearCamera.directory)", timeout: 120).output
        }
    }

    /// Whether zt_keyd on the dash is reading and new enough to report the turn signals.
    private func dashReportsTurns() async throws -> Bool {
        keydVersion = nil
        keydStatus = nil
        let client = DashKeyClient()
        client.onMessage = { [weak self] message in
            switch message {
            case let .hello(version): self?.keydVersion = version
            case let .status(status): self?.keydStatus = status
            default: break
            }
        }
        client.start()
        keys = client
        defer { close() }
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let version = keydVersion, version < RearCamera.requiredKeyd { return false }
            if keydStatus == .ready { return true }
            if keydStatus == .unsupported { throw SetupError(String(localized: "จอรุ่นนี้อ่านปุ่มไม่ได้")) }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw SetupError(String(localized: "ติดตั้งแล้วแต่ยังไม่ได้สัญญาณปุ่มจากจอ"))
    }

    private func perform<T>(_ id: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        mark(id, .running)
        do {
            let value = try await HandlebarKeysSetup.offMain(body)
            mark(id, .done)
            return value
        } catch {
            mark(id, .failed)
            throw error
        }
    }

    private func mark(_ id: String, _ state: HandlebarKeysSetup.StepState) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].state = state
    }

    private func finish(_ phase: Phase) async {
        progress = 1
        try? await Task.sleep(nanoseconds: 500_000_000)   // let the ring finish
        self.phase = phase
    }

    private func fail(_ error: Error) {
        phase = .failed(error.localizedDescription)
    }

    /// What the rider is told when the script fails; its own reason goes to the log for the team.
    private nonisolated static func failure(_ output: String, _ message: String) -> SetupError {
        EventLog.record("DASH", "Rear camera: \(HandlebarKeysSetup.verdict(output))")
        return SetupError(message)
    }
}
