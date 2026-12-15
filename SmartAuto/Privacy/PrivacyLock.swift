import CommonCrypto
import Foundation
import LocalAuthentication
import Security
import SwiftUI
import UIKit

/// What the owner can put behind the passcode.
enum PrivacyArea: String, CaseIterable, Identifiable {
    case dashcam, trips

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashcam: return String(localized: "กล้องรถ")
        case .trips: return String(localized: "ทริป")
        }
    }
}

/// The six-digit passcode: kept as a salted PBKDF2 digest, never as digits.
enum Passcode {
    static let length = 6
    /// Wrong codes allowed before each further one costs a wait.
    static let freeAttempts = 5
    private static let saltLength = 16
    private static let digestLength = 32
    private static let rounds: UInt32 = 100_000

    static func seal(_ code: String) -> Data {
        var salt = Data(count: saltLength)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, saltLength, $0.baseAddress!) }
        precondition(status == errSecSuccess, "no random bytes for the passcode salt")
        return salt + digest(code, salt: salt)
    }

    static func matches(_ code: String, sealed: Data) -> Bool {
        guard sealed.count == saltLength + digestLength else { return false }
        let expected = sealed.suffix(digestLength)
        let actual = digest(code, salt: sealed.prefix(saltLength))
        // Constant time: every byte is compared whatever the first difference.
        return zip(expected, actual).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Codes anyone would try first: one digit repeated, or a straight run up or down.
    static func isWeak(_ code: String) -> Bool {
        let digits = code.compactMap(\.wholeNumberValue)
        guard digits.count == length else { return true }
        let steps = Set(zip(digits, digits.dropFirst()).map { $1 - $0 })
        return steps == [0] || steps == [1] || steps == [-1]
    }

    /// The wait after this many wrong codes in a row.
    static func wait(afterFailures failures: Int) -> TimeInterval {
        switch failures {
        case ..<freeAttempts: return 0
        case freeAttempts: return 60
        case freeAttempts + 1: return 5 * 60
        case freeAttempts + 2: return 15 * 60
        default: return 60 * 60
        }
    }

    private static func digest(_ code: String, salt: Data) -> Data {
        var key = Data(count: digestLength)
        let status = key.withUnsafeMutableBytes { out -> Int32 in
            salt.withUnsafeBytes { saltBytes -> Int32 in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, saltBytes.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                                     out.bindMemory(to: UInt8.self).baseAddress, out.count)
            }
        }
        precondition(status == Int32(kCCSuccess), "PBKDF2 failed")
        return key
    }
}

protocol PasscodeStoring {
    func read() -> Data?
    func write(_ sealed: Data) throws
    func remove()
}

/// This device only, and only while the iPhone is unlocked; never in backups.
struct KeychainPasscodeStore: PasscodeStoring {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.nextradeveloper.smartauto.privacy",
        kSecAttrAccount as String: "passcode"
    ]

    func read() -> Data? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    func write(_ sealed: Data) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: sealed,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func remove() {
        SecItemDelete(query as CFDictionary)
    }
}

/// Puts the dash camera and the trip routes behind a passcode, with Face ID or Touch ID.
/// One unlock opens every locked area until the app goes to the background. Used on the main thread.
final class PrivacyLock: ObservableObject {
    static let shared = PrivacyLock()

    enum Attempt: Equatable {
        case unlocked
        case wrong(attemptsLeft: Int)
        case wait(until: Date)
    }

    @Published private(set) var hasPasscode: Bool
    @Published private(set) var areas: Set<PrivacyArea>
    @Published private(set) var usesBiometrics: Bool
    @Published private(set) var isUnlocked = false
    @Published private(set) var lockedUntil: Date? = nil
    /// Face ID or Touch ID enrolment changed since its last unlock: the passcode is needed once.
    @Published private(set) var biometryChanged = false

    /// Each lock gets a new number, so Face ID is offered once per lock, not on every appearance.
    private(set) var lockNumber = 0
    var biometryOfferedForLock = -1
    /// The app's trip recorder, so "forgot passcode" can delete what the passcode protected.
    weak var trips: TripRecorder?

    private let store: PasscodeStoring
    private let defaults: UserDefaults
    private let now: () -> Date
    private var backgroundObserver: NSObjectProtocol?

    private enum Key {
        static let installed = "privacyLock.installed"
        static let areas = "privacyLock.areas"
        static let biometrics = "privacyLock.biometrics"
        static let failures = "privacyLock.failures"
        static let lockedUntil = "privacyLock.lockedUntil"
        static let biometryState = "privacyLock.biometryState"
    }

