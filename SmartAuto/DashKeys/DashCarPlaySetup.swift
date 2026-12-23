import CryptoKit
import Foundation
import UIKit

/// CarPlay on the dash itself: rx368, a program of its own (carplay368/ in this repository,
/// AGPL-3.0, ported from evoking6/zontes-carplay). The app brings one build of it and drives
/// carplay368_setup.sh on the dash.
enum DashCarPlay {
    private static let buildKey = "dashCarPlayBuild"

    /// The folder of carplay368/payload that is in the app (project.yml).
    static let build = "2"

    /// The build on the dash, nil when there is none.
    static var installedBuild: String? {
        get { UserDefaults.standard.string(forKey: buildKey) }
        set { UserDefaults.standard.set(newValue, forKey: buildKey) }
    }

    static var isInstalled: Bool { installedBuild != nil }
    static var isOutdated: Bool { isInstalled && installedBuild != build }

    static let directory = "/tmp/carplay368"
    static let script = "/tmp/carplay368/carplay368_setup.sh"
    static let scanOutput = "/tmp/carplay368/scan.out"

    /// What the script needs, in the order it is sent. md5.txt has the sums of the unpacked programs.
    static let fileNames = ["rx368.gz", "worker368.gz", "mdnsd368.gz", "S98carplay368", "md5.txt", "carplay368_setup.sh"]

    static func file(_ name: String, in bundle: Bundle = .main) throws -> Data {
        guard let url = bundle.url(forResource: name, withExtension: nil, subdirectory: build) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }

    // MARK: What the rider's phone adds

    /// The joystick ways the rider has taught, for rx368's settings file.
    static func settings(for ways: JoystickWays) -> Data {
        let words: [HandlebarKey.Button: String] = [.up: "up", .down: "down", .left: "left", .right: "right"]
        let lines = JoystickWays.asked.compactMap { way -> String? in
            guard let signal = ways.signals[way], let word = words[way] else { return nil }
            return "key=J\(signal) SHORT \(word)\n"
        }
        return Data(("# Smart Auto\n" + lines.joined()).utf8)
    }

    /// The owner's own MFi identity, from files they choose and never from the app itself. It is kept
    /// only while the screen is open, and sent to nobody but their dash.
    struct Identity {
        let chain: Data
        let key: P256.Signing.PrivateKey

        /// The files are told apart by what is in them. Nil unless one is a key and another a
        /// certificate.p7b with the certificate of that key, as rx368 will ask for.
        init?(files: [Data]) {
            // "signed data", at the start of a PKCS#7 file and not of a certificate on its own
            let signedData = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02])
            let chains = files.filter { $0.count < 16_000 && $0.prefix(32).range(of: signedData) != nil }
            let pairs = files.compactMap { file -> (key: P256.Signing.PrivateKey, chain: Data)? in
                guard let key = Self.key(in: file),
                      let chain = chains.first(where: { $0.range(of: key.publicKey.x963Representation) != nil })
                else { return nil }
                return (key, chain)
            }
            guard let pair = pairs.first else { return nil }
            key = pair.key
            chain = pair.chain
        }

        /// private.x963, or a PEM file.
        private static func key(in file: Data) -> P256.Signing.PrivateKey? {
            if let key = try? P256.Signing.PrivateKey(x963Representation: file) { return key }
            return try? P256.Signing.PrivateKey(pemRepresentation: String(decoding: file, as: UTF8.self))
        }

        var files: [(name: String, data: Data)] {
            [("certificate.p7b", chain), ("key.pem", Data((key.pemRepresentation + "\n").utf8))]
        }
    }

    // MARK: What the dash says

    struct Phone: Identifiable, Hashable {
        let id: String      // Bluetooth address
        let name: String
    }

    /// The `PHONE <address> <name>` lines, named ones first.
    static func phones(in output: String) -> [Phone] {
        let found = output.split(separator: "\n").compactMap { line -> Phone? in
            let words = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard words.count >= 2, words[0] == "PHONE", words[1].count == 17 else { return nil }
            let name = words.count == 3 ? words[2].trimmingCharacters(in: .whitespaces) : ""
            return Phone(id: words[1], name: name)
        }
        return found.filter { !$0.name.isEmpty } + found.filter { $0.name.isEmpty }
    }

    /// The check without Bluetooth addresses, for the report.
    static func withoutAddresses(_ output: String) -> String {
        output.replacingOccurrences(of: "([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", with: "-", options: .regularExpression)
    }

    enum Stage: Equatable {
        case openPage, connecting, confirm, showing
        /// What keeps it from connecting: rx368's word for it, or NO_ANSWER and NO_WIFI, where the
        /// attempt before this one ended.
        case problem(String)
        case stopped

        /// From the output of `status`.
        init(status: String) {
            guard !status.contains("running no"),
                  let range = status.range(of: "\"stage\":\"[A-Z0-9_]+", options: .regularExpression) else {
                self = .stopped
                return
            }
            let name = String(status[range].dropFirst("\"stage\":\"".count))
            func endedBefore(at stage: String) -> Bool { status.contains("\"last_wireless_stage\":\"\(stage)\"") }
            switch name {
            case "WAIT_PAGE", "INIT": self = .openPage
            case "CONNECTING", "BLUETOOTH", "WAIT_WIFI":
                if endedBefore(at: "WAIT_WIFI") {
                    self = .problem("NO_WIFI")
                } else if name != "WAIT_WIFI", endedBefore(at: "BLUETOOTH") {
                    self = .problem("NO_ANSWER")
                } else {
                    self = .connecting
                }
            case "CONTROL", "WIFI_IAP2", "IAP2_READY", "AUTHENTICATED": self = .connecting
            case "CONFIRM": self = .confirm
            case "PICTURE": self = .showing
            default: self = .problem(name)
            }
        }
    }
}

