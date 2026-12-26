import Foundation

/// The rear camera on the dash while a turn signal or the hazard lights are on (bundled in ztkeyd/, built and tested in
/// the Zontes project's tools/zt_cam). zt_dvr.so, loaded into the dash's own camera program, draws
/// the rear picture as a mirrored box in the middle of the screen, over any theme, while zt_cam
/// says so; zt_cam follows zt_keyd's TURN lines. The recordings are not touched.
///
/// With it, if the rider wants: the blind-spot warning. zt_blind finds the vehicles in the same pictures,
/// and tabs at the edges of the dash say on which side one is. It is sold: BlindSpotShop.
enum RearCamera {
    private static let installedKey = "rearCameraInstalled"
    private static let sumsKey = "rearCameraSums"
    private static let blindSpotKey = "blindSpotInstalled"
    private static let waitsForKeyKey = "rearCameraWaitsForKey"
    private static let bringsBlindSpotKey = "rearCameraBringsBlindSpot"

    /// The files are on the dash, but its camera program takes them at its next start: the rider is to turn the key.
    static var waitsForKey: Bool {
        get { UserDefaults.standard.bool(forKey: waitsForKeyKey) }
        set { UserDefaults.standard.set(newValue, forKey: waitsForKeyKey) }
    }

    /// The blind-spot warning comes with the first picture: it was asked for together with the camera.
    static var bringsBlindSpot: Bool {
        get { UserDefaults.standard.bool(forKey: bringsBlindSpotKey) }
        set { UserDefaults.standard.set(newValue, forKey: bringsBlindSpotKey) }
    }

    /// Whether the rider has the blind-spot warning. It goes with the camera, and comes back with its update.
    static var hasBlindSpot: Bool {
        get { UserDefaults.standard.bool(forKey: blindSpotKey) }
        set { UserDefaults.standard.set(newValue, forKey: blindSpotKey) }
    }

    static var isInstalled: Bool { UserDefaults.standard.bool(forKey: installedKey) }

    /// Whether the dash has other files than this app brings.
    static var isOutdated: Bool { isInstalled && UserDefaults.standard.string(forKey: sumsKey) != sums }

    /// Notes that this app's files are on the dash, or that none are.
    static func note(installed: Bool) {
        UserDefaults.standard.set(installed, forKey: installedKey)
        UserDefaults.standard.set(installed ? sums : nil, forKey: sumsKey)
        waitsForKey = false
        bringsBlindSpot = false
    }

    /// For the dash tab: how far it is, or nothing before the install.
    static var state: String {
        if waitsForKey { return String(localized: "รอปิดเปิดกุญแจ") }
        if isOutdated { return String(localized: "มีอัปเดต") }
        return isInstalled ? String(localized: "ติดตั้งแล้ว") : ""
    }

    /// The md5.txt of this app's files.
    private static let sums: String? = {
        guard let list = try? files().last?.data else { return nil }
        return String(decoding: list, as: UTF8.self)
    }()

    static let directory = "/tmp/ztcam"
    static let script = "/tmp/ztcam/ztcam_setup.sh"

    /// A camera file: the verified copy fetched from Supabase (component ztcam) if there is one, else the
    /// copy built into the app. The camera files are bundled in the same ztkeyd/ folder as zt_keyd's.
    static func file(_ name: String, in bundle: Bundle = .main) throws -> Data {
        try DashFileSync.data(for: name, component: "ztcam", bundledIn: "ztkeyd", bundle: bundle)
    }

    /// The files sent to the dash, in order.
    static func files(from bundle: Bundle = .main) throws -> [(name: String, data: Data)] {
        let binary = try file("zt_cam", in: bundle)
        let library = try file("zt_dvr.so", in: bundle)
        let initScript = try file("S98ztcam", in: bundle)
        let sums = "\(ClusterShell.md5(binary))  zt_cam\n\(ClusterShell.md5(library))  zt_dvr.so\n"
            + "\(ClusterShell.md5(initScript))  S98ztcam\n"
        return [("zt_cam", binary), ("zt_dvr.so", library), ("S98ztcam", initScript),
                ("ztcam_setup.sh", try file("ztcam_setup.sh", in: bundle)),
                ("md5.txt", Data(sums.utf8))]
    }

