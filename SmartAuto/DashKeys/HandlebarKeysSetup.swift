import Foundation

/// What the app puts on the dash, from its bundle (ztkeyd/, a folder reference).
struct HandlebarKeysPayload {
    let binary: Data
    let initScript: Data
    let setupScript: Data
    /// The newest signed zt_keyd profile file (DashConfig): the app's own or a newer one from
    /// Supabase. zt_keyd reads it first and falls back to the builds it was made with.
    var profiles: Data? = nil

    static func file(_ name: String, in bundle: Bundle = .main) throws -> Data {
        guard let url = bundle.url(forResource: name, withExtension: nil, subdirectory: "ztkeyd") else {
            throw SetupError(String(localized: "แอปนี้ไม่มีไฟล์ตัวส่งปุ่ม (\(name))"))
        }
        return try Data(contentsOf: url)
    }

    static func load(from bundle: Bundle = .main) throws -> HandlebarKeysPayload {
        HandlebarKeysPayload(binary: try file("zt_keyd", in: bundle), initScript: try file("S97ztkeyd", in: bundle),
                             setupScript: try file("ztkeyd_setup.sh", in: bundle), profiles: DashConfig.profiles?.file)
    }

    /// md5.txt: ztkeyd_setup.sh refuses to install files that do not match it.
    var checksums: Data {
        var lines = "\(ClusterShell.md5(binary))  zt_keyd\n\(ClusterShell.md5(initScript))  S97ztkeyd\n"
        if let profiles { lines += "\(ClusterShell.md5(profiles))  zt_keyd.prof\n" }
        return Data(lines.utf8)
    }

    /// The files sent to the dash, in order.
    var files: [(name: String, data: Data)] {
        var files: [(name: String, data: Data)] = [("zt_keyd", binary), ("S97ztkeyd", initScript),
                                                   ("ztkeyd_setup.sh", setupScript)]
        if let profiles { files.append(("zt_keyd.prof", profiles)) }
        files.append(("md5.txt", checksums))
        return files
    }
}

struct SetupError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Where the installer works on the dash: /tmp is memory there, gone at the next key-off.
private enum DashPaths {
    static let directory = "/tmp/ztkeyd"
    static let script = "/tmp/ztkeyd/ztkeyd_setup.sh"
}

enum HandlebarSetupEntry: String, Identifiable {
    case setup, test, remove
    var id: String { rawValue }
}

/// Drives ztkeyd_setup.sh on the dash over telnet: check, backup, install; or remove, which
/// deletes exactly what install added. Nothing is written to the dash before the backup, and
/// install is the rider's explicit go-ahead.
@MainActor
final class HandlebarKeysSetup: ObservableObject {
    enum Phase: Hashable {
        case chooseModel   // which bike (every model is checked live; this sets the words)
        case intro
        case preparing     // connect, upload to /tmp, check the model, back up
        case backedUp      // nothing changed yet; waiting for "install"
        case installing
        case tryIt
        case unsupported   // a dashboard program zt_keyd does not know: offer to report it
        case closed        // the dash refused the installer's telnet: offer to report its ports
        case failed(String)
        case removing
        case removed
    }

    enum StepState { case waiting, running, done, failed }

    /// The port check of a dash that refused the installer (DashPorts), sent to the team.
    enum PortCheck: Equatable { case idle, working, sent, kept }

    struct Step: Identifiable, Equatable {
        let id: String
        let title: String
        var state: StepState = .waiting
    }

    struct Backup: Equatable {
        let fileURL: URL
        let entries: Int
    }

    struct RemovalNote: Hashable {
        enum Kind { case gone, changed }
        let kind: Kind
        let path: String
    }

    @Published private(set) var phase: Phase = .intro
    @Published private(set) var steps: [Step] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var backup: Backup?
    @Published private(set) var link: DashKeyClient.Link = .offline
    @Published private(set) var lastKey: HandlebarKey?
    /// The buttons byte of a press the app cannot name (a switch it does not know yet), so the
    /// rider can tell the team; nil once a known button is pressed.
    @Published private(set) var unknownRaw: UInt8?
    @Published private(set) var presses = 0   // changes with every press, for the animation
    @Published private(set) var dashModel: DashModel? = DashModel.saved
    @Published private(set) var portCheck: PortCheck = .idle
    /// The joystick check sent to the team (what the dash reports while the rider pushes it).
    @Published private(set) var keyCheck: PortCheck = .idle

