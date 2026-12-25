import XCTest
@testable import SmartAuto

final class BikeReadingTests: XCTestCase {
    /// The line zt_keyd 3 sent in the emulator with the simulated MCU's values.
    private let line = "DATA odo=123460 trip=4295 range=250 fuel=6 temp=4 volt=143 miles=0 tpf=230 ttf=82 tpr=250 ttr=85 svc=15000 alt=-12"

    func testDataLineIsParsed() throws {
        guard case let .data(fields)? = DashKeyMessage(line: line) else { return XCTFail("not a DATA line") }
        let date = Date(timeIntervalSince1970: 1_000)
        let reading = BikeReading(fields: fields, at: date)
        XCTAssertEqual(reading.odometerKm, 12346.0)
        XCTAssertEqual(reading.tripKm, 429.5)
        XCTAssertEqual(reading.rangeKm, 250)
        XCTAssertEqual(reading.fuelBars, 6)
        XCTAssertEqual(reading.coolantBars, 4)
        XCTAssertEqual(reading.batteryVolts, 14.3)
        XCTAssertEqual(reading.dashInMiles, false)
        XCTAssertEqual(reading.serviceKm, 2654)   // due at 15,000 km, now at 12,346
        XCTAssertEqual(reading.altitude, -12)
        XCTAssertEqual(reading.front, TyreReading(kPa: 230, celsius: 32, seen: date))
        XCTAssertEqual(reading.rear, TyreReading(kPa: 250, celsius: 35, seen: date))
    }

    func testValuesTheDashDoesNotHaveAreLeftOut() throws {
        guard case let .data(fields)? = DashKeyMessage(line: "DATA odo=0 fuel=255 temp=0 volt=0 svc=0") else {
            return XCTFail("not a DATA line")
        }
        let reading = BikeReading(fields: fields)
        XCTAssertNil(reading.odometerKm)
        XCTAssertNil(reading.fuelBars)
        XCTAssertNil(reading.coolantBars)
        XCTAssertNil(reading.batteryVolts)
        XCTAssertNil(reading.serviceKm)
        XCTAssertFalse(reading.hasTyres)
        XCTAssertNil(DashKeyMessage(line: "DATA"))
        XCTAssertNil(DashKeyMessage(line: "DATA odo"))
    }

    /// As the dash counts it: due at an odometer reading, and nothing for 0 or 0xFFFE.
    func testServiceDistanceIsWhatIsLeft() throws {
        func left(_ line: String) throws -> Int? {
            guard case let .data(fields)? = DashKeyMessage(line: line) else { throw XCTSkip("not a DATA line") }
            return BikeReading(fields: fields).serviceKm
        }
        XCTAssertEqual(try left("DATA odo=59995 svc=6000"), 1)
        XCTAssertEqual(try left("DATA odo=61200 svc=6000"), -120)
        XCTAssertEqual(try left("DATA odo=700005 svc=74000"), 4000)
        XCTAssertNil(try left("DATA odo=61200 svc=0"))
        XCTAssertNil(try left("DATA odo=61200 svc=65534"))
        XCTAssertNil(try left("DATA svc=6000"))
    }

    func testTyreStatusAgainstTheRecommendedPressure() {
        XCTAssertEqual(TyreStatus(kPa: nil, target: 230), .waiting)
        XCTAssertEqual(TyreStatus(kPa: 230, target: 230), .normal)
        XCTAssertEqual(TyreStatus(kPa: 260, target: 230), .normal)   // warm
        XCTAssertEqual(TyreStatus(kPa: 200, target: 230), .low)
        XCTAssertEqual(TyreStatus(kPa: 180, target: 230), .veryLow)
        XCTAssertEqual(TyreStatus(kPa: 290, target: 230), .high)
        XCTAssertEqual(PressureUnit.psi.format(230), "33.4")
        XCTAssertEqual(PressureUnit.bar.format(230), "2.30")
        XCTAssertEqual(PressureUnit.kPa.format(230), "230")
    }

