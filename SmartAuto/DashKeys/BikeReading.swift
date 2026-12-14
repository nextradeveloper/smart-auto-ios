import CryptoKit
import Foundation

/// What the dash knows of the bike, from zt_keyd 3's DATA line (Zontes project:
/// tools/zt_keyd/zt_keyd.c and analysis/reports/MCU_SERIAL_PROTOCOL.md). Raw values as the MCU
/// sends them, turned into units here; a value the line leaves out stays nil.
struct BikeReading: Codable, Equatable {
    var odometerKm: Double?
    var tripKm: Double?
    var rangeKm: Int?
    /// Fuel gauge bars 1–8; 0 is the fuel warning.
    var fuelBars: Int?
    /// Coolant gauge bars 1–8; 7 is warm, 8 is overheating.
    var coolantBars: Int?
    var batteryVolts: Double?
    /// The dash shows miles (the values here stay in km).
    var dashInMiles: Bool?
    /// The dash's "distance before maintenance".
    var serviceKm: Int?
    var altitude: Int?
    /// The tyre sensors report only after the bike has passed 30 km/h; until then these are nil.
    var front: TyreReading?
    var rear: TyreReading?
    /// Byte 31 of the MCU frame (zt_keyd 4), turn signals cleared: bit 0 service, 2 ABS,
    /// 5 high beam, 7 engine.
    var lights: Int?
    /// Byte 89 (zt_keyd 4): bit 7 the TCS light, bits 5–6 the ECO button (0 E, 1 S).
    var status89: Int?
    /// Byte 85 bit 1 (zt_keyd 4): false while the dash shows "rear ABS off".
    var rearABSOn: Bool?

    static let fuelBarCount = 8
    static let coolantBarCount = 8

    init() {}

    /// From the fields of one DATA line: `odo=123456 trip=4295 tpf=230 ...`.
    init(fields: [String: String], at date: Date = Date()) {
        func int(_ key: String) -> Int? { fields[key].flatMap { Int($0) } }
        if let odo = int("odo"), odo > 0 { odometerKm = Double(odo) / 10 }
        if let trip = int("trip") { tripKm = Double(trip) / 10 }
        rangeKm = int("range")
        if let fuel = int("fuel"), (0 ... Self.fuelBarCount).contains(fuel) { fuelBars = fuel }
        if let temp = int("temp"), (1 ... Self.coolantBarCount).contains(temp) { coolantBars = temp }
        if let volt = int("volt"), volt > 0 { batteryVolts = Double(volt) / 10 }
        dashInMiles = int("miles").map { $0 != 0 }
        if let service = int("svc"), service > 0 { serviceKm = service }
        altitude = int("alt")
        lights = int("lt")
        status89 = int("s89")
        rearABSOn = int("rabs").map { $0 != 0 }
        if let kPa = int("tpf"), let raw = int("ttf") { front = TyreReading(kPa: kPa, celsius: raw - 50, seen: date) }
        if let kPa = int("tpr"), let raw = int("ttr") { rear = TyreReading(kPa: kPa, celsius: raw - 50, seen: date) }
    }

    /// A newer reading on top of this one. Tyre values the new one lacks (sensors asleep after
    /// a stop) are kept, with the time they were last seen.
    func merged(with new: BikeReading) -> BikeReading {
        var result = new
        if result.front == nil { result.front = front }
        if result.rear == nil { result.rear = rear }
        return result
    }

    var hasTyres: Bool { front != nil || rear != nil }

    /// Whether the dash shows this light now; nil when the reading does not say.
    func isOn(_ light: DashLight) -> Bool? {
        switch light {
        case .engine: lights.map { $0 & 0x80 != 0 }
        case .abs: lights.map { $0 & 0x04 != 0 }
        case .service: lights.map { $0 & 0x01 != 0 }
        case .highBeam: lights.map { $0 & 0x20 != 0 }
        case .tcs: status89.map { $0 & 0x80 != 0 }
        case .rearABSOff: rearABSOn.map { !$0 }
        case .lowFuel: fuelBars.map { $0 == 0 }
        case .overheat: coolantBars.map { $0 >= Self.coolantBarCount }
        }
    }