    let entry: HandlebarSetupEntry
    private var shell: ClusterShell?
    private var keys: DashKeyClient?
    private var retry: (() -> Void)?
    /// What zt_keyd says during the button test, with the time, for the joystick check.
    private var heard: [String] = []
    private var heardSince = Date()
    /// The last value kept for each analog input (e.g. the ADC the ETC joystick may sit on).
    private var heardLevels: [String: Int] = [:]
    @Published private(set) var dashVersion: Int?
    private static let heardLimit = 6000

    /// Joystick bikes: the test asks for each way in turn, records what the dash reports, and the
    /// rider sends that to the team.
    var checksJoystick: Bool { dashModel?.pad == .joystick }
    @Published private(set) var lesson: JoystickLesson?
    /// The way that already has the signal just pushed.
    @Published private(set) var sameAs: HandlebarKey.Button?

    nonisolated init(entry: HandlebarSetupEntry) {
        self.entry = entry
    }

    var isWorking: Bool {
        phase == .preparing || phase == .installing || phase == .removing
    }

    var activeStep: Step? {
        steps.first { $0.state == .running } ?? steps.last { $0.state == .done }
    }

    func start() {
        switch entry {
        // an update of what is installed needs no new choice
        case .setup:
            phase = HandlebarKeys.isInstalled ? .intro : .chooseModel
        case .test: showButtonTest()
        case .remove: remove()
        }
    }

    /// Leaving the screen: stop listening, and leave nothing behind in /tmp if not installed.
    func close() {
        keys?.stop()
        keys = nil
        guard let shell else { return }
        self.shell = nil
        let installed = phase == .tryIt
        DispatchQueue.global(qos: .utility).async {
            if !installed { _ = try? shell.run("rm -rf \(DashPaths.directory)", timeout: 5) }
            shell.close()
        }
    }

    func tryAgain() { retry?() }

    func choose(_ model: DashModel) {
        dashModel = model
        DashModel.saved = model
        phase = .intro
    }

    func chooseAgain() { phase = .chooseModel }

    // MARK: Setup

    func prepare() {
        retry = { [weak self] in self?.prepare() }
        phase = .preparing
        progress = 0
        steps = [
            Step(id: "connect", title: String(localized: "เชื่อมต่อจอ")),
            Step(id: "upload", title: String(localized: "ส่งไฟล์ไปที่จอ")),
            Step(id: "check", title: String(localized: "ตรวจรุ่นจอ")),
            Step(id: "backup", title: String(localized: "สำรองข้อมูลระบบ")),
        ]
        Task {
            do {
                let payload = try HandlebarKeysPayload.load()
                let shell = try await perform("connect") { try Self.connectToDash() }
                self.shell = shell
                progress = 0.08
                try await perform("upload") {
                    try Self.upload(payload, with: shell) { fraction in
                        Task { @MainActor [weak self] in self?.progress = 0.08 + 0.67 * fraction }
                    }
                }
                let check = try await perform("check") { try shell.run("sh \(DashPaths.script) check", timeout: 60).output }
                switch Self.verdict(check) {
                case "OK check":
                    break
                case "FAIL unsupported":
                    phase = .unsupported
                    return
                case "FAIL starting":
                    throw SetupError(String(localized: "หน้าปัดยังเปิดไม่เสร็จ รอสักครู่แล้วลองอีกครั้ง"))
                default:
                    throw Self.failure(check, String(localized: "ตรวจรุ่นจอไม่สำเร็จ ลองอีกครั้ง"))
                }
                progress = 0.85
                let record = try await perform("backup") { try shell.run("sh \(DashPaths.script) backup", timeout: 120).output }
                guard Self.verdict(record) == "OK backup" else {
                    throw Self.failure(record, String(localized: "สำรองข้อมูลไม่สำเร็จ ลองอีกครั้ง"))
                }
                backup = try Self.save(record)
                progress = 1
                phase = .backedUp
            } catch let failure as ClusterShell.Failure {
                switch failure {
                // no way in on this dash: say so plainly and offer the port check
                case .refused, .passwordProtected: phase = .closed
                default: fail(failure)
                }
            } catch {
                fail(error)
            }
        }
    }

