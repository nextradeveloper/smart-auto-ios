import Foundation

/// What the manual asks for at a service: the letters in its table.
enum MaintenanceAction: String, Codable, CaseIterable {
    case inspect = "I"
    case replace = "R"
    case tighten = "T"

    var title: String {
        switch self {
        case .inspect: return String(localized: "ตรวจสอบ")
        case .replace: return String(localized: "เปลี่ยน")
        case .tighten: return String(localized: "ขันแน่น")
        }
    }

    /// Shown in the manual's column: Inspect (clean, lubricate, adjust or replace if needed).
    var detail: String {
        switch self {
        case .inspect: return String(localized: "ทำความสะอาด หล่อลื่น ปรับ หรือเปลี่ยนหากจำเป็น")
        case .replace: return String(localized: "เปลี่ยนใหม่")
        case .tighten: return String(localized: "ขันให้แน่นตามค่าที่กำหนด")
        }
    }
}

/// One row of the manual's service table.
struct MaintenanceItem: Identifiable, Equatable {
    let id: String
    let title: String
    /// Checked before every ride, the manual's second column.
    var beforeRide = false
    /// The action at the services of 1,000, 4,000, 8,000, 12,000 and 16,000 km.
    let plan: [MaintenanceAction?]
    /// The manual's "normal replacement" column, if any.
    var note: String?
}

/// One line of work at a service.
struct ServiceTask: Identifiable, Equatable {
    let item: MaintenanceItem
    let action: MaintenanceAction

    var id: String { item.id }
}

/// Work that goes by its own distance and not by the service table.
struct MaintenanceInterval: Identifiable, Equatable {
    let id: String
    let title: String
    let action: MaintenanceAction
    let everyKm: Int
    var note: String?
}

/// The periodic maintenance schedule from the ZONTES 368G Thai owner's manual, pages 6-3 to 6-5.
/// The first service is at 1,000 km or 3 months, the second at 4,000 km or 6 months, then every
/// 4,000 km or 6 months, whichever comes first (note 1). The table covers 16,000 km and repeats.
enum MaintenanceSchedule {
    static let source = String(localized: "คู่มือผู้ใช้ ZONTES 368G ภาษาไทย หน้า 6-3 ถึง 6-5")
    static let manualModel = "368G"

    static let firstKm = 1_000
    static let firstMonths = 3
    static let everyKm = 4_000
    static let everyMonths = 6
    /// Without a record, a service this far past is still shown as due rather than skipped.
    static let graceKm = 500
    /// "Due soon" this close to a service.
    static let soonKm = 300
    static let soonDays = 14

    /// The table's distance columns, in thousands of km.
    static let columns = [1, 4, 8, 12, 16]
    static let columnMonths = [3, 6, 12, 18, 24]

    private static let I = MaintenanceAction.inspect
    private static let R = MaintenanceAction.replace
    private static let T = MaintenanceAction.tighten