    /// The lights on now that ask for attention (the high beam is not one).
    var warnings: [DashLight] {
        DashLight.allCases.filter { $0.isWarning && isOn($0) == true }
    }

    /// The ECO button: the letter the dash shows.
    var ridingMode: RidingMode? {
        guard let status89 else { return nil }
        return RidingMode(rawValue: (status89 >> 5) & 3)
    }
}

/// The dash's lights the app shows, from zt_keyd 4's `lt`, `s89`, `rabs` and the gauges.
enum DashLight: String, CaseIterable, Identifiable {
    case engine, abs, tcs, rearABSOff, overheat, lowFuel, service, highBeam
    var id: String { rawValue }

    var title: String {
        switch self {
        case .engine: String(localized: "เครื่องยนต์")
        case .abs: "ABS"
        case .tcs: "TCS"
        case .rearABSOff: String(localized: "ABS หลังปิด")
        case .overheat: String(localized: "ความร้อนเกิน")
        case .lowFuel: String(localized: "น้ำมันใกล้หมด")
        case .service: String(localized: "ถึงเช็คระยะ")
        case .highBeam: String(localized: "ไฟสูง")
        }
    }

    var isWarning: Bool { self != .highBeam }

    /// Red: stop and check. Amber: be aware. Blue: information.
    var severity: Severity {
        switch self {
        case .engine, .abs, .overheat: .critical
        case .tcs, .rearABSOff, .lowFuel, .service: .caution
        case .highBeam: .info
        }
    }

    enum Severity { case critical, caution, info }
}

enum RidingMode: Int {
    case eco = 0, sport = 1

    var letter: String { self == .eco ? "E" : "S" }
    var title: String { self == .eco ? String(localized: "โหมด ECO") : String(localized: "โหมด Sport") }
}

struct TyreReading: Codable, Equatable {
    var kPa: Int
    var celsius: Int
    var seen: Date
}

enum TyrePosition: String, CaseIterable, Identifiable {
    case front, rear
    var id: String { rawValue }

    var title: String {
        switch self {
        case .front: String(localized: "ยางหน้า")
        case .rear: String(localized: "ยางหลัง")
        }
    }

    /// The 368G owner's manual (6-34): 230 kPa (33 psi) front and rear, cold.
    static let manualKPa = 230
}

enum TyreStatus: Equatable {
    case waiting, normal, low, veryLow, high

    /// Against the recommended cold pressure: under 90 % is low, under 80 % very low, over
    /// 120 % high (a hot tyre reads about a tenth above its cold pressure).
    init(kPa: Int?, target: Int) {
        guard let kPa, target > 0 else { self = .waiting; return }
        let ratio = Double(kPa) / Double(target)
        if ratio < 0.8 { self = .veryLow }
        else if ratio < 0.9 { self = .low }
        else if ratio > 1.2 { self = .high }
        else { self = .normal }
    }

    var title: String {
        switch self {
        case .waiting: String(localized: "รอเซนเซอร์")
        case .normal: String(localized: "ปกติ")
        case .low: String(localized: "ลมอ่อน")
        case .veryLow: String(localized: "ลมอ่อนมาก")
        case .high: String(localized: "ลมเกิน")
        }
    }

    var needsAttention: Bool { self == .low || self == .veryLow || self == .high }
}

enum PressureUnit: String, CaseIterable, Identifiable {
    case psi, bar, kPa
    var id: String { rawValue }

    var title: String {
        switch self {
        case .psi: "psi"
        case .bar: "bar"
        case .kPa: "kPa"
        }
    }

    func value(_ kPa: Int) -> Double {
        switch self {
        case .psi: Double(kPa) / 6.894757
        case .bar: Double(kPa) / 100
        case .kPa: Double(kPa)
        }
    }

    func format(_ kPa: Int) -> String {
        switch self {
        case .psi: String(format: "%.1f", value(kPa))
        case .bar: String(format: "%.2f", value(kPa))
        case .kPa: String(kPa)
        }
    }
}

