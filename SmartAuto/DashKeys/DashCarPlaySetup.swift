import CryptoKit
import Foundation
import UIKit

/// CarPlay on the dash itself: rx368, a program of its own (carplay368/ in this repository,
/// AGPL-3.0, ported from evoking6/zontes-carplay). The app does not contain it: it downloads one
/// pinned build, checks it, and drives carplay368_setup.sh on the dash.
enum DashCarPlay {
    private static let installedKey = "dashCarPlayInstalled"

    static var isInstalled: Bool {
        get { UserDefaults.standard.bool(forKey: installedKey) }
        set { UserDefaults.standard.set(newValue, forKey: installedKey) }
    }

    static let directory = "/tmp/carplay368"
    static let script = "/tmp/carplay368/carplay368_setup.sh"
    static let scanOutput = "/tmp/carplay368/scan.out"

    // MARK: The build

    /// Each build has its own folder, so an older app keeps finding the files it was made for.
    static let source = URL(string: "https://raw.githubusercontent.com/nextradeveloper/smart-auto-ios/main/carplay368/payload/1")!
    /// SHA-256 of each file. carplay368/tools/build_payload.py prints this list.
    static let files: [(name: String, sha256: String)] = [
        // payload-begin
        ("rx368.gz", "acf33ef1306406419504c9f17e576fdb9416c284a0c428513f626da6de33f247"),
        ("worker368.gz", "8b16027faad4060da1e35835f36c19cae14da3566f6fd3530dd13ae71a0939b6"),
        ("mdnsd368.gz", "451539777624477f28096ea3be890bb62aabe8e8dd496a7c042f6694dd68a6b9"),
        ("S98carplay368", "0fbb92bb153c8180ce7b4e35f7e9810e5e438cf6e1d284ccdfe6015b7eaa0002"),
        ("md5.txt", "adccffe2109b00572539f865855f4853948c13184b05d39c2cdbc574e8547470"),
        ("carplay368_setup.sh", "0e8f62cbaea0801e164397a0370ede4a2539f5f444ea5a3273cd951496e8f4c7"),
        // payload-end
    ]

    private static var cache: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashCarPlay-\(source.lastPathComponent)", isDirectory: true)
    }

    static func matches(_ data: Data, _ sha256: String) -> Bool {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
    }

    /// The build, from the phone if it was downloaded before.
    static func download(progress: @escaping @Sendable (Double) -> Void) async throws -> [(name: String, data: Data)] {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var result: [(name: String, data: Data)] = []
        for (index, file) in files.enumerated() {
            let kept = cache.appendingPathComponent(file.name)
            if let data = try? Data(contentsOf: kept), matches(data, file.sha256) {
                result.append((file.name, data))
            } else {
                let request = URLRequest(url: source.appendingPathComponent(file.name), timeoutInterval: 60)
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw SetupError(String(localized: "ดาวน์โหลดไม่สำเร็จ ต้องใช้อินเทอร์เน็ตครั้งแรก"))
                }
                guard matches(data, file.sha256) else {
                    throw SetupError(String(localized: "ไฟล์ที่ดาวน์โหลดไม่ตรงกับแอปนี้ อัปเดตแอปแล้วลองใหม่"))
                }
                try data.write(to: kept, options: .atomic)
                result.append((file.name, data))
            }
            progress(Double(index + 1) / Double(files.count))
        }
        return result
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

    /// The accessory identity this phone already uses, as the dash program reads it.
    static func identityFiles(_ identity: AccessoryIdentity) throws -> [(name: String, data: Data)] {
        guard let key = try? identity.privateKeyX963(),
              let pem = try? P256.Signing.PrivateKey(x963Representation: key).pemRepresentation else {
            throw SetupError(String(localized: "ใช้ตัวตน MFi ในเครื่องนี้ไม่ได้"))
        }
        return [("certificate.p7b", identity.certificateChain), ("key.pem", Data((pem + "\n").utf8))]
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
        case openPage, connecting, confirm, showing, refused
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
            switch name {
            case "WAIT_PAGE", "INIT": self = .openPage
            case "CONNECTING", "BLUETOOTH", "WAIT_WIFI", "CONTROL", "WIFI_IAP2", "IAP2_READY", "AUTHENTICATED":
                self = .connecting
            case "CONFIRM": self = .confirm
            case "PICTURE": self = .showing
            case "REFUSED": self = .refused
            default: self = .problem(name)
            }
        }
    }
}

/// check → test picture → the rider's answers → find the iPhone → install. Until "install" every
/// file is in the dash's memory.
@MainActor
final class DashCarPlaySetup: ObservableObject {
    enum Question: Hashable { case seen, speed }
    enum Problem: Hashable { case bluetooth, screen, notSeen, coversSpeed }