/// check → test picture → the rider's answers → the owner's identity → find the iPhone → install.
/// Until "install" every file is in the dash's memory.
@MainActor
final class DashCarPlaySetup: ObservableObject {
    enum Question: Hashable { case seen, speed }
    enum Problem: Hashable { case bluetooth, screen, notSeen, coversSpeed }

    enum Phase: Hashable {
        case intro
        case checking
        case asking(Question)
        case needsIdentity     // the owner has not chosen their MFi files, or they cannot be used
        case findPhone
        case scanning
        case choosing([DashCarPlay.Phone])
        case installing
        case installed
        case removing
        case removed
        case notYet(Problem)   // nothing installed: offer to send the check
        case needsKeys         // zt_keyd is not on the dash
        case failed(String)
    }

    @Published private(set) var phase: Phase = .intro
    @Published private(set) var steps: [HandlebarKeysSetup.Step] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var report: HandlebarKeysSetup.PortCheck = .idle
    @Published private(set) var stage: DashCarPlay.Stage?
    @Published private(set) var identity: DashCarPlay.Identity?
    @Published private(set) var refusedIdentity = false

    private var retry: (() -> Void)?
    private var checkOutput = ""
    private var packed: URL?
    private var watching: Task<Void, Never>?

    nonisolated init() {}

    var isWorking: Bool { [.checking, .scanning, .installing, .removing].contains(phase) }

    var activeStep: String? {
        (steps.first { $0.state == .running } ?? steps.last { $0.state == .done })?.id
    }

    func tryAgain() { retry?() }
    func startOver() { phase = .intro }