    init(store: PasscodeStoring = KeychainPasscodeStore(), defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.defaults = defaults
        self.now = now
        // The keychain outlives a reinstall; a passcode from before it would guard nothing.
        if !defaults.bool(forKey: Key.installed) {
            store.remove()
            defaults.set(true, forKey: Key.installed)
        }
        hasPasscode = store.read() != nil
        areas = Set((defaults.stringArray(forKey: Key.areas) ?? []).compactMap(PrivacyArea.init))
        usesBiometrics = defaults.bool(forKey: Key.biometrics)
        let until = defaults.double(forKey: Key.lockedUntil)
        lockedUntil = until > 0 ? Date(timeIntervalSince1970: until) : nil
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.lock() }
    }

    deinit {
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
    }

    // MARK: State

    /// `nil` is the lock's own settings, closed whenever a passcode is set.
    func isProtected(_ area: PrivacyArea?) -> Bool {
        hasPasscode && (area.map { areas.contains($0) } ?? true)
    }

    func isLocked(_ area: PrivacyArea?) -> Bool {
        isProtected(area) && !isUnlocked
    }

    func lock() {
        guard isUnlocked else { return }
        isUnlocked = false
        lockNumber += 1
    }

    /// Seconds still to wait after too many wrong codes, or nil.
    func waitRemaining(at date: Date) -> TimeInterval? {
        guard let lockedUntil, lockedUntil > date else { return nil }
        return lockedUntil.timeIntervalSince(date)
    }

    // MARK: Passcode

    func unlock(with code: String) -> Attempt {
        if let lockedUntil, lockedUntil > now() { return .wait(until: lockedUntil) }
        guard let sealed = store.read(), Passcode.matches(code, sealed: sealed) else {
            let failures = defaults.integer(forKey: Key.failures) + 1
            defaults.set(failures, forKey: Key.failures)
            let wait = Passcode.wait(afterFailures: failures)
            guard wait > 0 else { return .wrong(attemptsLeft: Passcode.freeAttempts - failures) }
            let until = now().addingTimeInterval(wait)
            setLockedUntil(until)
            return .wait(until: until)
        }
        clearFailures()
        if biometryChanged {
            // The owner proved it with the passcode: trust the new enrolment from its next scan.
            biometryChanged = false
            defaults.removeObject(forKey: Key.biometryState)
        }
        isUnlocked = true
        return .unlocked
    }

    /// Sets or changes the passcode; the first one locks every area.
    func setPasscode(_ code: String) throws {
        try store.write(Passcode.seal(code))
        if !hasPasscode { setAreas(Set(PrivacyArea.allCases)) }
        hasPasscode = true
        clearFailures()
        isUnlocked = true
    }

    func removePasscode() {
        store.remove()
        hasPasscode = false
        setBiometricsFlag(false)
        clearFailures()
        isUnlocked = false
    }

    /// Forgot passcode: the passcode goes, and the trips it protected go with it.
    @MainActor
    func resetDeletingTrips() throws {
        if let trips { try trips.deleteAll() } else { try TripStore.deleteAll() }
        removePasscode()
    }

    func setArea(_ area: PrivacyArea, locked: Bool) {
        var updated = areas
        if locked { updated.insert(area) } else { updated.remove(area) }
        setAreas(updated)
    }

    // MARK: Face ID / Touch ID

    /// The enrolled biometry, or `.none` when it is missing, not enrolled or not allowed.
    var biometry: LABiometryType {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return .none }
        return context.biometryType
    }

    /// The biometry the lock screen offers right now, if any.
    func biometryForUnlock(at date: Date) -> LABiometryType? {
        guard usesBiometrics, !biometryChanged, waitRemaining(at: date) == nil else { return nil }
        let type = biometry
        return type == .none ? nil : type
    }

    @MainActor
    @discardableResult
    func unlockWithBiometrics() async -> Bool {
        guard let context = await evaluateBiometrics() else { return false }
        let state = context.evaluatedPolicyDomainState
        if let saved = defaults.data(forKey: Key.biometryState), let state, saved != state {
            biometryChanged = true
            return false
        }
        if let state { defaults.set(state, forKey: Key.biometryState) }
        clearFailures()
        isUnlocked = true
        return true
    }

    /// Turning it on asks for one scan first, which also asks iOS for Face ID permission.
    @MainActor
    func setBiometrics(_ on: Bool) async {
        guard on else { setBiometricsFlag(false); return }
        guard let context = await evaluateBiometrics() else { return }
        defaults.set(context.evaluatedPolicyDomainState, forKey: Key.biometryState)
        biometryChanged = false
        setBiometricsFlag(true)
    }

    @MainActor
    private func evaluateBiometrics() async -> LAContext? {
        let context = LAContext()
        context.localizedFallbackTitle = String(localized: "ใส่รหัส")
        do {
            let passed = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                          localizedReason: String(localized: "เปิดดูกล้องรถและทริป"))
            return passed ? context : nil
        } catch {
            return nil
        }
    }

    // MARK: Storage

    private func setAreas(_ value: Set<PrivacyArea>) {
        areas = value
        defaults.set(value.map(\.rawValue).sorted(), forKey: Key.areas)
    }

    private func setBiometricsFlag(_ value: Bool) {
        usesBiometrics = value
        defaults.set(value, forKey: Key.biometrics)
        if !value { defaults.removeObject(forKey: Key.biometryState) }
    }

    private func setLockedUntil(_ value: Date?) {
        lockedUntil = value
        if let value { defaults.set(value.timeIntervalSince1970, forKey: Key.lockedUntil) }
        else { defaults.removeObject(forKey: Key.lockedUntil) }
    }

    private func clearFailures() {
        defaults.removeObject(forKey: Key.failures)
        setLockedUntil(nil)
    }
}

extension LABiometryType {
    var displayName: String? {
        switch self {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .none: return nil
        default: return "Optic ID"
        }
    }

    var symbol: String {
        switch self {
        case .touchID: return "touchid"
        case .faceID: return "faceid"
        default:
            if #available(iOS 17, *) { return "opticid" }
            return "faceid"
        }
    }
}