    enum Phase: Hashable {
        case intro
        case checking
        case asking(Question)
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
        guard !DashCarPlay.isInstalled, phase != .intro, phase != .removed else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let shell = try? HandlebarKeysSetup.connectToDash() else { return }
            _ = try? shell.run("rm -rf \(DashCarPlay.directory)", timeout: 10)
            shell.close()
        }
    }

    // MARK: Check and test picture

    func check() {
        begin(.checking, retry: { [weak self] in self?.check() }, steps: [
            step("download", String(localized: "ดาวน์โหลด")),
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
                let files = try await download()
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.3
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
        case (.speed, true): phase = .findPhone
        case (.speed, false): phase = .notYet(.coversSpeed)
        }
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
                if DashCarPlay.isInstalled { try await sendScript() }
                try await perform("connect") {
                    let shell = try HandlebarKeysSetup.connectToDash()
                    defer { shell.close() }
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

    func install(for phone: DashCarPlay.Phone) {
        let changing = DashCarPlay.isInstalled
        begin(.installing, retry: { [weak self] in self?.install(for: phone) }, steps: [
            step("connect", String(localized: "เชื่อมต่อจอ")),
            step("install", changing ? String(localized: "เปลี่ยน iPhone") : String(localized: "ติดตั้งและเปิดใช้งาน")),
        ])
        Task {
            do {
                var identity: [(name: String, data: Data)] = []
                if !changing {
                    identity = try DashCarPlay.identityFiles(try await AccessoryIdentityStore.loadOrProvision())
                }
                let extra = identity
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.3
                let out = try await perform("install") { () -> String in
                    let used = try shell.run("sh \(DashCarPlay.script) use \(phone.id)", timeout: 40).output
                    guard HandlebarKeysSetup.verdict(used) == "OK use" else { return used }
                    guard !changing else { return "OK install" }
                    let folder = DashCarPlay.directory + "/mfi"
                    _ = try shell.sh("mkdir -p \(folder) && chmod 700 \(folder)")
                    for (name, data) in extra { try shell.put(data, to: "\(folder)/\(name)") }
                    let out = try shell.run("sh \(DashCarPlay.script) install", timeout: 90).output
                    _ = try? shell.run("rm -rf \(folder)", timeout: 10)
                    return out
                }
                guard HandlebarKeysSetup.verdict(out) == "OK install" else {
                    mark("install", .failed)
                    throw failure(out, String(localized: "ติดตั้งไม่สำเร็จ จอยังเหมือนเดิม"))
                }
                DashCarPlay.isInstalled = true
                await finish(.installed)
                watch()
            } catch {
                fail(error)
            }
        }
    }

    func remove() {
        watching?.cancel()
        begin(.removing, retry: { [weak self] in self?.remove() }, steps: [
            step("connect", String(localized: "เชื่อมต่อจอ")), step("remove", String(localized: "ถอน CarPlay ออกจากจอ")),
        ])
        Task {
            do {
                let script = try await self.script()
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.4
                try await perform("remove") { try Self.remove(with: shell, script: script) }
                await finish(.removed)
            } catch {
                fail(error)
            }
        }
    }

    private nonisolated static func remove(with shell: ClusterShell, script: Data) throws {
        _ = try shell.sh("mkdir -p \(DashCarPlay.directory)")
        try shell.put(script, to: DashCarPlay.script)
        let out = try shell.run("sh \(DashCarPlay.script) remove; rm -rf \(DashCarPlay.directory)", timeout: 60).output
        guard HandlebarKeysSetup.verdict(out) == "OK remove" else {
            throw SetupError(String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
        }
        DashCarPlay.isInstalled = false
    }

    /// Together with the button reader, which it follows (HandlebarKeysSetup).
    nonisolated static func removeIfInstalled(with shell: ClusterShell) throws {
        guard DashCarPlay.isInstalled else { return }
        // the installed files and the owner's identity, by name: the script may not be on the phone
        let out = try shell.run("""
        for p in $(pidof rx368); do kill $p; done; sleep 2; \
        rm -rf /usr/bin/rx368 /usr/bin/worker368 /usr/bin/mdnsd368 /etc/init.d/S98carplay368 /etc/carplay368.conf \
        /data/carplay368 \(DashCarPlay.directory); sync; [ ! -e /usr/bin/rx368 ] && [ ! -e /data/carplay368 ]
        """, timeout: 30)
        guard out.status == 0 else { throw SetupError(String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง")) }
        DashCarPlay.isInstalled = false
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

    /// The check, the answers and which dash it is, as `<model>-carplay-<id>.zip`.
    func sendReport() {
        guard report == .idle || report == .kept else { return }
        report = .working
        let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let model = DashModel.saved
        let text = "model \(model?.id ?? "?")\napp \(app)\n\(DashCarPlay.withoutAddresses(checkOutput))\n"
        Task {
            if packed == nil {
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
    }

    // MARK: Steps

    private func download() async throws -> [(name: String, data: Data)] {
        mark("download", .running)
        do {
            let files = try await DashCarPlay.download { done in
                Task { @MainActor [weak self] in self?.progress = 0.25 * done }
            }
            mark("download", .done)
            return files
        } catch {
            mark("download", .failed)
            throw error
        }
    }

    private func script() async throws -> Data {
        let files = try await DashCarPlay.download { _ in }
        guard let script = files.first(where: { $0.name == "carplay368_setup.sh" }) else {
            throw SetupError(String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
        }
        return script.data
    }

    /// Only the script: the installed programs are used.
    private func sendScript() async throws {
        let script = try await self.script()
        try await HandlebarKeysSetup.offMain {
            let shell = try HandlebarKeysSetup.connectToDash()
            defer { shell.close() }
            _ = try shell.sh("rm -rf \(DashCarPlay.directory) && mkdir -p \(DashCarPlay.directory)")
            try shell.put(script, to: DashCarPlay.script)
        }
    }

    private func upload(_ files: [(name: String, data: Data)], with shell: ClusterShell) async throws {
        let all = files + [("carplay368.conf", DashCarPlay.settings(for: .saved))]
        try await perform("upload") {
            _ = try shell.sh("rm -rf \(DashCarPlay.directory) && mkdir -p \(DashCarPlay.directory)")
            let total = Double(all.reduce(0) { $0 + $1.data.count })
            var sent = 0.0
            for (name, data) in all {
                let before = sent
                try shell.put(data, to: "\(DashCarPlay.directory)/\(name)") { fraction in
                    let done = 0.3 + 0.45 * (before + fraction * Double(data.count)) / total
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