    /// Leaving the screen: the files in the dash's memory go, unless a search is still using them.
    func close() {
        watching?.cancel()
        watching = nil
        guard phase != .intro, phase != .installed, phase != .removed else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let shell = try? HandlebarKeysSetup.connectToDash() else { return }
            _ = try? shell.run("rm -rf \(DashCarPlay.directory)", timeout: 10)
            shell.close()
        }
    }

    // MARK: Check and test picture

    func check() {
        begin(.checking, retry: { [weak self] in self?.check() }, steps: [
            step("connect", String(localized: "เชื่อมต่อจอ")),
            step("upload", String(localized: "ส่งไฟล์ไปที่จอ")),
            step("check", String(localized: "ตรวจบลูทูธและจอ")),
            step("show", String(localized: "แสดงภาพ 8 วินาที")),
        ])
        report = .idle
        packed = nil
        checkOutput = ""
        Task {
            do {
                let files = try DashCarPlay.fileNames.map { (name: $0, data: try DashCarPlay.file($0)) }
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.1
                try await upload(files, with: shell)
                progress = 0.75
                let out = try await run("check", with: shell, step: "check")
                checkOutput = out
                switch HandlebarKeysSetup.verdict(out) {
                case "OK check": break
                case "FAIL nokeyd": phase = .needsKeys; return
                case "FAIL nobluetooth": phase = .notYet(.bluetooth); return
                case "FAIL noscreen": phase = .notYet(.screen); return
                case "FAIL nohotspot": throw SetupError(String(localized: "Wi-Fi ของจอยังไม่พร้อม รอสักครู่แล้วลองอีกครั้ง"))
                default: throw failure(out, String(localized: "ตรวจจอไม่สำเร็จ ลองอีกครั้ง"))
                }
                try await showPicture(with: shell)
            } catch {
                fail(error)
            }
        }
    }

    /// The files are on the dash already.
    func showAgain() {
        begin(.checking, retry: { [weak self] in self?.check() }, steps: [
            step("connect", String(localized: "เชื่อมต่อจอ")), step("show", String(localized: "แสดงภาพ 8 วินาที")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                try await showPicture(with: shell)
            } catch {
                fail(error)
            }
        }
    }

    private func showPicture(with shell: ClusterShell) async throws {
        progress = 0.85
        let out = try await run("demo 8", with: shell, step: "show")
        checkOutput += "\n" + out
        phase = HandlebarKeysSetup.verdict(out) == "OK demo" ? .asking(.seen) : .notYet(.screen)
    }

    func answer(_ question: Question, _ good: Bool) {
        checkOutput += "\n\(question) \(good ? "yes" : "no")"
        switch (question, good) {
        case (.seen, true): phase = .asking(.speed)
        case (.seen, false): phase = .notYet(.notSeen)
        case (.speed, true): goOn()
        case (.speed, false): phase = .notYet(.coversSpeed)
        }
    }

    // MARK: The identity

    /// What the dash does not have yet: the owner's identity, then their iPhone. After an update
    /// it has both.
    private func goOn() {
        if identity == nil, !checkOutput.contains("\nMFI ok") {
            phase = .needsIdentity
        } else if DashCarPlay.isInstalled {
            install(for: nil)
        } else {
            phase = .findPhone
        }
    }

    func chooseIdentity(_ urls: [URL]) {
        identity = DashCarPlay.Identity(files: urls.compactMap { url in
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65_536 else { return nil }
            return try? Data(contentsOf: url)
        })
        refusedIdentity = identity == nil
        if identity != nil, phase == .needsIdentity { goOn() }
    }

    // MARK: The phone

    func changePhone() { phase = .findPhone }

    /// The iPhone answers a search only while its Bluetooth settings are open, so the rider leaves
    /// the app meanwhile. The search runs on the dash by itself; the app only reads its result.
    func findPhone() {
        begin(.scanning, retry: { [weak self] in self?.findPhone() }, steps: [
            step("connect", String(localized: "เชื่อมต่อจอ")), step("scan", String(localized: "ค้นหา iPhone")),
        ])
        Task {
            do {
                let isInstalled = DashCarPlay.isInstalled
                try await perform("connect") {
                    let shell = try HandlebarKeysSetup.connectToDash()
                    defer { shell.close() }
                    if isInstalled { try Self.sendScript(with: shell) }
                    _ = try shell.sh("(sh \(DashCarPlay.script) scan > \(DashCarPlay.scanOutput) 2>&1 < /dev/null &)")
                }
                mark("scan", .running)
                progress = 0.3
                let found = try await scanResult()
                mark("scan", .done)
                phase = .choosing(found)
            } catch {
                mark("scan", .failed)
                fail(error)
            }
        }
    }

    private func scanResult() async throws -> [DashCarPlay.Phone] {
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            guard UIApplication.shared.applicationState == .active else { continue }
            let out = try? await HandlebarKeysSetup.offMain {
                let shell = try HandlebarKeysSetup.connectToDash()
                defer { shell.close() }
                return try shell.run("cat \(DashCarPlay.scanOutput)", timeout: 10).output
            }
            guard let out else { continue }   // the phone is still coming back to the bike's Wi-Fi
            progress = min(0.95, progress + 0.04)
            let verdict = HandlebarKeysSetup.verdict(out)
            if verdict == "OK scan" { return DashCarPlay.phones(in: out) }
            if verdict.hasPrefix("FAIL nophones") {
                throw SetupError(String(localized: "ไม่พบ iPhone เปิดหน้า ตั้งค่า › บลูทูธ ค้างไว้ระหว่างค้นหา"))
            }
            if verdict.hasPrefix("FAIL") { throw failure(out, String(localized: "ค้นหาไม่สำเร็จ ลองอีกครั้ง")) }
        }
        throw SetupError(String(localized: "ค้นหาไม่สำเร็จ ลองอีกครั้ง"))
    }

    // MARK: Install and remove

    /// For the iPhone the rider chose; without one, a newer build for the iPhone the dash has.
    func install(for phone: DashCarPlay.Phone?) {
        let onlyPhone = phone != nil && DashCarPlay.isInstalled
        let identity: [(name: String, data: Data)] = onlyPhone ? [] : (self.identity?.files ?? [])
        begin(.installing, retry: { [weak self] in self?.install(for: phone) }, steps: [
            step("connect", String(localized: "เชื่อมต่อจอ")),
            step("install", onlyPhone ? String(localized: "เปลี่ยน iPhone") : String(localized: "ติดตั้งและเปิดใช้งาน")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.3
                let out = try await perform("install") { () -> String in
                    if let phone {
                        let used = try shell.run("sh \(DashCarPlay.script) use \(phone.id)", timeout: 40).output
                        guard HandlebarKeysSetup.verdict(used) == "OK use" else { return used }
                        guard !onlyPhone else { return "OK install" }
                    }
                    let folder = DashCarPlay.directory + "/mfi"
                    if !identity.isEmpty {
                        _ = try shell.sh("mkdir -p \(folder) && chmod 700 \(folder)")
                        for (name, data) in identity { try shell.put(data, to: "\(folder)/\(name)") }
                    }
                    let out = try shell.run("sh \(DashCarPlay.script) install", timeout: 90).output
                    _ = try? shell.run("rm -rf \(folder)", timeout: 10)
                    return out
                }
                switch HandlebarKeysSetup.verdict(out) {
                case "OK install":
                    break
                case "FAIL nomfi", "FAIL badmfi":
                    self.identity = nil
                    refusedIdentity = true
                    phase = .needsIdentity
                    return
                case "FAIL nokeyd":
                    phase = .needsKeys
                    return
                case "FAIL nophone":      // an update, but the dash has nothing of it any more
                    DashCarPlay.installedBuild = nil
                    phase = .findPhone
                    return
                default:
                    mark("install", .failed)
                    throw failure(out, String(localized: "ติดตั้งไม่สำเร็จ จอยังเหมือนเดิม"))
                }
                if !onlyPhone { DashCarPlay.installedBuild = DashCarPlay.build }
                self.identity = nil
                _ = try? await HandlebarKeysSetup.offMain { try shell.run("rm -rf \(DashCarPlay.directory)", timeout: 10) }
                await finish(.installed)
                watch()
            } catch {
                fail(error)
            }
        }
    }

    func remove() {
        begin(.removing, retry: { [weak self] in self?.remove() }, steps: [
            step("connect", String(localized: "เชื่อมต่อจอ")), step("remove", String(localized: "ถอน CarPlay ออกจากจอ")),
        ])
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

    /// Takes CarPlay and the owner's identity off the dash, whether they are there or not. Also
    /// together with the button reader, which CarPlay follows (HandlebarKeysSetup).
    nonisolated static func remove(with shell: ClusterShell) throws {
        guard HandlebarKeysSetup.verdict(try runScript("remove", with: shell)) == "OK remove" else {
            throw SetupError(String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
        }
        DashCarPlay.installedBuild = nil
    }

    /// Runs a command of the script that needs no other file.
    private nonisolated static func runScript(_ command: String, with shell: ClusterShell) throws -> String {
        try sendScript(with: shell)
        return try shell.run("sh \(DashCarPlay.script) \(command); rm -rf \(DashCarPlay.directory)", timeout: 60).output
    }

    private nonisolated static func sendScript(with shell: ClusterShell) throws {
        _ = try shell.sh("rm -rf \(DashCarPlay.directory) && mkdir -p \(DashCarPlay.directory)")
        try shell.put(try DashCarPlay.file("carplay368_setup.sh"), to: DashCarPlay.script)
    }

    // MARK: Once installed

    /// What the program on the dash is doing, while the screen is open.
    func watch() {
        guard DashCarPlay.isInstalled else { return }
        watching?.cancel()
        watching = Task { [weak self] in
            while !Task.isCancelled {
                let out = try? await HandlebarKeysSetup.offMain {
                    let shell = try HandlebarKeysSetup.connectToDash()
                    defer { shell.close() }
                    return try shell.run("pidof rx368 > /dev/null || echo running no; cat /tmp/carplay368-run/status", timeout: 10).output
                }
                guard !Task.isCancelled else { return }
                self?.stage = out.map { DashCarPlay.Stage(status: $0) }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    // MARK: Report

    /// The check and the answers, to the team as `<model>-carplay-<id>.zip` (or kept until the
    /// phone has internet).
    func sendReport() {
        guard report == .idle || report == .kept else { return }
        report = .working
        Task { await send() }
    }

    /// An installed CarPlay that does not come up: what the dash says of it, to the team.
    func sendStatus() {
        guard report != .working else { return }
        report = .working
        Task {
            guard let out = try? await HandlebarKeysSetup.offMain({ () -> String in
                let shell = try HandlebarKeysSetup.connectToDash()
                defer { shell.close() }
                return try Self.runScript("status", with: shell)
            }) else {
                report = .idle
                return
            }
            checkOutput = out
            packed = nil
            await send()
        }
    }

    private func send() async {
        if packed == nil {
            let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            let model = DashModel.saved
            let text = "model \(model?.id ?? "?")\napp \(app)\nbuild \(DashCarPlay.build)\n"
                + "files chosen \(identity != nil)\n\(DashCarPlay.withoutAddresses(checkOutput))\n"
            let name = "\(model?.reportKey ?? "unknown")-carplay-\(DashReports.uniquePart())"
            packed = try? DashReports.pack(name: name, files: ["carplay.txt": Data(text.utf8)])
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

    // MARK: Steps

    private func upload(_ files: [(name: String, data: Data)], with shell: ClusterShell) async throws {
        let all = files + [("carplay368.conf", DashCarPlay.settings(for: .saved))]
        try await perform("upload") {
            _ = try shell.sh("rm -rf \(DashCarPlay.directory) && mkdir -p \(DashCarPlay.directory)")
            let total = Double(all.reduce(0) { $0 + $1.data.count })
            var sent = 0.0
            for (name, data) in all {
                let before = sent
                try shell.put(data, to: "\(DashCarPlay.directory)/\(name)") { fraction in
                    let done = 0.1 + 0.6 * (before + fraction * Double(data.count)) / total
                    Task { @MainActor [weak self] in self?.progress = done }
                }
                sent += Double(data.count)
            }
        }
    }

    private func run(_ command: String, with shell: ClusterShell, step: String) async throws -> String {
        try await perform(step) { try shell.run("sh \(DashCarPlay.script) \(command)", timeout: 60).output }
    }

    private func step(_ id: String, _ title: String) -> HandlebarKeysSetup.Step {
        HandlebarKeysSetup.Step(id: id, title: title)
    }

    private func begin(_ phase: Phase, retry: @escaping () -> Void, steps: [HandlebarKeysSetup.Step]) {
        watching?.cancel()
        self.phase = phase
        self.retry = retry
        self.steps = steps
        progress = 0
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
    private func failure(_ output: String, _ message: String) -> SetupError {
        EventLog.record("DASH", "Dash CarPlay: \(DashCarPlay.withoutAddresses(HandlebarKeysSetup.verdict(output)))")
        return SetupError(message)
    }
}