    /// Which ports the dash that refused the installer answers on, sent to the team (or kept
    /// on the phone until it has internet).
    func sendPortCheck() {
        guard portCheck == .idle || portCheck == .kept else { return }
        portCheck = .working
        let model = dashModel
        let host = HandlebarKeys.dashHost
        Task {
            let answers = (try? await Self.offMain { DashPorts.scan(host: host) }) ?? [:]
            let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            let text = "model \(model?.id ?? "?")\napp \(app)\nports \(DashPorts.summary(answers))\n"
            let name = "\(model?.reportKey ?? "unknown")-ports-\(DashReports.uniquePart())"
            guard let file = try? DashReports.pack(name: name, files: ["ports.txt": Data(text.utf8)]) else {
                portCheck = .idle
                return
            }
            if (try? await DashReports.upload(file)) != nil {
                try? FileManager.default.removeItem(at: file)
                portCheck = .sent
            } else {
                portCheck = .kept
            }
        }
    }

    func install() {
        guard let shell else { return prepare() }
        retry = { [weak self] in self?.prepare() }
        phase = .installing
        progress = 0
        steps = [
            Step(id: "install", title: String(localized: "ติดตั้งและเปิดใช้งาน")),
            Step(id: "verify", title: String(localized: "ตรวจว่าอ่านปุ่มได้")),
        ]
        Task {
            var installed = false
            do {
                let out = try await perform("install") { try shell.run("sh \(DashPaths.script) install", timeout: 120).output }
                // the script leaves nothing installed when it fails
                guard Self.verdict(out) == "OK install" else {
                    throw Self.failure(out, String(localized: "ติดตั้งไม่สำเร็จ จอยังเหมือนเดิม"))
                }
                installed = true
                HandlebarKeys.isInstalled = true
                progress = 0.5
                mark("verify", .running)
                try await waitUntilReading(seconds: 20)
                mark("verify", .done)
                progress = 1
                try? await Task.sleep(nanoseconds: 600_000_000)   // let the ring finish
                phase = .tryIt
            } catch {
                guard installed else { return fail(error) }
                // installed but not reading the buttons: put the dash back as it was
                let payload = try? HandlebarKeysPayload.load()
                let removed = (try? await Self.offMain {
                    // the rear camera and CarPlay on the dash follow zt_keyd: they go too
                    try? DashCarPlaySetup.remove(with: shell)
                    try? RearCameraSetup.remove(with: shell)
                    try shell.sh("mkdir -p \(DashPaths.directory)")
                    if let payload { try shell.put(payload.setupScript, to: DashPaths.script) }
                    return Self.verdict(try shell.run("sh \(DashPaths.script) remove", timeout: 60).output) == "OK remove"
                }) ?? false
                if removed { HandlebarKeys.isInstalled = false }
                let reason = error.localizedDescription
                fail(SetupError(removed
                    ? String(localized: "\(reason) จึงถอนออกและคืนค่าเดิมให้แล้ว")
                    : String(localized: "\(reason) และถอนออกไม่สำเร็จ ลองถอนอีกครั้งจากหน้าปุ่มแฮนด์")))
            }
        }
    }

    // MARK: Button test

    func showButtonTest() {
        phase = .tryIt
        listen()
        if !JoystickWays.saved.isComplete { teachJoystick() }
    }

    /// Asks for the four ways from the start, once the dash runs a zt_keyd that tells them apart.
    func teachJoystick() {
        guard phase == .tryIt, checksJoystick, dashReadsJoystick else { return }
        lesson = JoystickLesson()
        sameAs = nil
        if keyCheck == .sent { keyCheck = .idle }   // the new answers can be sent too
        noteAsking()
    }

    func skipWay() {
        lesson?.skip()
        sameAs = nil
        noteAsking()
    }

    private func noteAsking() {
        guard let lesson else { return }
        if let way = lesson.asking {
            note("ASK \(way.rawValue)")
        } else {
            note("ASKED \(lesson.ways.text)")
            if !lesson.ways.signals.isEmpty { JoystickWays.saved = lesson.ways }
        }
    }

    private func pushed(_ signal: Int, _ press: HandlebarKey.Press) {
        if let way = lesson?.asking {
            switch lesson?.hear(signal, at: ProcessInfo.processInfo.systemUptime) {
            case .learned:
                sameAs = nil
                lastKey = HandlebarKey(button: way, press: press)
                presses += 1
                noteAsking()
            case let .taken(other): sameAs = other
            default: break
            }
        } else if let key = JoystickWays.saved.key(signal, press) {
            lastKey = key
            unknownRaw = nil
            presses += 1
        }
    }