/// The last reading from the dash, kept between launches: fed by CarPlay's connection to the
/// dash and by the screens that listen to it.
@MainActor
final class BikeDataStore: ObservableObject {
    /// Views read it from their property initialisers, which are not on the main actor.
    nonisolated static let shared = BikeDataStore()

    @Published private(set) var reading: BikeReading?
    /// When the last DATA line came.
    @Published private(set) var updated: Date?
    /// When a zt_keyd that sends DATA was last heard from (it says ALIVE every 5 s).
    @Published private(set) var heard: Date?

    /// Never associate the old phone-wide cache with a bike on a guess.
    @Published private(set) var generation = UUID()
    @Published private(set) var profile = Profile()
    @Published var forwardedButtons = ForwardedButtonSession()
    private var vehicle: String?
    private var liveSource: UUID?

    struct Profile: Codable, Equatable {
        var modelID: String?
        var installed = false
        var senderVersion: Int?
        var launcher: String?
        // Optional so profiles saved before direct button mapping still decode.
        var forwardedActions: [String: HandlebarAction]?
        var pairedButtons: PairedButtons?
        // Older builds can still decode the profile when they don't know the new input case.
        var learnedControls: PairedButtons?

        mutating func setBindings(_ bindings: PairedButtons?) {
            pairedButtons = bindings?.controlLayout == nil ? bindings : nil
            learnedControls = bindings?.controlLayout != nil ? bindings : nil
        }

        var model: DashModel? { DashModel.all.first { $0.id == modelID } }
        var variant: DashVariant? {
            guard let model, let launcher else { return nil }
            return DashVariant(model: model, checksum: launcher)
        }
        var needsUpdate: Bool { senderVersion.map { $0 < DashKeyClient.currentVersion } ?? false }
    }

    private struct Saved: Codable {
        var reading: BikeReading
        var updated: Date
    }

    private let defaults: UserDefaults

    nonisolated init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func selectVehicle(_ code: String?) {
        let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let next = code.isEmpty ? nil : SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
        guard next != vehicle else { return }
        vehicle = next
        generation = UUID()
        forwardedButtons = ForwardedButtonSession()
        liveSource = nil
        heard = nil
        let saved = next.flatMap { defaults.data(forKey: "dashBikeReading." + $0) }
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        reading = saved?.reading
        updated = saved?.updated
        var restored = next.flatMap { defaults.data(forKey: "dashProfile." + $0) }
            .flatMap { try? JSONDecoder().decode(Profile.self, from: $0) } ?? Profile()
        // Build 143 offered the same bike under two names. Keep its Launcher and button mappings.
        if restored.modelID == "368G V2" { restored.modelID = DashModel.g368ETC.id }
        profile = restored
    }

