import XCTest
@testable import SmartAuto

final class MaintenanceScheduleTests: XCTestCase {
    private func ids(_ number: Int) -> [String] {
        MaintenanceSchedule.tasks(forService: number).map(\.id)
    }

    private func action(_ id: String, at number: Int) -> MaintenanceAction? {
        MaintenanceSchedule.tasks(forService: number).first { $0.id == id }?.action
    }

    func testServicesFollowTheManual() {
        XCTAssertEqual(MaintenanceSchedule.kilometres(ofService: 1), 1_000)
        XCTAssertEqual(MaintenanceSchedule.months(ofService: 1), 3)
        XCTAssertEqual(MaintenanceSchedule.kilometres(ofService: 2), 4_000)
        XCTAssertEqual(MaintenanceSchedule.months(ofService: 2), 6)
        XCTAssertEqual(MaintenanceSchedule.kilometres(ofService: 5), 16_000)
        XCTAssertEqual(MaintenanceSchedule.months(ofService: 5), 24)
        XCTAssertEqual(MaintenanceSchedule.kilometres(ofService: 6), 20_000)
        XCTAssertEqual(MaintenanceSchedule.months(ofService: 6), 30)
    }

    func testTableHasFiveColumnsAndRepeatsAfter16000() {
        for item in MaintenanceSchedule.items {
            XCTAssertEqual(item.plan.count, MaintenanceSchedule.columns.count, item.id)
        }
        XCTAssertEqual(Set(MaintenanceSchedule.items.map(\.id)).count, MaintenanceSchedule.items.count)
        XCTAssertEqual((1 ... 7).map(MaintenanceSchedule.column(ofService:)), [0, 1, 2, 3, 4, 1, 2])
        XCTAssertEqual(ids(6), ids(2))
        XCTAssertEqual(ids(9), ids(5))
    }

    func testWorkAtEachService() {
        // 1,000 km: oil, oil filter and gear oil replaced; brakes not yet.
        XCTAssertEqual(action("engine-oil", at: 1), .replace)
        XCTAssertEqual(action("oil-filter", at: 1), .replace)
        XCTAssertEqual(action("gear-oil", at: 1), .replace)
        XCTAssertNil(action("brake-pads", at: 1))
        XCTAssertEqual(action("all-bolts", at: 1), .tighten)
        // 4,000 km: air filter inspected, oil filter not.
        XCTAssertEqual(action("air-filter", at: 2), .inspect)
        XCTAssertNil(action("oil-filter", at: 2))
        // 8,000 km: air filter replaced, spark plug inspected, shocks inspected.
        XCTAssertEqual(action("air-filter", at: 3), .replace)
        XCTAssertEqual(action("spark-plug", at: 3), .inspect)
        XCTAssertEqual(action("front-shock", at: 3), .inspect)
        // 16,000 km: spark plug replaced.
        XCTAssertEqual(action("spark-plug", at: 5), .replace)
        XCTAssertEqual(Set(MaintenanceSchedule.beforeRide.map(\.id)), ["engine-oil", "tyres", "wheels"])
    }

    func testNextServiceWithoutRecords() {
        XCTAssertEqual(MaintenanceSchedule.nextService(odometer: nil, lastDone: nil), 1)
        XCTAssertEqual(MaintenanceSchedule.nextService(odometer: 800, lastDone: nil), 1)
        // A first service missed by less than 500 km is still shown as due.
        XCTAssertEqual(MaintenanceSchedule.nextService(odometer: 1_400, lastDone: nil), 1)
        XCTAssertEqual(MaintenanceSchedule.nextService(odometer: 1_600, lastDone: nil), 2)
        XCTAssertEqual(MaintenanceSchedule.nextService(odometer: 8_300, lastDone: nil), 3)
        XCTAssertEqual(MaintenanceSchedule.nextService(odometer: 9_000, lastDone: nil), 4)
        // A record wins over the odometer, so an overdue service stays due.
        XCTAssertEqual(MaintenanceSchedule.nextService(odometer: 9_000, lastDone: 2), 3)
    }