    private func listen() {
        guard keys == nil else { return }
        let client = DashKeyClient()
        client.onLink = { [weak self] in self?.link = $0 }
        client.onMessage = { [weak self] message in
            guard let self else { return }
            hear(message)
            switch message {
            case let .key(key):
                lastKey = key
                unknownRaw = nil
                presses += 1
            case let .joystick(signal, press):
                pushed(signal, press)
            case .hello where phase == .tryIt && lesson == nil && !JoystickWays.saved.isComplete:
                teachJoystick()
            case let .raw(value) where HandlebarKey.isUnknown(raw: value):
                unknownRaw = value
                EventLog.record("DASH", String(format: "Button test: unknown switch byte %02x", value))
            default:
                break
            }
        }
        if checksJoystick { client.watch(true) }
        heard = []
        heardLevels = [:]
        heardSince = Date()
        client.start()
        keys = client
    }

    private func hear(_ message: DashKeyMessage) {
        let line: String
        switch message {
        case let .hello(version): dashVersion = version; line = "ZTKEYD \(version)"
        case let .watch(text):
            guard Self.keepsInput(text, levels: &heardLevels) else { return }
            line = text
        case let .key(key): line = "KEY \(key.button.rawValue) \(key.press.rawValue)"
        case let .joystick(signal, press): line = "KEY J\(signal) \(press.rawValue)"
        case let .turn(turn): line = "TURN \(turn.rawValue)"
        case let .raw(value): line = String(format: "RAW %02x", value)
        case let .mode(mode): line = "MODE \(mode)"
        case let .status(status): line = "STATUS \(status.rawValue)"
        default: return
        }
        note(line)
    }

    private func note(_ line: String) {
        guard checksJoystick, heard.count < Self.heardLimit else { return }
        heard.append(String(format: "%7ld ", Int(Date().timeIntervalSince(heardSince) * 1000)) + line)
    }

    /// An ADC reports its level ~2000 times a second and filled the check in 3 s: an analog
    /// `INPUT <n> <type> <code> <value>` (EV_ABS 3, EV_MSC 4) is kept only when it moves by
    /// `levelStep` or more since the last kept one. Every other line is kept.
    nonisolated static let levelStep = 150

    nonisolated static func keepsInput(_ line: String, levels: inout [String: Int]) -> Bool {
        let words = line.split(separator: " ")
        guard words.count == 5, words[0] == "INPUT", words[2] == "3" || words[2] == "4",
              let value = Int(words[4]) else { return true }
        let key = words[1...3].joined(separator: " ")
        if let last = levels[key], abs(value - last) < levelStep { return false }
        levels[key] = value
        return true
    }

    /// Whether the dash runs a zt_keyd that can report the joystick (7 and later).
    var dashCanWatch: Bool { (dashVersion ?? 0) >= 7 }

    /// Whether the dash runs a zt_keyd that tells the joystick's ways apart (8 and later).
    var dashReadsJoystick: Bool { (dashVersion ?? 0) >= 8 }

    /// The button test's record, sent to the team as `<model>-keys-<id>.zip` (or kept until the
    /// phone has internet).
    func sendKeyCheck() {
        guard keyCheck == .idle || keyCheck == .kept, let model = dashModel else { return }
        keyCheck = .working
        let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let text = "model \(model.id)\napp \(app)\nztkeyd \(dashVersion ?? 0)\nways \(JoystickWays.saved.text)\nlines \(heard.count)\n\n"
            + heard.joined(separator: "\n") + "\n"
        EventLog.record("DASH", "Joystick check: \(heard.count) lines, zt_keyd \(dashVersion ?? 0)")
        let name = "\(model.reportKey)-keys-\(DashReports.uniquePart())"
        Task {
            guard let file = try? DashReports.pack(name: name, files: ["keys.txt": Data(text.utf8)]) else {
                keyCheck = .idle
                return
            }
            if (try? await DashReports.upload(file)) != nil {
                try? FileManager.default.removeItem(at: file)
                keyCheck = .sent
            } else {
                keyCheck = .kept
            }
        }
    }

