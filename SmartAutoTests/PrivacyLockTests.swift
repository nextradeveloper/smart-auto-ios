import XCTest
@testable import SmartAuto

private final class MemoryPasscodeStore: PasscodeStoring {
    var sealed: Data?
    func read() -> Data? { sealed }
    func write(_ sealed: Data) throws { self.sealed = sealed }
    func remove() { sealed = nil }
}

final class PrivacyLockTests: XCTestCase {
    private var defaults: UserDefaults!
    private var store: MemoryPasscodeStore!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "PrivacyLockTests")
        defaults.removePersistentDomain(forName: "PrivacyLockTests")
        store = MemoryPasscodeStore()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "PrivacyLockTests")
        super.tearDown()
    }

    private func makeLock() -> PrivacyLock {
        PrivacyLock(store: store, defaults: defaults, now: { [unowned self] in self.clock })
    }

    func testSealedPasscodeMatchesOnlyItself() {
        let sealed = Passcode.seal("482915")
        XCTAssertTrue(Passcode.matches("482915", sealed: sealed))
        XCTAssertFalse(Passcode.matches("482916", sealed: sealed))
        XCTAssertNil(sealed.range(of: Data("482915".utf8)), "digits must never be stored")
        XCTAssertNotEqual(Passcode.seal("482915"), sealed, "each passcode gets its own salt")
    }

    func testWeakPasscodes() {
        for weak in ["000000", "111111", "123456", "654321", "012345", "98765", ""] {
            XCTAssertTrue(Passcode.isWeak(weak), weak)
        }
        for fine in ["482915", "123457", "112233", "135790"] {
            XCTAssertFalse(Passcode.isWeak(fine), fine)
        }
    }

    func testNothingIsLockedWithoutAPasscode() {
        let lock = makeLock()
        XCTAssertFalse(lock.isLocked(.dashcam))
        XCTAssertFalse(lock.isLocked(.trips))
        XCTAssertFalse(lock.isLocked(nil))
    }

    func testFirstPasscodeLocksEveryAreaAfterTheAppLeaves() throws {
        let lock = makeLock()
        try lock.setPasscode("482915")
        XCTAssertEqual(lock.areas, Set(PrivacyArea.allCases))
        XCTAssertFalse(lock.isLocked(.dashcam), "setting it proves the owner knows it")

        lock.lock()
        XCTAssertTrue(lock.isLocked(.dashcam))
        XCTAssertTrue(lock.isLocked(.trips))
        XCTAssertTrue(lock.isLocked(nil))

        lock.setArea(.trips, locked: false)
        XCTAssertFalse(lock.isLocked(.trips))
        XCTAssertTrue(lock.isLocked(.dashcam))

        XCTAssertEqual(lock.unlock(with: "482915"), .unlocked)
        XCTAssertFalse(lock.isLocked(.dashcam))
    }

    func testWrongCodesCostAGrowingWait() throws {
        let lock = makeLock()
        try lock.setPasscode("482915")
        lock.lock()

        for left in (1 ..< Passcode.freeAttempts).reversed() {
            XCTAssertEqual(lock.unlock(with: "000001"), .wrong(attemptsLeft: left))
        }
        XCTAssertEqual(lock.unlock(with: "000001"), .wait(until: clock.addingTimeInterval(60)))
        // The right code waits too, and the wait survives a relaunch.
        XCTAssertEqual(lock.unlock(with: "482915"), .wait(until: clock.addingTimeInterval(60)))
        XCTAssertEqual(makeLock().waitRemaining(at: clock), 60)

        clock.addTimeInterval(61)
        XCTAssertEqual(lock.unlock(with: "000001"), .wait(until: clock.addingTimeInterval(5 * 60)))

        clock.addTimeInterval(5 * 60 + 1)
        XCTAssertEqual(lock.unlock(with: "482915"), .unlocked)
        lock.lock()
        XCTAssertEqual(lock.unlock(with: "000001"), .wrong(attemptsLeft: Passcode.freeAttempts - 1),
                       "a right code starts the count again")
    }

    func testTurningOffUnlocksEverything() throws {
        let lock = makeLock()
        try lock.setPasscode("482915")
        lock.lock()
        lock.removePasscode()
        XCTAssertFalse(lock.hasPasscode)
        XCTAssertFalse(lock.isLocked(.dashcam))
        XCTAssertNil(store.sealed)
    }

    func testPasscodeFromBeforeAReinstallIsDropped() throws {
        try makeLock().setPasscode("482915")
        XCTAssertTrue(makeLock().hasPasscode, "kept across launches")

        defaults.removePersistentDomain(forName: "PrivacyLockTests")   // app deleted; keychain stays
        let reinstalled = makeLock()
        XCTAssertFalse(reinstalled.hasPasscode)
        XCTAssertNil(store.sealed)
    }
}
