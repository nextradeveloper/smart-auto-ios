import XCTest
@testable import SmartAuto

final class BikeReadingTests: XCTestCase {
    /// The line zt_keyd 3 sent in the emulator with the simulated MCU's values.
    private let line = "DATA odo=123460 trip=4295 range=250 fuel=6 temp=4 volt=143 miles=0 tpf=230 ttf=82 tpr=250 ttr=85 svc=3000 alt=-12"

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
        XCTAssertEqual(reading.serviceKm, 3000)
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
        store.selectVehicle("bike-a")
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
        again.selectVehicle("BIKE-A")
        XCTAssertEqual(again.reading, store.reading)
        XCTAssertFalse(again.isLive())   // heard is not kept: nothing is live after a restart
        defaults.removePersistentDomain(forName: "BikeReadingTests")
    }

    @MainActor
    func testOnlyReadyDataIsLiveAndHeartbeatsDoNotReviveOldValues() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BikeReadingFeedTests"))
        defaults.removePersistentDomain(forName: "BikeReadingFeedTests")
        let store = BikeDataStore(defaults: defaults)
        let old = BikeDataFeed(store: store)
        old.receive(.hello(version: 2))
        old.receive(.status(.ready))
        XCTAssertTrue(store.profile.installed)
        XCTAssertTrue(store.profile.needsUpdate)
        old.receive(.data(["odo": "200"]))
        old.receive(.alive)
        XCTAssertFalse(store.isLive())
        let new = BikeDataFeed(store: store)
        new.receive(.hello(version: 3))
        new.receive(.status(.ready))
        new.receive(.alive)
        XCTAssertFalse(store.isLive())
        new.receive(.data(["odo": "800"]))
        XCTAssertTrue(store.isLive())
        new.disconnect()
        new.receive(.alive)
        XCTAssertFalse(store.isLive())
        XCTAssertEqual(store.reading?.odometerKm, 80)
        defaults.removePersistentDomain(forName: "BikeReadingFeedTests")
    }

    @MainActor
    func testV2ProfileRestoresAsETCWithoutLosingButtonsOrLauncher() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = BikeDataStore(defaults: defaults)
        store.selectVehicle("my-bike")
        store.chooseModel(.g368ETC)
        let key = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first { $0.hasPrefix("dashProfile.") })
        var old = store.profile
        old.modelID = "368G V2"
        old.launcher = "088745f08f76c09d6771476c23bf5c02"
        old.forwardedActions = ["4359.2": .back]
        defaults.set(try JSONEncoder().encode(old), forKey: key)

        store.selectVehicle(nil)
        store.selectVehicle("my-bike")
        XCTAssertEqual(store.profile.modelID, "368G ETC (2026)")
        XCTAssertEqual(store.profile.model, .g368ETC)
        XCTAssertEqual(store.profile.variant?.checksum, old.launcher)
        XCTAssertEqual(store.profile.forwardedActions, old.forwardedActions)
        XCTAssertFalse(store.profile.installed)
    }

    @MainActor
    func testIndependentBikesAndFreshPhoneDiscovery() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "handlebarKeysInstalled")
        let store = BikeDataStore(defaults: defaults)
        let model = try XCTUnwrap(DashModel.all.first { $0.id == "368G" })
        let first = try XCTUnwrap(DashVariant(model: model, checksum: String(repeating: "a", count: 32)))
        let second = try XCTUnwrap(DashVariant(model: model, checksum: String(repeating: "b", count: 32)))
        store.selectVehicle("private-a")
        store.chooseModel(model)
        store.remember(first, result: .compatible)
        let feed = BikeDataFeed(store: store)
        feed.receive(.status(.ready))
        feed.receive(.hello(version: 4))
        feed.receive(.status(.unsupported))
        feed.receive(.data(["odo": "555"]))
        XCTAssertFalse(store.profile.installed)
        XCTAssertNil(store.reading)
        feed.receive(.status(.ready))
        XCTAssertTrue(store.profile.installed)
        XCTAssertEqual(store.profile.senderVersion, 4)
        feed.receive(.data(["odo": "1000", "tpf": "230", "ttf": "80"]))
        store.selectVehicle("private-b")
        XCTAssertNil(store.reading)
        XCTAssertNil(store.updated)
        XCTAssertFalse(store.isLive())
        XCTAssertFalse(store.profile.installed)
        XCTAssertNil(store.profile.model)
        XCTAssertEqual(store.compatibility(of: first), .compatible)
        XCTAssertNil(store.compatibility(of: second))
        XCTAssertNil(store.compatibility(of: first, sender: 99))
        store.chooseModel(model)
        store.remember(second, result: .unsupported)
        store.record(["odo": "9900"])
        feed.receive(.status(.ready))
        feed.receive(.data(["odo": "1050"]))
        XCTAssertEqual(store.reading?.odometerKm, 990)
        XCTAssertNil(store.reading?.front)
        XCTAssertFalse(store.profile.installed)
        store.selectVehicle(" PRIVATE-A ")
        XCTAssertEqual(store.profile.variant, first)
        XCTAssertTrue(store.profile.installed)
        XCTAssertFalse(store.isLive())
        feed.receive(.data(["odo": "2000"]))
        XCTAssertEqual(store.reading?.odometerKm, 100)
        XCTAssertEqual(store.reading?.front?.kPa, 230)
        store.selectVehicle(nil)
        XCTAssertNil(store.reading)
        XCTAssertFalse(store.profile.installed)
        let again = BikeDataStore(defaults: defaults)
        again.selectVehicle("private-b")
        XCTAssertEqual(again.profile.variant, second)
        XCTAssertEqual(again.compatibility(of: second), .unsupported)
        XCTAssertEqual(again.reading?.odometerKm, 990)
        XCTAssertFalse(defaults.dictionaryRepresentation().keys.contains { $0.uppercased().contains("PRIVATE-") })
    }

    func testSenderRequiresAKnownVersionAndReadyOnEachConnection() {
        var session = DashSenderSession()
        XCTAssertFalse(session.accept(.status(.ready)))
        XCTAssertFalse(session.accept(.hello(version: 0)))
        XCTAssertFalse(session.accept(.hello(version: DashKeyClient.currentVersion + 1)))
        XCTAssertTrue(session.accept(.hello(version: 2)))
        XCTAssertFalse(session.accept(.mode(1)))
        XCTAssertTrue(session.accept(.status(.ready)))
        XCTAssertTrue(session.accept(.mode(1)))
        XCTAssertFalse(session.accept(.data(["odo": "123"])))
        XCTAssertTrue(session.accept(.hello(version: 4)))
        XCTAssertFalse(session.accept(.data(["odo": "123"])))
        XCTAssertTrue(session.accept(.status(.ready)))
        XCTAssertTrue(session.accept(.data(["odo": "123"])))
        XCTAssertTrue(session.accept(.status(.unsupported)))
        XCTAssertFalse(session.accept(.data(["odo": "123"])))
    }
}
