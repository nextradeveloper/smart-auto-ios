import ExternalAccessory
import Foundation
import UIKit

/// Drives carplay368_setup.sh on the dash. One press installs CarPlay: the test picture, one
/// question, done. From then on the page shows the way to the first connection as the dash goes it.
/// Until the rider has seen the test picture every file is in the dash's memory.
@MainActor
final class DashCarPlaySetup: ObservableObject {
    enum Phase: Hashable {
        case intro
        case installing    // up to the test picture; an update goes through to the end
        case asking        // did the rider see it, and the speed as well?
        case finishing     // what was seen is installed
        case connecting    // installed: the dash looks for the iPhone, and this page shows how far it is
        case forgetting    // the iPhone it is paired with
        case removing
        case removed
        case failed(String)
    }

    @Published private(set) var phase: Phase = DashCarPlay.isInstalled && !DashCarPlay.isOutdated ? .connecting : .intro
    @Published private(set) var steps: [HandlebarKeysSetup.Step] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var report: HandlebarKeysSetup.PortCheck = .idle
    /// How far the dash is; nil while it does not answer.
    @Published private(set) var stage: DashCarPlay.Stage?
    /// Whether the iPhone has been, or is being, paired with the dash for the first time.
    @Published private(set) var isNewPhone = true
    @Published private(set) var knowsPhone = false

    /// What the script said last, and what happened on this page, for the report.
    private var output = ""
    private var history: [String] = []
    private let opened = Date()
    private var packed: URL?
    private var retry: (() -> Void)?
    private var watching: Task<Void, Never>?
    /// iOS's list of accessories opens by itself once; after that the rider has the button.
    private var hasOffered = false
    /// The dash calls an iPhone that does not come: that one may have lost the pairing, and is to be chosen again.
    @Published private(set) var callsInVain = false
    private var looksWhileCalling = 0
    private var isChoosing = false

    nonisolated init() {}

    var isWorking: Bool { [.installing, .finishing, .forgetting, .removing].contains(phase) }

    var activeStep: String? {
        (steps.first { $0.state == .running } ?? steps.last { $0.state == .done })?.id
    }

    func open() {
        if phase == .connecting { watch() }
    }

