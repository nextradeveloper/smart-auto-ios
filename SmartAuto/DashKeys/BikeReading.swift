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
    /// The dash's "distance before maintenance"; below 0 once it is overdue.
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
        // the dash gives the odometer at which maintenance is due (0 and 0xFFFE: none) and shows
        // what is left until then, as here; below 0 is overdue
        if let due = int("svc"), due > 0, due != 0xFFFE, let odo = int("odo"), odo > 0 {
            serviceKm = min(max(due - odo / 10, -99_999), 99_999)
        }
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

    nonisolated private static let key = "dashBikeReading"
    private struct Saved: Codable {
        var reading: BikeReading
        var updated: Date
    }

    private let defaults: UserDefaults

    nonisolated init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        _reading = Published(initialValue: saved?.reading)
        _updated = Published(initialValue: saved?.updated)
    }

    /// Live while the dash is connected: DATA comes only when a value changes, ALIVE every 5 s.
    func isLive(at now: Date = Date()) -> Bool {
        guard let heard else { return false }
        return now.timeIntervalSince(heard) < 12
    }

    func markHeard(at date: Date = Date()) {
        heard = date
    }

    func record(_ fields: [String: String], at date: Date = Date()) {
        let new = BikeReading(fields: fields, at: date)
        let merged = reading.map { $0.merged(with: new) } ?? new
        reading = merged
        updated = date
        heard = date
        if let data = try? JSONEncoder().encode(Saved(reading: merged, updated: date)) {
            defaults.set(data, forKey: Self.key)
        }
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

    init(store: BikeDataStore = .shared) {
        self.store = store
    }

    var sendsData: Bool { (version ?? 0) >= BikeDataFeed.firstVersion }
    static let firstVersion = 3

    func receive(_ message: DashKeyMessage) {
        switch message {
        case let .hello(version):
            self.version = version
            if sendsData { store.markHeard() }
        case let .data(fields):
            store.record(fields)
        default:
            if sendsData { store.markHeard() }
        }
    }
}