    private func saveProfile(_ next: Profile) {
        guard profile != next else { return }
        profile = next
        if let vehicle, let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: "dashProfile." + vehicle)
        }
    }

    func chooseModel(_ model: DashModel) {
        guard model.id != profile.modelID else { return }
        if forwardedButtons.pairing != nil { forwardedButtons.finish() }
        var next = profile
        next.modelID = model.id
        next.launcher = nil
        saveProfile(next)
    }

    var pairedButtons: PairedButtons? {
        guard let saved = profile.learnedControls ?? profile.pairedButtons, saved.modelID == profile.modelID,
              let model = profile.model, model.canPairButtons, !saved.bindings.isEmpty,
              !model.is368GV1 || saved.onlyEasyConnClicks else { return nil }
        return saved
    }

    var canPersistButtons: Bool { vehicle != nil }

    func savePairing(_ id: UUID) -> Bool {
        guard let model = profile.model, forwardedButtons.canStartPairing(for: model),
              forwardedButtons.testID == id,
              let result = forwardedButtons.pairing?.result, result.modelID == profile.modelID,
              !model.is368GV1 || result.onlyEasyConnClicks,
              result.bindings.contains(where: { $0.action != .none }) else { return false }
        var next = profile
        next.setBindings(result)
        saveProfile(next)
        forwardedButtons.finish()
        return true
    }

    func setPairedAction(_ action: HandlebarAction, for prompt: DashButtonTrial.Prompt) {
        guard var paired = pairedButtons, forwardedButtons.testID == nil,
              let index = paired.bindings.firstIndex(where: { $0.prompt == prompt }) else { return }
        paired.bindings[index].action = action
        var next = profile
        next.setBindings(paired)
        saveProfile(next)
    }

    func resetPairing() {
        var next = profile
        next.setBindings(nil)
        saveProfile(next)
    }

    func action(for button: ForwardedButton) -> HandlebarAction {
        profile.forwardedActions?[button.id] ?? button.defaultAction
    }

    func setAction(_ action: HandlebarAction, for button: ForwardedButton) {
        var next = profile
        var actions = next.forwardedActions ?? [:]
        actions[button.id] = action == button.defaultAction ? nil : action
        next.forwardedActions = actions.isEmpty ? nil : actions
        saveProfile(next)
    }

    func resetForwardedActions() {
        var next = profile
        next.forwardedActions = nil
        saveProfile(next)
    }

    func observeButton(_ signal: DashButtonTrial.Signal) {
        if let record = forwardedButtons.surveySignal {
            record(signal)
        } else if forwardedButtons.previewID != nil {
            switch signal {
            case .appStatusAck, .otherAppMessage: break
            default: forwardedButtons.show(signal)
            }
        }
    }

    /// Only the visible settings screen owns this route. It can never press a CarPlay control.
    /// When CarPlay connects its own client takes over and this subscription is ignored.
    func receivePreview(_ message: DashKeyMessage, id: UUID) {
        guard !forwardedButtons.connected, forwardedButtons.previewID == id else { return }
        switch message {
        case .hello, .buttons, .controls, .status:
            forwardedButtons.senderStatus(message)
        case .raw(let value):
            guard forwardedButtons.directReady(for: profile.model), forwardedButtons.legacyVersion != nil else { return }
            observeButton(.raw(value))
        case .key(let key):
            let model = profile.model
            forwardedButtons.previewKey(key, model: model, at: ProcessInfo.processInfo.systemUptime)
        case .mode(let mode):
            forwardedButtons.previewPage(mode, at: ProcessInfo.processInfo.systemUptime)
        case .control(let code, let press):
            guard forwardedButtons.directReady(for: profile.model), forwardedButtons.controlLayout != nil else { return }
            _ = receiveDisplayControl(code: code, press: press)
        default: break
        }
    }

    /// Only a confirmed short press in this bike's saved layout may drive CarPlay.
    func receiveDisplayControl(code: UInt16, press: HandlebarKey.Press, allowsControl: Bool = true) -> CarPlayControl? {
        guard code != 0, let layout = forwardedButtons.controlLayout else { return nil }
        guard forwardedButtons.acceptsSender(profile: profile.model) else {
            observeButton(.rejected(.control, .differentModel))
            return nil
        }
        observeButton(.control(code, press))
        // The instrument page can still report a button. Show it, but never bind or act on it.
        guard allowsControl else {
            observeButton(.rejected(.control, .focusBlocked))
            return nil
        }
        if forwardedButtons.testID != nil {
            if press == .short { forwardedButtons.captureControl(code: code) }
            return nil
        }
        guard forwardedButtons.connected, press == .short else { return nil }
        return pairedButtons?.control(for: .control(layout: layout, code: code))
    }

    func receiveForwardedButton(_ button: ForwardedButton, allowsControl: Bool = true) -> CarPlayControl? {
        guard forwardedButtons.connected else { return nil }
        guard allowsControl else {
            observeButton(.rejected(.easyConn, .focusBlocked))
            return nil
        }
        if forwardedButtons.testID != nil {
            forwardedButtons.capture(button)
            return nil
        }
        if let pairedButtons { return pairedButtons.control(for: .easyConn(button)) }
        // Before explicit V1 opt-in, the original sender owns navigation when ready.
        // Otherwise a single press could run both the legacy and projected actions.
        if profile.model?.is368GV1 == true, forwardedButtons.legacyVersion != nil,
           forwardedButtons.buttonSourceStatus == .ready { return nil }
        // A ready button source owns navigation. A mirrored EasyConn press is the same gesture.
        if forwardedButtons.controlLayout == nil, forwardedButtons.buttonSourceReady,
           forwardedButtons.acceptsSender(profile: profile.model) {
            return nil
        }
        return action(for: button).control
    }

    func setInstalled(_ installed: Bool, version: Int? = nil) {
        var next = profile
        next.installed = installed
        next.senderVersion = installed ? version : nil
        if !installed {
            liveSource = nil
            heard = nil
            generation = UUID()
        }
        saveProfile(next)
    }

    /// Share only check results between matching software variants, never vehicle data.
    func remember(_ variant: DashVariant, result: DashCompatibility? = nil) {
        guard profile.modelID == variant.model.id else { return }
        if let result {
            defaults.set(result.rawValue, forKey: "dashCheck.\(DashKeyClient.currentVersion).\(variant.reportKey)")
        }
        var next = profile
        next.launcher = variant.checksum
        saveProfile(next)
    }

    func compatibility(of variant: DashVariant, sender: Int = DashKeyClient.currentVersion) -> DashCompatibility? {
        defaults.string(forKey: "dashCheck.\(sender).\(variant.reportKey)").flatMap(DashCompatibility.init(rawValue:))
    }

    /// Live while the dash is connected: DATA comes only when a value changes, ALIVE every 5 s.
    func isLive(at now: Date = Date()) -> Bool {
        guard let heard else { return false }
        return now.timeIntervalSince(heard) < 12
    }

    func markHeard(from source: UUID, at date: Date = Date()) {
        liveSource = source
        heard = date
    }

    func disconnected(_ source: UUID) {
        guard liveSource == source else { return }
        liveSource = nil
        heard = nil
    }

    @discardableResult
    func record(_ fields: [String: String], at date: Date = Date(), source: UUID = UUID()) -> Bool {
        let new = BikeReading(fields: fields, at: date)
        guard new != BikeReading() else { return false }
        let merged = reading.map { $0.merged(with: new) } ?? new
        reading = merged
        updated = date
        markHeard(from: source, at: date)
        if let vehicle, let data = try? JSONEncoder().encode(Saved(reading: merged, updated: date)) {
            defaults.set(data, forKey: "dashBikeReading." + vehicle)
        }
        return true
    }

    /// The odometer, if the dash gave it within `age` seconds.
    func recentOdometer(within age: TimeInterval, now: Date = Date()) -> Double? {
        guard let updated, now.timeIntervalSince(updated) <= age else { return nil }
        return reading?.odometerKm
    }
}