    /// The files of the blind-spot warning, for the script's "blind".
    static func blindSpotFiles(_ goods: BlindSpotShop.Goods, from bundle: Bundle = .main) throws -> [(name: String, data: Data)] {
        let sums = "\(ClusterShell.md5(goods.program))  zt_blind\n\(ClusterShell.md5(goods.licence))  zt_blind.lic\n"
        return [("zt_blind", goods.program), ("zt_blind.lic", goods.licence),
                ("ztcam_setup.sh", try file("ztcam_setup.sh", in: bundle)),
                ("md5.txt", Data(sums.utf8))]
    }

    /// What the rider is told for the script's last line, when it is not OK.
    static func advice(for verdict: String) -> String {
        switch verdict {
        case "FAIL nocamera": String(localized: "ไม่พบกล้องบนจอนี้")
        case "FAIL nopicture": String(localized: "กล้องหลังไม่ส่งภาพ")
        case "FAIL nodraw": String(localized: "จอนี้ยังแสดงภาพไม่ได้")
        case "FAIL noroom": String(localized: "ที่ว่างบนจอไม่พอ")
        case "FAIL nolicence": String(localized: "สิทธิ์ที่ซื้อไม่ตรงกับจอนี้")
        case "FAIL nostart": String(localized: "ปิดแล้วเปิดกุญแจ 1 ครั้ง ให้กล้องของรถเริ่มใหม่")
        default: String(localized: "ติดตั้งไม่สำเร็จ จอยังเหมือนเดิม")
        }
    }
}

/// Drives ztcam_setup.sh on the dash. One press installs the camera, the rider turns the key once, the
/// picture shows for 8 s, then one question: a picture the rider did not see is taken off again. The
/// script itself puts the dash back as it was when a step fails. Whatever goes wrong, the team can be told.
@MainActor
final class RearCameraSetup: ObservableObject {
    enum Phase: Hashable {
        case intro
        case installing
        case turningKey    // also when the page is opened again before that
        case asking        // did the rider see it?
        case addingBlindSpot   // its last step shows the tabs
        case askingBlindSpot
        case removingBlindSpot
        case installed
        case showing       // the picture again
        case removing
        case removed
        case failed(String)
    }

    @Published private(set) var phase: Phase =
        !RearCamera.isInstalled || RearCamera.isOutdated ? .intro : RearCamera.waitsForKey ? .turningKey : .installed
    @Published private(set) var steps: [HandlebarKeysSetup.Step] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var report: HandlebarKeysSetup.PortCheck = .idle
    /// The turn signal as the dash reports it now, while the page of an installed camera is open.
    @Published private(set) var turn: TurnSignal?
    /// What the rider has to do about the Wi-Fi while the app waits for the key.
    @Published private(set) var wifiHint = ""
    /// The dash does not answer while the app waits for the key: it is off, or starting.
    @Published private(set) var isDashOff = false
    /// The rider came for the blind-spot warning: it is installed together with the camera.
    @Published private(set) var wantsBlindSpot = false
    /// The dash has just shown the tabs, too: one question for both.
    @Published private(set) var showedTabs = false
    /// Fetched before anything is installed, for after the key.
    private var fetched: (dash: String, goods: BlindSpotShop.Goods)?

    /// What the script said last, and what happened on this page, for the report.
    private var output = ""
    private var history: [String] = []
    private let opened = Date()
    private var packed: URL?
    private var retry: (() -> Void)?
    private var signals: DashKeyClient?
    private var waiting: Task<Void, Never>?

    nonisolated init() {}

    /// The blind-spot warning is on the dash.
    @Published private(set) var hasBlindSpot = RearCamera.hasBlindSpot
    /// The name of a dash whose rider is asked to buy it.
    @Published var buyingFor: String?
    /// The page before that: whether it is on sale.
    @Published var asksShop = false