    private func waitUntilReading(seconds: Double) async throws {
        listen()
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            switch link {
            case .connected(.ready):
                return
            case .connected(.unsupported):
                throw SetupError(String(localized: "จอรุ่นนี้อ่านปุ่มไม่ได้"))
            default:
                try await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        throw SetupError(String(localized: "ติดตั้งแล้วแต่ยังไม่ได้สัญญาณปุ่มจากจอ"))
    }

    // MARK: Remove

    func remove() {
        retry = { [weak self] in self?.remove() }
        phase = .removing
        progress = 0
        steps = [
            Step(id: "connect", title: String(localized: "เชื่อมต่อจอ")),
            Step(id: "remove", title: String(localized: "หยุดและลบตัวส่งปุ่ม")),
            Step(id: "verify", title: String(localized: "ตรวจเทียบกับข้อมูลที่สำรองไว้")),
        ]
        Task {
            do {
                let payload = try HandlebarKeysPayload.load()
                let shell = try await perform("connect") { try Self.connectToDash() }
                defer { shell.close() }
                progress = 0.25
                let out = try await perform("remove") {
                    // the rear camera and CarPlay on the dash follow zt_keyd: they go first
                    try DashCarPlaySetup.remove(with: shell)
                    try RearCameraSetup.remove(with: shell)
                    try shell.sh("mkdir -p \(DashPaths.directory)")
                    try shell.put(payload.setupScript, to: DashPaths.script)
                    return try shell.run("sh \(DashPaths.script) remove", timeout: 60).output
                }
                guard Self.verdict(out) == "OK remove" else {
                    throw Self.failure(out, String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
                }
                // files that changed since the backup, by something else: for the log, not the rider
                for note in Self.notes(in: out) {
                    EventLog.record("DASH", "Removal: \(note.kind == .gone ? "gone" : "changed") since the backup: \(note.path)")
                }
                progress = 0.7
                let status = try await perform("verify") {
                    try shell.run("sh \(DashPaths.script) status; rm -rf \(DashPaths.directory)", timeout: 30).output
                }
                guard status.contains("binary none"), status.contains("init none"), status.contains("running no"),
                      status.contains("profiles none") else {
                    throw SetupError(String(localized: "ยังมีไฟล์ของตัวส่งปุ่มเหลือบนจอ ลองอีกครั้ง"))
                }
                HandlebarKeys.isInstalled = false
                progress = 1
                try? await Task.sleep(nanoseconds: 500_000_000)
                phase = .removed
            } catch {
                fail(error)
            }
        }
    }

    // MARK: For the rear camera and CarPlay on the dash, which follow zt_keyd

    /// Whether the zt_keyd this app brings runs on the dash.
    nonisolated static func hasKeys(with shell: ClusterShell) throws -> Bool {
        let own = ClusterShell.md5(try HandlebarKeysPayload.file("zt_keyd"))
        let answer = try shell.run("md5sum /usr/bin/zt_keyd && pidof zt_keyd > /dev/null", timeout: 10)
        return answer.status == 0 && answer.output.contains(own)
    }

    /// Installs or updates zt_keyd without a question of its own.
    nonisolated static func bringKeys(with shell: ClusterShell, progress: @escaping (Double) -> Void) throws {
        let payload = try HandlebarKeysPayload.load()
        try upload(payload, with: shell, progress: progress)
        func script(_ command: String) throws -> String {
            try shell.run("sh \(DashPaths.script) \(command)", timeout: 120).output
        }
        let check = try script("check")
        switch verdict(check) {
        case "OK check": break
        case "FAIL unsupported": throw SetupError(String(localized: "จอรุ่นนี้อ่านปุ่มไม่ได้"))
        case "FAIL starting": throw SetupError(String(localized: "หน้าปัดยังเปิดไม่เสร็จ รอสักครู่แล้วลองอีกครั้ง"))
        default: throw failure(check, String(localized: "ตรวจรุ่นจอไม่สำเร็จ ลองอีกครั้ง"))
        }
        let record = try script("backup")
        guard verdict(record) == "OK backup" else {
            throw failure(record, String(localized: "สำรองข้อมูลไม่สำเร็จ ลองอีกครั้ง"))
        }
        _ = try save(record)
        let out = try script("install")
        guard verdict(out) == "OK install" else {
            throw failure(out, String(localized: "อัปเดตตัวส่งบนจอไม่สำเร็จ ลองอีกครั้ง"))
        }
        HandlebarKeys.isInstalled = true
    }

    // MARK: Steps

    private func perform<T>(_ id: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        mark(id, .running)
        do {
            if id == "connect" { try await DashNetwork.shared.reach() }   // joins the bike's Wi-Fi if need be
            let value = try await Self.offMain(body)
            mark(id, .done)
            return value
        } catch {
            mark(id, .failed)
            throw error
        }
    }

    private func mark(_ id: String, _ state: StepState) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].state = state
    }