    /// Lines zt_keyd 4 sent in the emulator: ignition on before rolling, then sport mode with
    /// the TCS switched off, rear ABS off and the high beam, then engine and service lights.
    func testWarningLightsAndRidingMode() throws {
        func reading(_ line: String) throws -> BikeReading {
            guard case let .data(fields)? = DashKeyMessage(line: line) else { throw XCTSkip("not a DATA line") }
            return BikeReading(fields: fields)
        }
        let ignition = try reading("DATA odo=123456 fuel=6 temp=4 lt=4 s89=128 rabs=1")
        XCTAssertEqual(ignition.isOn(.abs), true)
        XCTAssertEqual(ignition.isOn(.tcs), true)
        XCTAssertEqual(ignition.isOn(.rearABSOff), false)
        XCTAssertEqual(ignition.ridingMode, .eco)
        XCTAssertEqual(ignition.warnings, [.abs, .tcs])

        let sport = try reading("DATA fuel=0 temp=8 lt=32 s89=160 rabs=0")
        XCTAssertEqual(sport.isOn(.highBeam), true)
        XCTAssertEqual(sport.ridingMode, .sport)
        XCTAssertEqual(sport.warnings, [.tcs, .rearABSOff, .overheat, .lowFuel])   // the high beam is no warning

        let engine = try reading("DATA lt=129 s89=0 rabs=1")
        XCTAssertEqual(engine.warnings, [.engine, .service])

        let older = try reading("DATA odo=123456 fuel=6")   // zt_keyd 3: no lights in the line
        XCTAssertNil(older.isOn(.engine))
        XCTAssertNil(older.ridingMode)
        XCTAssertEqual(older.warnings, [])
    }

    @MainActor
    func testStoreKeepsTyresWhileTheSensorsSleepAndSurvivesARestart() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BikeReadingTests"))
        defaults.removePersistentDomain(forName: "BikeReadingTests")
        let store = BikeDataStore(defaults: defaults)
        let ride = Date(timeIntervalSince1970: 1_000)
        store.record(["odo": "123460", "tpf": "230", "ttf": "82", "tpr": "250", "ttr": "85"], at: ride)
        // parked: the tyre sensors stop reporting, the odometer is still there
        store.record(["odo": "123461"], at: ride.addingTimeInterval(600))
        XCTAssertEqual(store.reading?.odometerKm, 12346.1)
        XCTAssertEqual(store.reading?.front?.kPa, 230)
        XCTAssertEqual(store.reading?.rear?.seen, ride)
        XCTAssertTrue(store.isLive(at: ride.addingTimeInterval(605)))
        XCTAssertFalse(store.isLive(at: ride.addingTimeInterval(700)))
        XCTAssertEqual(store.recentOdometer(within: 1800, now: ride.addingTimeInterval(1200)), 12346.1)
        XCTAssertNil(store.recentOdometer(within: 1800, now: ride.addingTimeInterval(4000)))

        let again = BikeDataStore(defaults: defaults)
        XCTAssertEqual(again.reading, store.reading)
        XCTAssertFalse(again.isLive())   // heard is not kept: nothing is live after a restart
        defaults.removePersistentDomain(forName: "BikeReadingTests")
    }

    @MainActor
    func testOnlyAVersion3ProgramCountsAsLive() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BikeReadingFeedTests"))
        defaults.removePersistentDomain(forName: "BikeReadingFeedTests")
        let store = BikeDataStore(defaults: defaults)
        let old = BikeDataFeed(store: store)
        old.receive(.hello(version: 2))
        old.receive(.alive)
        XCTAssertFalse(store.isLive())
        let new = BikeDataFeed(store: store)
        new.receive(.hello(version: 3))
        XCTAssertTrue(store.isLive())
        defaults.removePersistentDomain(forName: "BikeReadingFeedTests")
    }
}