    var isWorking: Bool { [.installing, .showing, .removing, .addingBlindSpot, .removingBlindSpot].contains(phase) }

    var activeStep: String? {
        (steps.first { $0.state == .running } ?? steps.last { $0.state == .done })?.id
    }

    func open(wantsBlindSpot: Bool = false) {
        self.wantsBlindSpot = (wantsBlindSpot || RearCamera.bringsBlindSpot) && !hasBlindSpot
        if phase == .turningKey {
            RearCamera.bringsBlindSpot = self.wantsBlindSpot
            return waitForKey()
        }
        guard phase == .installed else { return }
        if goOnToBlindSpot() { return }
        listen()
        guard hasBlindSpot, let dash = BlindSpotShop.lastDash else { return }
        Task {
            if await BlindSpotShop.isTakenBack(for: dash), phase == .installed, hasBlindSpot { removeBlindSpot() }
        }
    }

    func close() {
        waiting?.cancel()
        waiting = nil
        signals?.stop()
        signals = nil
    }

    func tryAgain() { retry?() }

    // MARK: Install, show, remove

    private var pictureSteps: [HandlebarKeysSetup.Step] {
        [Self.step("show", String(localized: "แสดงภาพ 8 วินาที"))]
            + (hasBlindSpot || wantsBlindSpot ? [Self.step("tabs", String(localized: "แสดงแถบเตือนมุมอับ"))] : [])
    }

    private static var keyStep: HandlebarKeysSetup.Step { step("key", String(localized: "ปิดแล้วเปิดกุญแจ")) }

    func installCameraOnly() {
        wantsBlindSpot = false
        install()
    }

    func install() {
        let licence = wantsBlindSpot ? [Self.step("licence", String(localized: "โหลดไฟล์ที่ซื้อไว้"))] : []
        begin(.installing, retry: { [weak self] in self?.install() },
              steps: licence + [Self.step("upload", String(localized: "ส่งไฟล์ไปที่จอ")), Self.keyStep])
        Task {
            var dash: String?
            do {
                let files = try RearCamera.files()
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.1
                if wantsBlindSpot {   // one who has not bought it learns that before anything is changed
                    let name = try await offMain { try BlindSpotShop.dashName(with: shell) }
                    dash = name
                    _ = try await goods(for: name)
                }
                if try await !HandlebarKeysSetup.offMain({ try HandlebarKeysSetup.hasKeys(with: shell) }) {
                    steps.insert(Self.step("keys", String(localized: "อัปเดตตัวส่งบนจอ")), at: steps.count - 2)
                    try await perform("keys") {
                        try HandlebarKeysSetup.bringKeys(with: shell) { fraction in
                            Task { @MainActor [weak self] in self?.progress = 0.1 + 0.25 * fraction }
                        }
                    }
                }
                progress = 0.4
                try await upload(files, with: shell)
                progress = 0.7
                let turnsKey = try await runInstall(with: shell)
                RearCamera.note(installed: true)
                RearCamera.waitsForKey = turnsKey
                RearCamera.bringsBlindSpot = turnsKey && wantsBlindSpot
                if turnsKey { return waitForKey() }
                steps = Array(steps.dropLast()) + pictureSteps
                mark("show", .done)
                try await bringBlindSpot(with: shell)
                arrive(.asking)
            } catch let refusal as BlindSpotShop.Refusal where refusal.code == "NO_LICENCE" {
                phase = .intro
                buyingFor = dash
            } catch {
                fail(error)
            }
        }
    }