    static let items: [MaintenanceItem] = [
        MaintenanceItem(id: "engine-oil", title: String(localized: "น้ำมันเครื่อง"), beforeRide: true, plan: [R, R, R, R, R]),
        MaintenanceItem(id: "oil-filter", title: String(localized: "ไส้กรองน้ำมันเครื่อง"), plan: [R, nil, R, nil, R]),
        MaintenanceItem(id: "gear-oil", title: String(localized: "น้ำมันเฟืองท้าย"), plan: [R, nil, R, nil, R],
                        note: String(localized: "เปลี่ยนทุก 8,000 กม.")),
        MaintenanceItem(id: "air-filter", title: String(localized: "ไส้กรองอากาศ"), plan: [nil, I, R, I, R]),
        MaintenanceItem(id: "air-filter-drain", title: String(localized: "ท่อระบายหม้อกรองอากาศ"), plan: [I, I, I, I, I]),
        MaintenanceItem(id: "spark-plug", title: String(localized: "หัวเทียน"), plan: [nil, nil, I, nil, R]),
        MaintenanceItem(id: "idle", title: String(localized: "รอบเดินเบา"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "cvt", title: String(localized: "ระบบ CVT"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "coolant", title: String(localized: "น้ำยาหล่อเย็น"), plan: [I, I, I, I, I]),
        MaintenanceItem(id: "radiator-hose", title: String(localized: "ท่อยางหม้อน้ำ"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "oil-hose", title: String(localized: "ท่อน้ำมัน"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "fuel-hose", title: String(localized: "ท่อน้ำมันเชื้อเพลิง"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "engine-mount", title: String(localized: "ยางแท่นเครื่อง"), plan: [nil, nil, I, nil, I]),
        MaintenanceItem(id: "exhaust-shield", title: String(localized: "ฉนวนกันความร้อนท่อไอเสีย"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "exhaust-bolts", title: String(localized: "สลักเกลียวและน็อตของท่อไอเสีย"), plan: [T, T, T, T, T]),
        MaintenanceItem(id: "brake-pads", title: String(localized: "ผ้าเบรก"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "brake-fluid", title: String(localized: "น้ำมันเบรก"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "tyres", title: String(localized: "ยางล้อ"), beforeRide: true, plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "wheels", title: String(localized: "ซี่ล้อ"), beforeRide: true, plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "front-shock", title: String(localized: "โช้คอัพหน้า"), plan: [nil, nil, I, nil, I]),
        MaintenanceItem(id: "rear-shock", title: String(localized: "โช้คอัพหลัง"), plan: [nil, nil, I, nil, I]),
        MaintenanceItem(id: "steering-bearing", title: String(localized: "ลูกปืนคอรถ"), plan: [nil, I, I, I, I]),
        MaintenanceItem(id: "steering-bolts", title: String(localized: "สลักเกลียวและน็อตในกลไกบังคับเลี้ยว"), plan: [T, T, T, T, T]),
        MaintenanceItem(id: "all-bolts", title: String(localized: "ตรวจขันสลักเกลียวและน็อตทุกตัว"), plan: [T, T, T, T, T]),
        MaintenanceItem(id: "spotlight", title: String(localized: "ไฟสปอตไลท์"), plan: [I, nil, I, nil, I]),
    ]

    static let intervals: [MaintenanceInterval] = [
        MaintenanceInterval(id: "cvt-grease", title: String(localized: "จาระบีพูลเลย์ขับและพูลเลย์ตาม"), action: .inspect, everyKm: 10_000,
                            note: String(localized: "จาระบีทนความร้อนสูง เช่น Shell Gadus S3 V220 C2 หรือจาระบีเบอร์ 2")),
        MaintenanceInterval(id: "locks", title: String(localized: "กลไกการล็อคทั้งระบบ"), action: .inspect, everyKm: 10_000,
                            note: String(localized: "ตรวจสอบ ทำความสะอาด และหล่อลื่น")),
        MaintenanceInterval(id: "belt", title: String(localized: "สายพาน"), action: .replace, everyKm: 28_000),
        MaintenanceInterval(id: "valves", title: String(localized: "ระยะห่างวาล์ว"), action: .inspect, everyKm: 40_000,
                            note: String(localized: "ตรวจสอบและปรับตั้งขณะเครื่องเย็น")),
    ]

    /// Items to check before every ride.
    static var beforeRide: [MaintenanceItem] { items.filter(\.beforeRide) }

    // MARK: Services

    /// Service `number` (1 is the first) is due at this distance.
    static func kilometres(ofService number: Int) -> Int {
        number <= 1 ? firstKm : everyKm * (number - 1)
    }

    /// Service `number` is due this many months after the bike was delivered.
    static func months(ofService number: Int) -> Int {
        number <= 1 ? firstMonths : everyMonths * (number - 1)
    }

    /// The table column service `number` follows: after 16,000 km the 4,000 to 16,000 columns repeat.
    static func column(ofService number: Int) -> Int {
        number <= 1 ? 0 : (number - 2) % 4 + 1
    }

    /// What the manual lists for service `number`, in table order.
    static func tasks(forService number: Int) -> [ServiceTask] {
        let column = column(ofService: number)
        return items.compactMap { item in item.plan[column].map { ServiceTask(item: item, action: $0) } }
    }

    /// The next service: the one after the last recorded, or without a record the first one not
    /// yet passed by more than `graceKm`, so a service missed is shown as due and not skipped.
    static func nextService(odometer: Double?, lastDone: Int?) -> Int {
        if let lastDone { return max(lastDone, 0) + 1 }
        guard let odometer else { return 1 }
        var number = 1
        while Double(kilometres(ofService: number) + graceKm) <= odometer { number += 1 }
        return number
    }
}

/// Where the next service stands, from the odometer and, if known, the delivery date.
struct ServiceStatus: Equatable {
    enum State: Int, Comparable {
        case upcoming, soon, due

        static func < (lhs: State, rhs: State) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let number: Int
    let dueKm: Int
    let dueMonths: Int
    /// Kilometres left; negative when past.
    let remainingKm: Int?
    let dueDate: Date?
    /// Days left until `dueDate`; negative when past.
    let remainingDays: Int?
    let state: State
    /// The distance this service window started from, for the progress ring.
    let fromKm: Int

    init(number: Int, odometer: Double?, delivered: Date?, now: Date = Date(), calendar: Calendar = .current) {
        let dueKm = MaintenanceSchedule.kilometres(ofService: number)
        let dueMonths = MaintenanceSchedule.months(ofService: number)
        let remainingKm = odometer.map { dueKm - Int($0.rounded(.down)) }
        var dueDate: Date?
        var remainingDays: Int?
        if let delivered, let date = calendar.date(byAdding: .month, value: dueMonths, to: delivered) {
            dueDate = date
            remainingDays = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
        }
        var state = State.upcoming
        if let remainingKm {
            if remainingKm <= 0 { state = .due } else if remainingKm <= MaintenanceSchedule.soonKm { state = .soon }
        }
        if let remainingDays {
            if remainingDays <= 0 { state = max(state, .due) } else if remainingDays <= MaintenanceSchedule.soonDays { state = max(state, .soon) }
        }
        self.number = number
        self.dueKm = dueKm
        self.dueMonths = dueMonths
        self.remainingKm = remainingKm
        self.dueDate = dueDate
        self.remainingDays = remainingDays
        self.state = state
        fromKm = number <= 1 ? 0 : MaintenanceSchedule.kilometres(ofService: number - 1)
    }

    /// How far through the window from the previous service, 0 to 1.
    func progress(odometer: Double?) -> Double {
        guard let odometer else { return 0 }
        let span = Double(dueKm - fromKm)
        guard span > 0 else { return 0 }
        return min(max((odometer - Double(fromKm)) / span, 0), 1)
    }
}

/// Where a long-interval job stands.
struct IntervalStatus: Equatable {
    let interval: MaintenanceInterval
    let lastKm: Int?
    let dueKm: Int
    let remainingKm: Int?

    init(_ interval: MaintenanceInterval, lastKm: Int?, odometer: Double?) {
        let dueKm = (lastKm ?? 0) + interval.everyKm
        self.interval = interval
        self.lastKm = lastKm
        self.dueKm = dueKm
        remainingKm = odometer.map { dueKm - Int($0.rounded(.down)) }
    }

    var isDue: Bool { (remainingKm ?? 1) <= 0 }
    var isSoon: Bool { !isDue && (remainingKm ?? .max) <= 1_000 }

    var progress: Double {
        guard let remainingKm else { return 0 }
        return min(max(1 - Double(remainingKm) / Double(interval.everyKm), 0), 1)
    }
}

/// A visit to the dealer the owner recorded.
struct ServiceRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var number: Int
    var km: Int
    var date: Date
    /// Long-interval jobs done on this visit, by `MaintenanceInterval.id`.
    var intervals: [String] = []
    var note: String = ""
}

/// The owner's service records and the bike's delivery date, kept on this iPhone.
@MainActor
final class MaintenanceLog: ObservableObject {
    nonisolated static let shared = MaintenanceLog()

    @Published private(set) var records: [ServiceRecord]
    @Published var delivered: Date? {
        didSet { save() }
    }

    nonisolated private static let key = "maintenanceLog"
    private struct Saved: Codable {
        var records: [ServiceRecord]
        var delivered: Date?
    }

    private let defaults: UserDefaults

    nonisolated init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        _records = Published(initialValue: (saved?.records ?? []).sorted(by: MaintenanceLog.newestFirst))
        _delivered = Published(initialValue: saved?.delivered)
    }

    /// The latest service recorded, by number then distance.
    var lastService: ServiceRecord? { records.first }

    func status(odometer: Double?, now: Date = Date()) -> ServiceStatus {
        let next = MaintenanceSchedule.nextService(odometer: odometer, lastDone: lastService?.number)
        return ServiceStatus(number: next, odometer: odometer, delivered: delivered, now: now)
    }

    func intervals(odometer: Double?) -> [IntervalStatus] {
        MaintenanceSchedule.intervals.map { interval in
            let last = records.filter { $0.intervals.contains(interval.id) }.map(\.km).max()
            return IntervalStatus(interval, lastKm: last, odometer: odometer)
        }
    }

    func add(_ record: ServiceRecord) {
        records.removeAll { $0.id == record.id }
        records.append(record)
        records.sort(by: Self.newestFirst)
        save()
    }

    func remove(_ record: ServiceRecord) {
        records.removeAll { $0.id == record.id }
        save()
    }

    nonisolated private static func newestFirst(_ a: ServiceRecord, _ b: ServiceRecord) -> Bool {
        a.number != b.number ? a.number > b.number : a.km > b.km
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(records: records, delivered: delivered)) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