    func close() {
        watching?.cancel()
        watching = nil
        // files sent and not installed
        guard phase == .asking else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let shell = try? HandlebarKeysSetup.connectToDash() else { return }
            _ = try? shell.run("rm -rf \(DashCarPlay.directory)", timeout: 10)
            shell.close()
        }
    }

    func tryAgain() { retry?() }

    // MARK: Install, forget, remove

    func install() {
        let isUpdate = DashCarPlay.isInstalled
        begin(.installing, retry: { [weak self] in self?.install() }, steps: [
            Self.step("upload", String(localized: "ส่งไฟล์ไปที่จอ")),
        ] + (isUpdate ? [Self.step("install", String(localized: "ติดตั้งและเปิดใช้งาน"))] : [
            Self.step("check", String(localized: "ตรวจบลูทูธและจอ")),
            Self.step("show", String(localized: "แสดงภาพ 8 วินาที")),
        ]))
        Task {
            do {
                let files = try DashCarPlay.files()
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.05
                try await bringKeys(with: shell)
                progress = 0.2
                try await upload(files, with: shell)
                progress = 0.7
                if isUpdate {
                    try await putOn(with: shell)
                } else {
                    try await check(with: shell)
                    progress = 0.8
                    try await showPicture(with: shell)
                }
            } catch {
                fail(error)
            }
        }
    }

    /// The test picture again; the files are on the dash already.
    func showAgain() {
        begin(.installing, retry: { [weak self] in self?.install() }, steps: [
            Self.step("show", String(localized: "แสดงภาพ 8 วินาที")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.5
                try await showPicture(with: shell)
            } catch {
                fail(error)
            }
        }
    }

    func answer(seen: Bool) {
        note("seen \(seen ? "yes" : "no")")
        guard seen else {
            close()
            retry = { [weak self] in self?.install() }
            return fail(SetupError(String(localized: "จอนี้ยังใช้ไม่ได้ ยังไม่ได้ติดตั้งอะไร")))
        }
        begin(.finishing, retry: { [weak self] in self?.install() }, steps: [
            Self.step("install", String(localized: "ติดตั้งและเปิดใช้งาน")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.3
                try await putOn(with: shell)
            } catch {
                fail(error)
            }
        }
    }

    /// For another iPhone: the dash looks for one again.
    func forgetPhone() {
        begin(.forgetting, retry: { [weak self] in self?.forgetPhone() }, steps: [
            Self.step("forget", String(localized: "ลืม iPhone เครื่องเดิม")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.4
                output = try await perform("forget") { try Self.run("forget", with: shell) }
                guard HandlebarKeysSetup.verdict(output) == "OK forget" else {
                    throw refusal(String(localized: "เปลี่ยน iPhone ไม่สำเร็จ ลองอีกครั้ง"))
                }
                await finish(.connecting)
            } catch {
                fail(error)
            }
        }
    }

    func remove() {
        begin(.removing, retry: { [weak self] in self?.remove() }, steps: [
            Self.step("remove", String(localized: "ถอน CarPlay ออกจากจอ")),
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

    /// Takes CarPlay and its identity off the dash, whether they are there or not. Also
    /// together with the button reader, which CarPlay follows (HandlebarKeysSetup).
    nonisolated static func remove(with shell: ClusterShell) throws {
        guard HandlebarKeysSetup.verdict(try run("remove", with: shell)) == "OK remove" else {
            throw SetupError(String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
        }
        DashCarPlay.installedBuild = nil
    }

    // MARK: The parts of an installation

    /// CarPlay reads the page and the buttons from zt_keyd.
    private func bringKeys(with shell: ClusterShell) async throws {
        guard try await !HandlebarKeysSetup.offMain({ try HandlebarKeysSetup.hasKeys(with: shell) }) else { return }
        steps.insert(Self.step("keys", String(localized: "อัปเดตตัวส่งบนจอ")), at: 1)
        try await perform("keys") {
            try HandlebarKeysSetup.bringKeys(with: shell) { fraction in
                Task { @MainActor [weak self] in self?.progress = 0.05 + 0.15 * fraction }
            }
        }
    }

    private func upload(_ files: [(name: String, data: Data)], with shell: ClusterShell) async throws {
        try await perform("upload") {
            _ = try shell.sh("rm -rf \(DashCarPlay.directory) && mkdir -p \(DashCarPlay.directory)")
            let total = Double(files.reduce(0) { $0 + $1.data.count })
            var sent = 0.0
            for (name, data) in files {
                let before = sent
                try shell.put(data, to: "\(DashCarPlay.directory)/\(name)") { fraction in
                    let done = 0.2 + 0.5 * (before + fraction * Double(data.count)) / total
                    Task { @MainActor [weak self] in self?.progress = done }
                }
                sent += Double(data.count)
            }
        }
    }

    private func check(with shell: ClusterShell) async throws {
        try await script("check", with: shell, step: "check")
        switch HandlebarKeysSetup.verdict(output) {
        case "OK check": return
        case "FAIL nobluetooth": throw refusal(String(localized: "บลูทูธบนจอไม่ตอบ ยังไม่ได้ติดตั้งอะไร"), at: "check")
        case "FAIL noscreen": throw refusal(String(localized: "จอนี้ยังแสดงภาพไม่ได้"), at: "check")
        case "FAIL nohotspot":
            throw refusal(String(localized: "Wi-Fi ของจอยังไม่พร้อม รอสักครู่แล้วลองอีกครั้ง"), at: "check")
        default: throw refusal(String(localized: "ตรวจจอไม่สำเร็จ ลองอีกครั้ง"), at: "check")
        }
    }

    private func showPicture(with shell: ClusterShell) async throws {
        try await script("demo 8", with: shell, step: "show")
        guard HandlebarKeysSetup.verdict(output) == "OK demo" else {
            throw refusal(String(localized: "จอนี้ยังแสดงภาพไม่ได้"), at: "show")
        }
        phase = .asking
    }

    private func putOn(with shell: ClusterShell) async throws {
        let identity = try DashCarPlay.identityFiles(), conf = DashCarPlay.settings()
        let (said, isThere) = try await perform("install") { () -> (String, Bool) in
            let folder = DashCarPlay.directory + "/mfi"
            _ = try shell.sh("mkdir -p \(folder) && chmod 700 \(folder)")
            try shell.put(conf, to: DashCarPlay.directory + "/carplay368.conf")
            for (name, data) in identity { try shell.put(data, to: "\(folder)/\(name)") }
            let said = try shell.run("sh \(DashCarPlay.script) install; rm -rf \(DashCarPlay.directory)", timeout: 90).output
            return (said, try shell.run("test -x /usr/bin/rx368", timeout: 10).status == 0)
        }
        output += "\n" + said
        guard HandlebarKeysSetup.verdict(said) == "OK install" else {
            // the script leaves the earlier build or nothing, never half of one
            if !isThere { DashCarPlay.installedBuild = nil }
            throw refusal(isThere ? String(localized: "อัปเดตไม่สำเร็จ จอยังใช้รุ่นเดิม")
                              : String(localized: "ติดตั้งไม่สำเร็จ จอยังเหมือนเดิม"), at: "install")
        }
        DashCarPlay.installedBuild = DashCarPlay.build
        DashCarPlaySettings.shared.sent(conf)
        await finish(.connecting)
    }

    /// Runs a command that needs the files sent before, and adds what it says to the report.
    private func script(_ command: String, with shell: ClusterShell, step: String) async throws {
        let said = try await perform(step) { try shell.run("sh \(DashCarPlay.script) \(command)", timeout: 60).output }
        output += "\n" + said
    }

    /// Runs a command of the script that needs no other file.
    private nonisolated static func run(_ command: String, with shell: ClusterShell) throws -> String {
        _ = try shell.sh("rm -rf \(DashCarPlay.directory) && mkdir -p \(DashCarPlay.directory)")
        try shell.put(try DashCarPlay.file("carplay368_setup.sh"), to: DashCarPlay.script)
        return try shell.run("sh \(DashCarPlay.script) \(command); rm -rf \(DashCarPlay.directory)", timeout: 60).output
    }

    // MARK: The way to the first connection

    /// Asks the dash how far it is, every second while the page is open. The rider goes to the
    /// iPhone's settings meanwhile, and the connection to the dash is made anew after that.
    private func watch() {
        watching?.cancel()
        stage = nil
        watching = Task { [weak self] in
            try? await DashNetwork.shared.reach()
            var shell: ClusterShell?
            while !Task.isCancelled {
                let current = shell
                let answer = try? await HandlebarKeysSetup.offMain { () -> (ClusterShell, String) in
                    let shell = try current ?? HandlebarKeysSetup.connectToDash()
                    do {
                        return (shell, try shell.run(DashCarPlay.look, timeout: 5).output)
                    } catch {
                        shell.close()
                        throw error
                    }
                }
                shell = answer?.0
                if !Task.isCancelled { self?.see(answer?.1) }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            shell?.close()
        }
    }

    private func see(_ status: String?) {
        let now = status.map(DashCarPlay.Stage.init(status:))
        if let status { knowsPhone = DashCarPlay.knowsPhone(status) }
        switch now {
        case .choose, .pair: isNewPhone = true
        case .calling: isNewPhone = false
        case .openPage: isNewPhone = !knowsPhone
        default: break
        }
        switch now {
        case .calling: looksWhileCalling += 1
        case nil, .problem: break
        default: looksWhileCalling = 0
        }
        if callsInVain != (looksWhileCalling > 15) { callsInVain.toggle() }
        guard now != stage else { return }
        stage = now
        note("dash: \(now.map { "\($0)" } ?? "no answer")")
        if now == .choose, !hasOffered, UIApplication.shared.applicationState == .active { choose() }
    }

    /// iOS's own list of accessories nearby, over this page. The iPhone calls the one that is chosen, so
    /// nobody has to open its Bluetooth settings, where the dash looks for it as well.
    func choose() {
        guard !isChoosing else { return }
        hasOffered = true
        isChoosing = true
        note("list opened")
        let dash = NSPredicate(format: "SELF BEGINSWITH[c] %@", "ZONTES")
        EAAccessoryManager.shared().showBluetoothAccessoryPicker(withNameFilter: dash) { error in
            let answer = error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" } ?? "chosen"
            Task { @MainActor [weak self] in
                self?.isChoosing = false
                self?.note("list: \(answer)")
            }
        }
    }

    // MARK: Report

    /// What the dash says of CarPlay, to the team as `<model>-carplay-<id>.zip` (or kept until the
    /// phone has internet).
    func sendReport() {
        guard report == .idle || report == .kept else { return }
        report = .working
        Task { await send() }
    }

    /// Leaves `report` as `.sent`, `.kept`, or `.idle` when there is no file to send.
    private func send() async {
        if packed == nil {
            await askDash()
            let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            let model = DashModel.saved
            let text = "model \(model?.id ?? "?")\napp \(app)\nphone \(Self.phone)\n"
                + "build \(DashCarPlay.build), on the dash \(DashCarPlay.installedBuild ?? "none")\n"
                + "\(history.joined(separator: "\n"))\n\(DashCarPlay.withoutAddresses(output))\n"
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

    /// Model identifier and iOS version, for telling apart failures that only some phones have.
    private static var phone: String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(model) iOS \(UIDevice.current.systemVersion)"
    }

    private func askDash() async {
        do {
            let status = try await HandlebarKeysSetup.offMain {
                let shell = try HandlebarKeysSetup.connectToDash()
                defer { shell.close() }
                return try Self.run("status", with: shell)
            }
            output += "\n" + status
        } catch {
            note("status: \(error.localizedDescription)")
        }
    }

    // MARK: Steps

    private static func step(_ id: String, _ title: String) -> HandlebarKeysSetup.Step {
        HandlebarKeysSetup.Step(id: id, title: title)
    }

    /// Every job starts by connecting.
    private func begin(_ phase: Phase, retry: @escaping () -> Void, steps: [HandlebarKeysSetup.Step]) {
        watching?.cancel()
        watching = nil
        self.phase = phase
        self.retry = retry
        self.steps = [Self.step("connect", String(localized: "เชื่อมต่อจอ"))] + steps
        progress = 0
        if phase == .installing { output = "" }
        report = .idle
        packed = nil
        hasOffered = false
        note("\(phase)")
    }

    private func perform<T>(_ id: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        mark(id, .running)
        do {
            if id == "connect" { try await DashNetwork.shared.reach() }   // joins the bike's Wi-Fi if need be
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
        if phase == .connecting { watch() }
    }

    /// What the rider is told when the script says no; its own reason goes to the log for the team.
    private func refusal(_ message: String, at step: String? = nil) -> SetupError {
        if let step { mark(step, .failed) }
        EventLog.record("DASH", "Dash CarPlay: \(DashCarPlay.withoutAddresses(HandlebarKeysSetup.verdict(output)))")
        return SetupError(message)
    }

    private func fail(_ error: Error) {
        note("failed: \(error.localizedDescription)")
        phase = .failed(error.localizedDescription)
    }

    private func note(_ line: String) {
        history.append("\(Int(Date().timeIntervalSince(opened))) s \(line)")
    }
}
