import CoreLocation
import UIKit
import XCTest
@testable import SmartAuto

final class RideTests: XCTestCase {
    /// Full to full: odometer difference over the litres put in since, the first full fill only
    /// starting the count; a part fill in between adds its litres.
    func testKilometresPerLitre() {
        let day: TimeInterval = 86_400
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = FuelFill(date: start, liters: 10, total: 380, odometer: 1000, full: true, fuel: "95")
        let part = FuelFill(date: start.addingTimeInterval(day), liters: 5, total: 190, odometer: nil, full: false, fuel: "95")
        let second = FuelFill(date: start.addingTimeInterval(2 * day), liters: 5, total: 190, odometer: 1300, full: true, fuel: "95")
        let stats = FuelStats([second, first, part])
        XCTAssertEqual(stats.kmPerLiter[second.id] ?? 0, 30, accuracy: 0.001)
        XCTAssertNil(stats.kmPerLiter[first.id])
        XCTAssertEqual(stats.overallKmPerLiter ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(stats.bahtPerKm ?? 0, 380.0 / 300, accuracy: 0.001)
    }

    /// Without odometer readings, the trips recorded between two full fills give the distance.
    func testKilometresPerLitreFromTrips() {
        let day: TimeInterval = 86_400
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = FuelFill(date: start, liters: 10, total: 380, odometer: nil, full: true, fuel: "95")
        let second = FuelFill(date: start.addingTimeInterval(3 * day), liters: 8, total: 300, odometer: nil, full: true, fuel: "95")
        func trip(_ offset: TimeInterval, _ meters: Double) -> TripSummary {
            TripSummary(id: UUID(), start: start.addingTimeInterval(offset), end: start.addingTimeInterval(offset + 600),
                        distance: meters, movingTime: 600, maxSpeed: 20, maxLeanLeft: 0, maxLeanRight: 0)
        }
        let trips = [trip(-day, 50_000), trip(day, 120_000), trip(2 * day, 120_000)]
        let stats = FuelStats([first, second], trips: trips)
        XCTAssertEqual(stats.kmPerLiter[second.id] ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(stats.series.map(\.fromTrips), [true])
        XCTAssertNil(FuelStats([first, second]).overallKmPerLiter)
    }

    /// Six months oldest first, the empty ones included.
    func testRecentMonths() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Bangkok")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6))!
        let november = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20))!
        let fills = [FuelFill(date: now, liters: 5, total: 200, fuel: "95"),
                     FuelFill(date: november, liters: 4, total: 150, fuel: "95")]
        let months = FuelMonth.recent(fills, count: 6, now: now, calendar: calendar)
        XCTAssertEqual(months.count, 6)
        XCTAssertEqual(months.map(\.baht), [0, 0, 0, 0, 150, 200])
        XCTAssertEqual(calendar.component(.month, from: months[0].month), 7)
    }

    /// Below 12.0 V warns, once per twelve hours; a charging reading never does.
    func testLowBatteryWarning() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(VehicleAlerts.shouldWarnBattery(volts: 11.8, lastWarned: nil, now: now))
        XCTAssertFalse(VehicleAlerts.shouldWarnBattery(volts: 12.4, lastWarned: nil, now: now))
        XCTAssertFalse(VehicleAlerts.shouldWarnBattery(volts: 14.1, lastWarned: nil, now: now))
        XCTAssertFalse(VehicleAlerts.shouldWarnBattery(volts: 11.8, lastWarned: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(VehicleAlerts.shouldWarnBattery(volts: 11.8, lastWarned: now.addingTimeInterval(-13 * 3600), now: now))
    }

    /// Two minutes north at 10 m/s make a 1.2 km trip; ten minutes parked with GPS wandering add nothing.
    func testTripCountsOnlyMoving() {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        var builder = TripBuilder()
        var coordinate = CLLocationCoordinate2D(latitude: 13.0, longitude: 100.0)
        for second in 0 ... 120 {
            builder.add(fix(coordinate, speed: 10, at: time.addingTimeInterval(Double(second))))
            coordinate.latitude += 10 / 110_540.0
        }
        for second in 1 ... 600 {
            let wander = CLLocationCoordinate2D(latitude: coordinate.latitude + Double(second % 3) * 4 / 110_540.0,
                                                longitude: coordinate.longitude)
            builder.add(fix(wander, speed: 0, at: time.addingTimeInterval(120 + Double(second))))
        }
        let trip = builder.finish()
        XCTAssertEqual(trip?.summary.distance ?? 0, 1200, accuracy: 15)
        XCTAssertEqual(trip?.summary.movingTime ?? 0, 120, accuracy: 1)
        XCTAssertEqual(trip?.summary.maxSpeed ?? 0, 10, accuracy: 0.01)
        XCTAssertGreaterThan(trip?.points.count ?? 0, 50)
    }

    /// Walking pace never starts a trip.
    func testSlowDoesNotStartATrip() {
        var builder = TripBuilder()
        builder.add(fix(CLLocationCoordinate2D(latitude: 13, longitude: 100), speed: 1.5, at: Date()))
        XCTAssertNil(builder.summary)
    }

    /// 72 km/h turning at 0.3 rad/s: about 31 degrees.
    func testLeanFromSpeedAndTurnRate() {
        XCTAssertEqual(LeanMeter.lean(speed: 20, yawRate: 0.3), 31.4, accuracy: 0.2)
        XCTAssertEqual(LeanMeter.lean(speed: 20, yawRate: -0.3), -31.4, accuracy: 0.2)
    }

    func testSpeedLimitTags() {
        XCTAssertEqual(TripRoads.limit(["maxspeed": "80"]), 80)
        XCTAssertEqual(TripRoads.limit(["maxspeed": "90", "maxspeed:motorcycle": "70"]), 70)
        XCTAssertEqual(TripRoads.limit(["maxspeed": "TH:urban"]), 80)
        XCTAssertEqual(TripRoads.limit(["maxspeed": "30 mph"]), 48)
        XCTAssertNil(TripRoads.limit(["maxspeed": "signals"]))
        let namedHighway = NSLocalizedString("%@ (ทล.%@)", comment: "Named highway with route number")
        let numberedHighway = NSLocalizedString("ทางหลวง %@", comment: "Highway with a route number")
        XCTAssertEqual(TripRoads.name(["name:th": "ถนนพหลโยธิน", "ref": "1"]),
                       String(format: namedHighway, "ถนนพหลโยธิน", "1"))
        XCTAssertEqual(TripRoads.name(["ref": "3215"]), String(format: numberedHighway, "3215"))
    }

    /// 15 s at 108 km/h on an 80 road, then 15 s at 72: one stretch over the limit, on that road.
    func testSpeedingOnARoad() {
        let road = MappedRoad(name: "ถนนทดสอบ", limit: 80, latitudes: [13.0, 13.02], longitudes: [100.0, 100.0])
        var points: [TripPoint] = []
        var latitude = 13.0
        for second in 0 ..< 30 {
            let speed = second < 15 ? 30.0 : 20.0
            points.append(TripPoint(latitude: latitude, longitude: 100.0, time: Double(second), speed: speed))
            latitude += speed / 110_540
        }
        let analysis = TripRoads.analyze(points, roads: [road], assumedLimit: 90)
        XCTAssertEqual(analysis.speeding.count, 1)
        XCTAssertEqual(analysis.speeding.first?.road, "ถนนทดสอบ")
        XCTAssertEqual(analysis.speeding.first?.limit, 80)
        XCTAssertEqual((analysis.speeding.first?.maxSpeed ?? 0) * 3.6, 108, accuracy: 0.1)
        XCTAssertEqual(analysis.roads.first?.name, "ถนนทดสอบ")
        XCTAssertEqual(analysis.roads.first?.distance ?? 0, 15 * 30 + 15 * 20 - 20, accuracy: 40)
    }

    /// One point on a crossing street between two on the main road belongs to the main road.
    func testCrossingStreetIsSmoothedOut() {
        XCTAssertEqual(TripRoads.smooth([0, 0, 1, 0, 0]), [0, 0, 0, 0, 0])
        XCTAssertEqual(TripRoads.smooth([0, 0, 1, 1, 1, 1]), [0, 0, 1, 1, 1, 1])
    }

    private func fix(_ coordinate: CLLocationCoordinate2D, speed: Double, at time: Date) -> CLLocation {
        CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                   course: 0, speed: speed, timestamp: time)
    }
    func testPumpBrandFromStationName() {
        XCTAssertEqual(FuelBrand.detect("PTT Station พระราม 2"), .ptt)
        XCTAssertEqual(FuelBrand.detect("ปั๊ม ปตท. บางนา"), .ptt)
        XCTAssertEqual(FuelBrand.detect("Bangchak Ladprao"), .bangchak)
        XCTAssertEqual(FuelBrand.detect("Shell Select"), .shell)
        XCTAssertEqual(FuelBrand.detect("PT Max Energy"), .pt)
        XCTAssertEqual(FuelBrand.detect("ปั๊มพีที ลำลูกกา"), .pt)
        XCTAssertEqual(FuelBrand.detect("Esso Rama 9"), .esso)
        XCTAssertNil(FuelBrand.detect("Optima Garage"))
        XCTAssertNil(FuelBrand.detect(""))
    }

    func testPumpBrandLogosAreBundled() throws {
        XCTAssertNil(FuelBrand.other.logoAssetName)
        for brand in FuelBrand.allCases where brand != .other {
            let name = try XCTUnwrap(brand.logoAssetName, brand.name)
            XCTAssertNotNil(UIImage(named: name, in: .main, compatibleWith: nil), name)
        }
    }

    func testFillsSavedBeforeBrandsStillLoad() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":0,"liters":5,"total":200,"full":true,"fuel":"95","station":"Shell Rama 4"}]"#
        let fills = try JSONDecoder().decode([FuelFill].self, from: Data(json.utf8))
        XCTAssertNil(fills[0].brand)
        XCTAssertEqual(fills[0].shownBrand, .shell)
    }
}