/// Passes what one connection to zt_keyd says about the bike to BikeDataStore. Only a zt_keyd
/// that sends DATA (version 3 on) counts as live.
@MainActor
final class BikeDataFeed {
    private(set) var version: Int?
    private let store: BikeDataStore
    private let generation: UUID
    private let source = UUID()
    private var ready = false
    private var receivedData = false

    init(store: BikeDataStore = .shared) {
        self.store = store
        generation = store.generation
    }

    var isCurrent: Bool { generation == store.generation }

    func disconnect() {
        version = nil
        ready = false
        receivedData = false
        store.disconnected(source)
    }

    func receive(_ message: DashKeyMessage) {
        guard isCurrent else { return }
        switch message {
        case .buttons, .controls:
            disconnect()
        case let .hello(version):
            disconnect()
            guard (1...DashKeyClient.currentVersion).contains(version) else { return }
            self.version = version
        case let .status(status):
            guard let version else { return }
            ready = status == .ready
            if ready {
                // A legacy greeting contains no model or installation receipt.
                // Keep discovery for the tested V1 and previously installed bikes.
                if store.profile.installed || store.profile.model?.setup == .tested || store.profile.model == nil {
                    store.setInstalled(true, version: version)
                }
            } else {
                receivedData = false
                store.disconnected(source)
            }
        case let .data(fields):
            guard ready, (version ?? 0) >= 3 else { return }
            if store.record(fields, source: source) { receivedData = true }
        default:
            if receivedData { store.markHeard(from: source) }
        }
    }
}