    /// Looks again and again whether the dash has been started since the install, then goes on by itself.
    private func waitForKey() {
        phase = .turningKey
        steps = [Self.keyStep] + pictureSteps
        progress = 0.7
        wifiHint = ""
        isDashOff = false
        mark("key", .running)
        waiting?.cancel()
        waiting = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                do {
                    try await DashNetwork.shared.reach()
                    let turned = try await HandlebarKeysSetup.offMain { try Self.keyWasTurned() }
                    guard !Task.isCancelled, let self else { return }
                    self.wifiHint = ""
                    self.isDashOff = false
                    if turned { return self.seeFirstPicture() }
                } catch {   // the dash is off, or starting
                    guard !Task.isCancelled else { return }
                    self?.isDashOff = true
                    if !DashWiFi.canJoin { self?.wifiHint = error.localizedDescription }
                }
            }
        }
    }

    private nonisolated static func keyWasTurned() throws -> Bool {
        let shell = try HandlebarKeysSetup.connectToDash()
        defer { shell.close() }
        return try !shell.sh("[ \"$(cat /etc/zt_cam.first 2> /dev/null)\" = \"$(cat /proc/sys/kernel/random/boot_id)\" ] && echo same; true")
            .contains("same")
    }

    private func seeFirstPicture() {
        waiting = nil
        phase = .showing
        retry = { [weak self] in
            guard let self else { return }
            self.report = .idle
            self.packed = nil
            self.seeFirstPicture()
        }
        note("key turned")
        mark("key", .done)
        mark("show", .waiting)
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.8
                try await offMain { try Self.sendScript(with: shell) }
                try await runScript("show", with: shell)
                RearCamera.waitsForKey = false
                RearCamera.bringsBlindSpot = false
                try await bringBlindSpot(with: shell)
                arrive(.asking)
            } catch {
                fail(error)
            }
        }
    }

    /// After the camera's picture: for one who asked for both, or had the warning before an update of the camera.
    private func bringBlindSpot(with shell: ClusterShell) async throws {
        guard hasBlindSpot || wantsBlindSpot else { return }
        do {
            try await addTabs(with: shell, dash: try await offMain { try BlindSpotShop.dashName(with: shell) })
        } catch let refusal as BlindSpotShop.Refusal where refusal.code == "NO_LICENCE" {
            _ = try await offMain { try Self.run("noblind", with: shell) }
            setBlindSpot(false)
            wantsBlindSpot = false
        }
    }

    /// The picture again, of what is installed.
    func show() {
        begin(.showing, retry: { [weak self] in self?.show() }, steps: [
            Self.step("show", String(localized: "แสดงภาพ 8 วินาที")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.5
                try await offMain { try Self.sendScript(with: shell) }
                try await runScript("show", with: shell)
                arrive(.asking)
            } catch {
                fail(error)
            }
        }
    }

    func answer(seen: Bool) {
        note("seen \(seen ? "yes" : "no")")
        guard seen else { return takeOff() }
        if showedTabs { wantsBlindSpot = false }
        if !goOnToBlindSpot() { arrive(.installed) }
    }

    /// The picture was there, the tabs were not.
    func answerCameraOnly() {
        note("seen camera only")
        wantsBlindSpot = false
        removeBlindSpot()
    }

    /// Once for each time the page is opened for it.
    private func goOnToBlindSpot() -> Bool {
        guard wantsBlindSpot else { return false }
        wantsBlindSpot = false
        addBlindSpot()
        return true
    }

    // MARK: The blind-spot warning

    /// The rider wants it. One who has it on the phone already needs no shop.
    func wantBlindSpot() {
        if let dash = BlindSpotShop.lastDash, BlindSpotShop.kept(for: dash) != nil { addBlindSpot() } else { asksShop = true }
    }

    /// The shop is done with: on with what the rider came for.
    func goOnFromShop() {
        if phase == .installed { return addBlindSpot() }
        wantsBlindSpot = true
        install()
    }

    func addBlindSpot() {
        begin(.addingBlindSpot, retry: { [weak self] in self?.addBlindSpot() }, steps: [
            Self.step("licence", String(localized: "โหลดไฟล์ที่ซื้อไว้")),
            Self.step("upload", String(localized: "ส่งไฟล์ไปที่จอ")),
            Self.step("tabs", String(localized: "แสดงแถบเตือนมุมอับ")),
        ])
        Task {
            var dash: String?
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.1
                let name = try await offMain { try BlindSpotShop.dashName(with: shell) }
                dash = name
                try await addTabs(with: shell, dash: name)
                arrive(.askingBlindSpot)
            } catch let refusal as BlindSpotShop.Refusal where refusal.code == "NO_LICENCE" {
                arrive(.installed)
                buyingFor = dash
            } catch {
                fail(error)
            }
        }
    }

    /// The licence and the program of this dash, fetched once for each time the page is open.
    private func goods(for dash: String) async throws -> BlindSpotShop.Goods {
        mark("licence", .running)
        do {
            let goods: BlindSpotShop.Goods
            if let fetched, fetched.dash == dash { goods = fetched.goods } else { goods = try await BlindSpotShop.goods(for: dash) }
            fetched = (dash, goods)
            mark("licence", .done)
            return goods
        } catch {
            mark("licence", .failed)
            throw error
        }
    }

    /// Leaves it on the dash, watching, after each of its tabs was shown once.
    private func addTabs(with shell: ClusterShell, dash: String) async throws {
        let goods = try await self.goods(for: dash)
        progress = 0.4
        try await upload(try RearCamera.blindSpotFiles(goods), with: shell)
        progress = 0.7
        try await perform("tabs") {
            let out = try shell.run("sh \(RearCamera.script) blind; rm -rf \(RearCamera.directory)", timeout: 90).output
            let verdict = HandlebarKeysSetup.verdict(out)
            Task { @MainActor [weak self] in self?.output += "\n" + out }
            guard verdict == "OK blind" else {
                EventLog.record("DASH", "Blind spot: \(verdict)")
                throw SetupError(RearCamera.advice(for: verdict))
            }
        }
        setBlindSpot(true)
        showedTabs = true
        BlindSpotShop.lastDash = dash
    }

    func answerBlindSpot(seen: Bool) {
        note("tabs seen \(seen ? "yes" : "no")")
        if seen { arrive(.installed) } else { removeBlindSpot() }
    }

    func removeBlindSpot() {
        begin(.removingBlindSpot, retry: { [weak self] in self?.removeBlindSpot() }, steps: [
            Self.step("remove", String(localized: "ปิดเตือนมุมอับ")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.4
                try await perform("remove") {
                    guard HandlebarKeysSetup.verdict(try Self.run("noblind", with: shell)) == "OK noblind" else {
                        throw SetupError(String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
                    }
                }
                setBlindSpot(false)
                await finish(.installed)
            } catch {
                fail(error)
            }
        }
    }

    private func setBlindSpot(_ there: Bool) {
        RearCamera.hasBlindSpot = there
        hasBlindSpot = there
    }

    /// The dash says the picture was there, and the rider saw none: the camera goes, after what the
    /// dash says of it is kept for the report.
    private func takeOff() {
        wantsBlindSpot = wantsBlindSpot || hasBlindSpot   // trying again brings both
        begin(.removing, retry: { [weak self] in self?.takeOff() }, steps: [
            Self.step("remove", String(localized: "ถอนกล้องหลัง")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.4
                if let now = try? await offMain({ try Self.run("status", with: shell) }) { output += "\n" + now }
                try await perform("remove") { try Self.remove(with: shell) }
                hasBlindSpot = false
                retry = { [weak self] in self?.install() }
                fail(SetupError(String(localized: "ภาพไม่ขึ้น ถอนออกให้แล้ว")))
            } catch {
                fail(error)
            }
        }
    }

    func remove() {
        wantsBlindSpot = false
        begin(.removing, retry: { [weak self] in self?.remove() }, steps: [
            Self.step("remove", String(localized: "ถอนกล้องหลัง")),
        ])
        Task {
            do {
                let shell = try await perform("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                progress = 0.4
                try await perform("remove") { try Self.remove(with: shell) }
                hasBlindSpot = false
                await finish(.removed)
            } catch {
                fail(error)
            }
        }
    }

    /// Takes zt_cam off the dash, whether it is there or not.
    nonisolated static func remove(with shell: ClusterShell) throws {
        let verdict = HandlebarKeysSetup.verdict(try run("remove", with: shell))
        guard verdict == "OK remove" else {
            EventLog.record("DASH", "Rear camera: \(verdict)")
            throw SetupError(String(localized: "ถอนไม่สำเร็จ ลองอีกครั้ง"))
        }
        RearCamera.note(installed: false)
        RearCamera.hasBlindSpot = false
    }

    /// Whether the rider has to turn the key. When these files are in use on the dash already, the picture was shown.
    private func runInstall(with shell: ClusterShell) async throws -> Bool {
        output = try await offMain {
            try shell.run("sh \(RearCamera.script) install; rm -rf \(RearCamera.directory)", timeout: 120).output
        }
        let verdict = HandlebarKeysSetup.verdict(output)
        if verdict == "OK key" { return true }
        guard verdict == "OK install" else {
            EventLog.record("DASH", "Rear camera: \(verdict)")
            mark("key", .failed)
            throw SetupError(RearCamera.advice(for: verdict))
        }
        return false
    }

    /// `show` ends with the picture. When it did not come, this says why.
    private func runScript(_ command: String, with shell: ClusterShell) async throws {
        mark("show", .running)
        do {
            output = try await offMain {
                try shell.run("sh \(RearCamera.script) \(command); rm -rf \(RearCamera.directory)", timeout: 120).output
            }
            let verdict = HandlebarKeysSetup.verdict(output)
            guard verdict != "OK \(command)" else { return mark("show", .done) }
            EventLog.record("DASH", "Rear camera: \(verdict)")
            if RearCamera.waitsForKey, verdict.hasPrefix("FAIL"), verdict != "FAIL key" {   // at the first picture the script takes everything away again
                RearCamera.note(installed: false)
                retry = { [weak self] in self?.install() }
                throw SetupError(RearCamera.advice(for: verdict))
            }
            guard verdict == "FAIL nohook" else { throw SetupError(RearCamera.advice(for: verdict)) }
            throw gone()
        } catch {
            mark("show", .failed)
            throw error
        }
    }

    /// New dash software, or another tool, has taken the camera off.
    private func gone() -> SetupError {
        RearCamera.note(installed: false)
        retry = { [weak self] in self?.install() }
        return SetupError(String(localized: "จอไม่มีกล้องหลังแล้ว ติดตั้งใหม่ได้"))
    }

    /// Runs a command of the script that needs no other file.
    private nonisolated static func run(_ command: String, with shell: ClusterShell) throws -> String {
        try sendScript(with: shell)
        return try shell.run("sh \(RearCamera.script) \(command); rm -rf \(RearCamera.directory)", timeout: 60).output
    }

    private nonisolated static func sendScript(with shell: ClusterShell) throws {
        _ = try shell.sh("rm -rf \(RearCamera.directory) && mkdir -p \(RearCamera.directory)")
        try shell.put(try RearCamera.file("ztcam_setup.sh"), to: RearCamera.script)
    }

    private func upload(_ files: [(name: String, data: Data)], with shell: ClusterShell) async throws {
        try await perform("upload") { try self.send(files, with: shell) }
    }

    private nonisolated func send(_ files: [(name: String, data: Data)], with shell: ClusterShell) throws {
        _ = try shell.sh("rm -rf \(RearCamera.directory) && mkdir -p \(RearCamera.directory)")
        let total = Double(files.reduce(0) { $0 + $1.data.count })
        var sent = 0.0
        for (name, data) in files {
            let before = sent
            try shell.put(data, to: "\(RearCamera.directory)/\(name)") { fraction in
                let done = 0.4 + 0.3 * (before + fraction * Double(data.count)) / total
                Task { @MainActor [weak self] in self?.progress = done }
            }
            sent += Double(data.count)
        }
    }

    // MARK: The turn signal

    /// Shows the rider that the dash hears their turn signal.
    private func listen() {
        guard signals == nil else { return }
        let client = DashKeyClient()
        client.onLink = { [weak self] link in
            if case .connected = link { return }
            self?.turn = nil
        }
        client.onMessage = { [weak self] message in
            if case let .turn(turn) = message { self?.turn = turn }
        }
        client.start()
        signals = client
    }

    // MARK: Report

    /// What the dash says of the camera, to the team as `<model>-cam-<id>.zip` (or kept until the
    /// phone has internet).
    func sendReport() {
        guard report == .idle || report == .kept else { return }
        report = .working
        Task { await send() }
    }

    /// Leaves `report` as `.sent`, `.kept`, or `.idle` when there is no file to send.
    private func send() async {
        if packed == nil {
            // one that did not work has said why, unless the connection ended first
            if phase == .installed || output.isEmpty { await askDash() }
            let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            let model = DashModel.saved
            let text = "model \(model?.id ?? "?")\napp \(app)\n\(history.joined(separator: "\n"))\n\n\(output)\n"
            var files = ["camera.txt": Data(text.utf8)]
            if output.contains(Self.programPath), !output.contains(Self.knownProgram),
               let program = try? await offMain({ try Self.cameraProgram() }) {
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

    private func askDash() async {
        do {
            output = try await offMain {
                let shell = try HandlebarKeysSetup.connectToDash()
                defer { shell.close() }
                return try Self.run("status", with: shell)
            }
            if phase == .installed, output.contains("none /usr/bin/zt_cam") { fail(gone()) }
        } catch {
            note("status: \(error.localizedDescription)")
        }
    }

    private nonisolated static let programPath = "/usr/bin/DVR"
    /// The md5 of the camera program the team has (368G).
    private static let knownProgram = "ce9d32abc441480fca08dd97ac63b703"

    /// Another DVR (under 1 MB on the 368G): the team tests the box with it.
    private nonisolated static func cameraProgram() throws -> Data {
        let shell = try HandlebarKeysSetup.connectToDash()
        defer { shell.close() }
        let count = try shell.sh("wc -c < \(programPath)").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let size = Int(count), size > 0, size < 8 << 20 else { throw URLError(.cannotOpenFile) }
        var data = Data()
        while data.count < size {
            let part = try shell.read(programPath, block: data.count / 65536, count: 8)
            guard !part.isEmpty else { throw URLError(.cannotOpenFile) }
            data.append(part)
        }
        return data
    }

    // MARK: Steps

    private static func step(_ id: String, _ title: String) -> HandlebarKeysSetup.Step {
        HandlebarKeysSetup.Step(id: id, title: title)
    }

    /// Every job starts by connecting.
    private func begin(_ phase: Phase, retry: @escaping () -> Void, steps: [HandlebarKeysSetup.Step]) {
        close()
        self.phase = phase
        self.retry = retry
        self.steps = [Self.step("connect", String(localized: "เชื่อมต่อจอ"))] + steps
        progress = 0
        showedTabs = false
        if [.installing, .showing, .addingBlindSpot].contains(phase) { output = "" }
        report = .idle
        packed = nil
        note("\(phase)")
    }

    private func offMain<T>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await HandlebarKeysSetup.offMain(body)
    }

    private func perform<T>(_ id: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        mark(id, .running)
        do {
            if id == "connect" { try await DashNetwork.shared.reach() }   // joins the bike's Wi-Fi if need be
            let value = try await offMain(body)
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

    private func arrive(_ phase: Phase) {
        progress = 1
        self.phase = phase
        if phase == .installed { listen() }
    }

    private func finish(_ phase: Phase) async {
        progress = 1
        try? await Task.sleep(nanoseconds: 500_000_000)   // let the ring finish
        arrive(phase)
    }

    private func fail(_ error: Error) {
        note("failed: \(error.localizedDescription)")
        phase = .failed(error.localizedDescription)
    }

    private func note(_ line: String) {
        history.append("\(Int(Date().timeIntervalSince(opened))) s \(line)")
    }
}
