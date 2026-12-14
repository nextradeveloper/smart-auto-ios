import Foundation

/// What the app puts on the dash, from its bundle (ztkeyd/, a folder reference).
struct HandlebarKeysPayload {
    let binary: Data
    let initScript: Data
    let setupScript: Data

    static func load(from bundle: Bundle = .main) throws -> HandlebarKeysPayload {
        func file(_ name: String) throws -> Data {
            guard let url = bundle.url(forResource: name, withExtension: nil, subdirectory: "ztkeyd") else {
                throw SetupError(String(localized: "แอปนี้ไม่มีไฟล์ตัวส่งปุ่ม (\(name))"))
            }
            return try Data(contentsOf: url)
        }
        return HandlebarKeysPayload(binary: try file("zt_keyd"), initScript: try file("S97ztkeyd"),
                                    setupScript: try file("ztkeyd_setup.sh"))
    }

    /// md5.txt: ztkeyd_setup.sh refuses to install files that do not match it.
    var checksums: Data {
        Data("\(ClusterShell.md5(binary))  zt_keyd\n\(ClusterShell.md5(initScript))  S97ztkeyd\n".utf8)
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
        case chooseModel   // which bikes can run the live check
        case notYet        // a model zt_keyd has not been made for: offer to collect its dash's data
        case intro
        case preparing     // connect, upload to /tmp, check the model, back up
        case backedUp      // nothing changed yet; waiting for "install"
        case installing
        case tryIt
        case unsupported
        case failed(String)
        case removing
        case removed
    }

    enum StepState { case waiting, running, done, failed }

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
    @Published private(set) var notes: [RemovalNote] = []
    @Published private(set) var link: DashKeyClient.Link = .offline
    @Published private(set) var lastKey: HandlebarKey?
    @Published private(set) var presses = 0   // changes with every press, for the animation
    @Published private(set) var dashModel: DashModel?
    @Published private(set) var variant: DashVariant?
    private var vehicleGeneration: UUID?