    private func fail(_ error: Error) {
        for index in steps.indices where steps[index].state == .running {
            steps[index].state = .failed
        }
        phase = .failed(error.localizedDescription)
    }

    // MARK: Helpers (off the main thread)

    nonisolated static func offMain<T>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try body() })
            }
        }
    }

    /// How long to keep trying to reach the dash before giving up. A 368G ETC 2026 opens telnet only
    /// once its Launcher (a large, slow app) has finished starting, and its Wi-Fi link can drop and
    /// come back with a fresh address; one 12-second attempt often lands in that gap and wrongly
    /// looks like a dash that has no telnet at all.
    nonisolated static let connectBudget: TimeInterval = 60

    /// Worth another try while the dash finishes booting or the phone settles back onto its Wi-Fi:
    /// a refusal (telnet not up yet), no route or a timed-out/dropped link. A denied Local Network
    /// permission, a password wall, or a device that is not a dash would answer the same way again.
    nonisolated static func worthRetrying(_ failure: ClusterShell.Failure) -> Bool {
        switch failure {
        case .refused, .network, .timeout, .closed: true
        default: false
        }
    }

    /// Repeats `attempt` across failures worth retrying until it succeeds or `deadline` passes; the
    /// last failure is thrown. `now`/`sleep` are seams for the test.
    nonisolated static func retrying<T>(until deadline: Date, now: @escaping () -> Date = Date.init,
                                        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                                        _ attempt: () throws -> T) throws -> T {
        while true {
            do { return try attempt() }
            catch let failure as ClusterShell.Failure where Self.worthRetrying(failure) && now() < deadline {
                sleep(2)
            }
        }
    }

    /// A telnet shell on the dash, and only on a Zontes dash: on the home Wi-Fi the guessed
    /// address is the router, which must never get these files. Tries again across a late telnet and
    /// brief Wi-Fi drops, re-guessing the address each time, so a dash that is still booting is not
    /// mistaken for one that cannot be reached at all.
    nonisolated static func connectToDash() throws -> ClusterShell {
        try retrying(until: Date().addingTimeInterval(connectBudget)) { try connectOnce() }
    }

    private nonisolated static func connectOnce() throws -> ClusterShell {
        let shell = try ClusterShell(host: HandlebarKeys.dashHost)
        let isDash = (try? shell.run("test -e /usr/bin/Launcher || pidof Launcher > /dev/null", timeout: 10).status) == 0
        guard isDash else {
            shell.close()
            throw SetupError(String(localized: "เครื่องที่ต่ออยู่ไม่ใช่จอ Zontes ตรวจว่า iPhone ต่อ Wi-Fi ของรถ"))
        }
        return shell
    }

    private nonisolated static func upload(_ payload: HandlebarKeysPayload, with shell: ClusterShell,
                                           progress: @escaping (Double) -> Void) throws {
        try shell.sh("rm -rf \(DashPaths.directory) && mkdir -p \(DashPaths.directory)")
        let files = payload.files
        let total = Double(files.reduce(0) { $0 + $1.1.count })
        var sent = 0.0
        for (name, data) in files {
            try shell.put(data, to: "\(DashPaths.directory)/\(name)") { fraction in
                progress((sent + fraction * Double(data.count)) / total)
            }
            sent += Double(data.count)
        }
    }

    /// The script's last line: "OK <command>" or "FAIL <reason>".
    nonisolated static func verdict(_ output: String) -> String {
        output.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// What the rider is told when the script fails; its own reason goes to the log for the team.
    private nonisolated static func failure(_ output: String, _ message: String) -> SetupError {
        EventLog.record("DASH", "Handlebar setup: \(verdict(output))")
        return SetupError(message)
    }

    nonisolated static func notes(in output: String) -> [RemovalNote] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard words.count == 3, words[0] == "note" else { return nil }
            switch words[1] {
            case "gone": return RemovalNote(kind: .gone, path: words[2])
            case "changed": return RemovalNote(kind: .changed, path: words[2])
            default: return nil
            }
        }
    }

    /// Keeps the dash's record in the app too: Documents/DashBackups.
    private nonisolated static func save(_ output: String) throws -> Backup {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .filter { $0.trimmingCharacters(in: .whitespaces) != "OK backup" }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashBackups", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("ztkeyd-before-\(stamp.string(from: Date())).txt")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let entries = lines.filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        return Backup(fileURL: url, entries: entries)
    }
}
