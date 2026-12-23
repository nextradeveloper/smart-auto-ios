import Foundation

/// The rear camera on the dash while a turn signal is on (bundled in ztkeyd/, built and tested in
/// the Zontes project's tools/zt_cam). zt_dvr.so, loaded into the dash's own camera program, draws
/// the rear picture as a mirrored box in the middle of the screen, over any theme, while zt_cam
/// says so; zt_cam follows zt_keyd's TURN lines. The recordings are not touched.
enum RearCamera {
    private static let installedKey = "rearCameraInstalled"
    private static let sumsKey = "rearCameraSums"

    static var isInstalled: Bool { UserDefaults.standard.bool(forKey: installedKey) }

    /// Whether the dash has other files than this app brings. Builds up to 166 did not note
    /// theirs; those could not draw over every theme.
    static var isOutdated: Bool { isInstalled && UserDefaults.standard.string(forKey: sumsKey) != sums }

    /// Notes that this app's files are on the dash, or that none are.
    static func note(installed: Bool) {
        UserDefaults.standard.set(installed, forKey: installedKey)
        UserDefaults.standard.set(installed ? sums : nil, forKey: sumsKey)
    }

    /// The md5.txt of this app's files.
    private static let sums: String? = {
        guard let list = try? files().last?.data else { return nil }
        return String(decoding: list, as: UTF8.self)
    }()

    static let program = "/usr/bin/zt_cam"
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
        case checking      // an installed camera: what the dash says of it goes to the team
        case checked
        case removing
        case removed
        case failed(String)
    }

    @Published private(set) var phase: Phase = .intro
    @Published private(set) var steps: [HandlebarKeysSetup.Step] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var report: HandlebarKeysSetup.PortCheck = .idle

    private var answers = RearCameraAnswers()
    /// What the script said, for the report.
    private var output = ""
    private var packed: URL?
    private var retry: (() -> Void)?
    private var keys: DashKeyClient?
    private var keydVersion: Int?
    private var keydStatus: DashKeyStatus?

    nonisolated init() {}

    var isWorking: Bool { [.trying, .installing, .checking, .removing].contains(phase) }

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
        output = ""
        report = .idle
        packed = nil
        Task {
            do {
                guard let out = try await runScript("try", step: "show") else { return }
                output = out
                switch HandlebarKeysSetup.verdict(out) {
                case "OK try":
                    ask()
                case "FAIL nocamera":
                    phase = .noCamera
                case "FAIL startscript", "FAIL nostart", "FAIL nohook", "FAIL ended", "FAIL nopicture", "FAIL nodraw",
                     "FAIL zt_cam does not run on this cluster":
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
                RearCamera.note(installed: true)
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
        let out = try run("remove", with: shell)
        guard HandlebarKeysSetup.verdict(out) == "OK remove" else {
            throw failure(out, String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
        }
        RearCamera.note(installed: false)
    }

    /// Runs a command of the script that needs no other file.
    private nonisolated static func run(_ command: String, with shell: ClusterShell) throws -> String {
        let script = try HandlebarKeysPayload.file("ztcam_setup.sh")
        _ = try shell.sh("mkdir -p \(RearCamera.directory)")
        try shell.put(script, to: RearCamera.script)
        return try shell.run("sh \(RearCamera.script) \(command); rm -rf \(RearCamera.directory)", timeout: 60).output
    }

    // MARK: Report

    /// An installed camera: its files, the signals it heard and the boxes it drew, to the team.
    func check() {
        phase = .checking
        retry = { [weak self] in self?.check() }
        progress = 0
        steps = [Self.step("connect", String(localized: "เชื่อมต่อจอ")), Self.step("check", String(localized: "ตรวจกล้องหลัง")),
                 Self.step("send", String(localized: "ส่งผลตรวจให้ทีม"))]
        answers = RearCameraAnswers()
        output = ""
        report = .idle
        packed = nil
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.3
                let out = try await perform("check") { try Self.run("status", with: shell) }
                guard HandlebarKeysSetup.verdict(out) == "OK status" else {
                    throw Self.failure(out, String(localized: "ตรวจจอไม่สำเร็จ ลองอีกครั้ง"))
                }
                // gone from the dash (new dash software): it can be installed again
                if out.contains("none \(RearCamera.program)") { RearCamera.note(installed: false) }
                output = out
                progress = 0.6
                mark("send", .running)
                report = .working
                await send()
                mark("send", report == .sent ? .done : .failed)
                guard report != .idle else { throw SetupError(String(localized: "รวมไฟล์ไม่สำเร็จ")) }
                await finish(.checked)
            } catch {
                fail(error)
            }
        }
    }

    /// The try and the answers, or the check of an installed camera, sent to the team as
    /// `<model>-cam-<id>.zip` (or kept until the phone has internet).
    func sendReport() {
        guard report == .idle || report == .kept else { return }
        report = .working
        Task { await send() }
    }

    /// Leaves `report` as `.sent`, `.kept`, or `.idle` when there is no file to send.
    private func send() async {
        if packed == nil {
            let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            let model = DashModel.saved
            let keyd = keydVersion.map { "\($0)" } ?? "-"
            let text = "model \(model?.id ?? "?")\napp \(app)\nztkeyd \(keyd)\n\(answers.text)\n\(output)\n"
            var files = ["camera.txt": Data(text.utf8)]
            if phase != .checking, !output.contains(Self.knownProgram),
               let program = try? await HandlebarKeysSetup.offMain({ try Self.cameraProgram() }) {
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

    /// The md5 of the camera program the team has (368G).
    private static let knownProgram = "ce9d32abc441480fca08dd97ac63b703"

    /// Another /usr/bin/DVR (under 1 MB on the 368G): the team tests the box with it.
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