    let entry: HandlebarSetupEntry
    private var shell: ClusterShell?
    private var keys: DashKeyClient?
    private var keyFeed: BikeDataFeed?
    private var retry: (() -> Void)?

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
        if vehicleGeneration != nil { return } // Returning from the report sheet.
        let store = BikeDataStore.shared
        vehicleGeneration = store.generation
        dashModel = store.profile.model
        switch entry {
        case .setup:
            if let dashModel {
                phase = dashModel.canCheck ? .intro : .notYet
            } else {
                phase = .chooseModel
            }
        case .test: showButtonTest()
        case .remove: remove()
        }
    }

    /// Leaving the screen: stop listening, and leave nothing behind in /tmp if not installed.
    func close() {
        keys?.stop()
        keys = nil
        keyFeed?.disconnect()
        keyFeed = nil
        link = .offline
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
        BikeDataStore.shared.chooseModel(model)
        phase = model.canCheck ? .intro : .notYet
    }

    func chooseAgain() { phase = .chooseModel }

    private func log(_ event: String) {
        let checksum = variant.map { String($0.checksum.prefix(12)) } ?? "unknown"
        EventLog.record("DASH_SETUP", "model=\(dashModel?.reportKey ?? "unknown") launcher=\(checksum) sender=\(DashKeyClient.currentVersion) \(event)")
    }

    // MARK: Setup

    func prepare() {
        guard let model = dashModel, model.canCheck else { phase = .chooseModel; return }
        variant = nil
        backup = nil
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
                let shell = try await Self.connectToDash(operation: "check", model: model, generation: vehicleGeneration) {
                    mark("connect", $0)
                }
                self.shell = shell
                progress = 0.08
                try await perform("upload") {
                    try Self.upload(payload, with: shell) { fraction in
                        Task { @MainActor [weak self] in self?.progress = 0.08 + 0.67 * fraction }
                    }
                }
                let check = try await perform("check") {
                    try shell.run("\(DashVariant.checksumCommand); sh \(DashPaths.script) check", timeout: 120).output
                }
                let verdict = Self.verdict(check)
                let result = DashCompatibility(verdict: verdict)
                variant = DashVariant(model: model, output: check)
                if let variant, vehicleGeneration == BikeDataStore.shared.generation {
                    BikeDataStore.shared.remember(variant, result: result)
                }
                let outcome = result?.rawValue ?? (verdict == "FAIL starting" ? "starting" : "failed")
                log("check=\(outcome)")
                switch verdict {
                case "OK check":
                    break
                case "FAIL unsupported":
                    close()
                    phase = .unsupported
                    return
                case "FAIL starting":
                    throw SetupError(String(localized: "หน้าปัดยังเปิดไม่เสร็จ รอสักครู่แล้วลองอีกครั้ง"))
                default:
                    throw SetupError(String(localized: "ตรวจรุ่นจอไม่สำเร็จ (\(verdict))"))
                }
                progress = 0.85
                let record = try await perform("backup") { try shell.run("sh \(DashPaths.script) backup", timeout: 120).output }
                guard Self.verdict(record) == "OK backup" else { throw SetupError(Self.reason(record)) }
                backup = try Self.save(record)
                progress = 1
                phase = .backedUp
            } catch {
                fail(error)
            }
        }
    }

    func install() {
        guard phase == .backedUp, backup != nil, vehicleGeneration == BikeDataStore.shared.generation else { return }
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
                guard Self.verdict(out) == "OK install" else { throw SetupError(Self.reason(out)) }
                installed = true
                if vehicleGeneration == BikeDataStore.shared.generation {
                    BikeDataStore.shared.setInstalled(true)
                }
                progress = 0.5
                mark("verify", .running)
                try await waitUntilReading(seconds: 20)
                log("install=ready")
                mark("verify", .done)
                progress = 1
                try? await Task.sleep(nanoseconds: 600_000_000)   // let the ring finish
                phase = .tryIt
            } catch {
                guard installed else { return fail(error) }
                // installed but not reading the buttons: put the dash back as it was
                let payload = try? HandlebarKeysPayload.load()
                let removed = (try? await Self.offMain {
                    try shell.sh("mkdir -p \(DashPaths.directory)")
                    if let payload { try shell.put(payload.setupScript, to: DashPaths.script) }
                    return Self.verdict(try shell.run("sh \(DashPaths.script) remove", timeout: 60).output) == "OK remove"
                }) ?? false
                if removed, vehicleGeneration == BikeDataStore.shared.generation {
                    BikeDataStore.shared.setInstalled(false)
                    vehicleGeneration = BikeDataStore.shared.generation
                }
                log("rollback=\(removed ? "removed" : "failed")")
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
    }

    private func listen() {
        guard keys == nil else { return }
        let client = DashKeyClient()
        let feed = BikeDataFeed()
        keyFeed = feed
        client.onLink = { [weak self, weak client] link in
            guard let self, let client, self.keys === client else { return }
            if link == .offline { feed.disconnect() }
            self.link = link
        }
        client.onMessage = { [weak self, weak client] message in
            guard let self, let client, self.keys === client else { return }
            if self.vehicleGeneration == BikeDataStore.shared.generation { feed.receive(message) }
            guard case let .key(key) = message else { return }
            lastKey = key
            presses += 1
        }
        client.start()
        keys = client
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
        notes = []
        steps = [
            Step(id: "connect", title: String(localized: "เชื่อมต่อจอ")),
            Step(id: "remove", title: String(localized: "หยุดและลบตัวส่งปุ่ม")),
            Step(id: "verify", title: String(localized: "ตรวจเทียบกับข้อมูลที่สำรองไว้")),
        ]
        Task {
            do {
                let payload = try HandlebarKeysPayload.load()
                let shell = try await Self.connectToDash(operation: "remove", model: dashModel, generation: vehicleGeneration) {
                    mark("connect", $0)
                }
                defer { shell.close() }
                progress = 0.25
                let out = try await perform("remove") {
                    try shell.sh("mkdir -p \(DashPaths.directory)")
                    try shell.put(payload.setupScript, to: DashPaths.script)
                    return try shell.run("sh \(DashPaths.script) remove", timeout: 60).output
                }
                guard Self.verdict(out) == "OK remove" else { throw SetupError(Self.reason(out)) }
                notes = Self.notes(in: out)
                progress = 0.7
                let status = try await perform("verify") {
                    try shell.run("sh \(DashPaths.script) status; rm -rf \(DashPaths.directory)", timeout: 30).output
                }
                guard status.contains("binary none"), status.contains("init none"), status.contains("running no") else {
                    throw SetupError(String(localized: "ยังมีไฟล์ของตัวส่งปุ่มเหลือบนจอ ลองอีกครั้ง"))
                }
                if vehicleGeneration == BikeDataStore.shared.generation {
                    BikeDataStore.shared.setInstalled(false)
                }
                log("remove=verified")
                progress = 1
                try? await Task.sleep(nanoseconds: 500_000_000)
                phase = .removed
            } catch {
                fail(error)
            }
        }
    }

    // MARK: Steps

    private func perform<T>(_ id: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        mark(id, .running)
        do {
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
        let stage = steps.first { $0.state == .running || $0.state == .failed } ?? activeStep
        log("failed=\(stage?.id ?? "prepare")")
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

    static func connectToDash(operation: String, model: DashModel?, generation: UUID?,
                              observation: DashReportObservation? = nil,
                              mark: (StepState) -> Void) async throws -> ClusterShell {
        mark(.running)
        let start = ProcessInfo.processInfo.systemUptime
        defer { observation?.report.connectionMS = Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        let context = "\(operation) model=\(model?.reportKey ?? "unknown")"
        func logConnection(_ event: String) {
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            EventLog.record("DASH_SETUP", "\(context) \(event) elapsed_ms=\(elapsed)")
        }
        func checkVehicle() throws {
            try Task.checkCancellation()
            guard generation == BikeDataStore.shared.generation else { throw CancellationError() }
        }
        logConnection("connect=start")
        do {
            try checkVehicle()
            let host = try await DashSetupWiFi.prepare { observation?.report.wifiAction = $0.rawValue }
            try checkVehicle()
            logConnection("connect=wifi_ready")
            observation?.start(host: host)
            let shell = try await offMain { try verifiedDash(host: host) }
            try checkVehicle()
            logConnection("connect=ready")
            mark(.done)
            return shell
        } catch {
            logConnection("connect=failed reason=\(DashDiagnostics.reason(error))")
            mark(.failed)
            throw error
        }
    }

    private nonisolated static func verifiedDash(host: String) throws -> ClusterShell {
        let shell = try ClusterShell(host: host)
        guard try shell.run("test -e /usr/bin/Launcher || pidof Launcher > /dev/null", timeout: 10).status == 0 else {
            shell.close()
            throw DashSetupWiFi.Failure.notDash
        }
        return shell
    }

    private nonisolated static func upload(_ payload: HandlebarKeysPayload, with shell: ClusterShell,
                                           progress: @escaping (Double) -> Void) throws {
        try shell.sh("rm -rf \(DashPaths.directory) && mkdir -p \(DashPaths.directory)")
        let files = [("zt_keyd", payload.binary), ("S97ztkeyd", payload.initScript),
                     ("ztkeyd_setup.sh", payload.setupScript), ("md5.txt", payload.checksums)]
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
        output.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    private nonisolated static func reason(_ output: String) -> String {
        let last = verdict(output)
        let detail = last.hasPrefix("FAIL ") ? String(last.dropFirst(5)) : last
        return String(localized: "จอตอบว่า: \(detail)")
    }

    nonisolated static func notes(in output: String) -> [RemovalNote] {
        output.split(separator: "\n").compactMap { line in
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