    func testStatusByDistance() {
        let soon = ServiceStatus(number: 3, odometer: 7_800, delivered: nil)
        XCTAssertEqual(soon.dueKm, 8_000)
        XCTAssertEqual(soon.remainingKm, 200)
        XCTAssertEqual(soon.state, .soon)
        XCTAssertEqual(soon.progress(odometer: 7_800), 0.95, accuracy: 0.001)

        let past = ServiceStatus(number: 3, odometer: 8_100.7, delivered: nil)
        XCTAssertEqual(past.remainingKm, -100)
        XCTAssertEqual(past.state, .due)

        let far = ServiceStatus(number: 3, odometer: 5_000, delivered: nil)
        XCTAssertEqual(far.state, .upcoming)
        XCTAssertEqual(far.progress(odometer: 5_000), 0.25, accuracy: 0.001)

        let unknown = ServiceStatus(number: 1, odometer: nil, delivered: nil)
        XCTAssertNil(unknown.remainingKm)
        XCTAssertEqual(unknown.state, .upcoming)
    }

    func testStatusByTimeWhicheverComesFirst() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Bangkok"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 11)))
        // Service 3 is at 12 months: delivered 13 months ago it is due though the distance is far.
        let delivered = try XCTUnwrap(calendar.date(byAdding: .month, value: -13, to: now))
        let late = ServiceStatus(number: 3, odometer: 5_000, delivered: delivered, now: now, calendar: calendar)
        XCTAssertEqual(late.state, .due)
        XCTAssertLessThan(try XCTUnwrap(late.remainingDays), 0)

        let recent = try XCTUnwrap(calendar.date(byAdding: .day, value: -355, to: now))
        let near = ServiceStatus(number: 3, odometer: 5_000, delivered: recent, now: now, calendar: calendar)
        XCTAssertEqual(near.state, .soon)
    }

    func testLongIntervals() throws {
        let belt = try XCTUnwrap(MaintenanceSchedule.intervals.first { $0.id == "belt" })
        let first = IntervalStatus(belt, lastKm: nil, odometer: 27_500)
        XCTAssertEqual(first.dueKm, 28_000)
        XCTAssertEqual(first.remainingKm, 500)
        XCTAssertTrue(first.isSoon)
        XCTAssertFalse(first.isDue)

        let after = IntervalStatus(belt, lastKm: 28_300, odometer: 30_000)
        XCTAssertEqual(after.dueKm, 56_300)
        XCTAssertFalse(after.isSoon)

        let overdue = IntervalStatus(belt, lastKm: nil, odometer: 29_000)
        XCTAssertTrue(overdue.isDue)
    }

    @MainActor
    func testLogKeepsRecordsAndDeliveryDate() throws {
        let suite = "MaintenanceScheduleTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let log = MaintenanceLog(defaults: defaults)
        XCTAssertNil(log.lastService)
        XCTAssertEqual(log.status(odometer: 2_000).number, 2)

        let delivered = Date(timeIntervalSince1970: 1_750_000_000)
        log.delivered = delivered
        log.add(ServiceRecord(number: 1, km: 1_020, date: Date(timeIntervalSince1970: 1_755_000_000)))
        log.add(ServiceRecord(number: 2, km: 4_100, date: Date(timeIntervalSince1970: 1_760_000_000), intervals: ["locks"]))
        XCTAssertEqual(log.lastService?.number, 2)
        // Past 12,000 km without the 8,000 km record, service 3 stays due.
        XCTAssertEqual(log.status(odometer: 12_600).number, 3)
        XCTAssertEqual(log.intervals(odometer: 5_000).first { $0.interval.id == "locks" }?.dueKm, 14_100)

        let reloaded = MaintenanceLog(defaults: defaults)
        XCTAssertEqual(reloaded.records.map(\.number), [2, 1])
        XCTAssertEqual(reloaded.delivered, delivered)

        reloaded.remove(try XCTUnwrap(reloaded.lastService))
        XCTAssertEqual(MaintenanceLog(defaults: defaults).lastService?.number, 1)
    }
}
