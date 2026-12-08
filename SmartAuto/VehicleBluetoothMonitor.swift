import CoreBluetooth
import Combine
import Foundation
import UIKit

// ZONTES Smart 1.12 BLE authentication (vf9.a). The key mixes in the vehicle's 6-digit
// Bluetooth password: the factory value is the PKE code's last six characters, and binding in
// the official app makes the owner type a new one (BindMotorActivity, action 11), kept only on
// that phone and in its share QR codes, so it differs from bike to bike.
enum LegacyBluetoothProtocol {
    /// The Bluetooth password most bound vehicles use; tried first.
    static let password = "000000"
    /// Other passwords owners commonly type when binding; tried after the factory one.
    static let commonPasswords = ["123456", "888888"]
    /// Version query. The official app sends it to check a password: it moves nothing on the
    /// vehicle, and a wrong password gets a trailing 0 like any refused action.
    static let versionQuery = "10"

    /// The factory password: the PKE code's last six characters (BindMotorActivity).
    static func factoryPassword(pke: String) -> String { String(pke.suffix(6)) }

    /// Passwords to try, in order: the one kept for this vehicle, 000000, the factory one, then
    /// the common ones.
    static func passwordCandidates(pke: String, saved: String?) -> [String] {
        var list: [String] = []
        for candidate in ([saved, password, factoryPassword(pke: pke)].compactMap { $0 } + commonPasswords) where !list.contains(candidate) {
            list.append(candidate)
        }
        return list
    }

    /// Six characters, as the official app requires.
    static func isValidPassword(_ password: String) -> Bool {
        password.count == 6 && password.unicodeScalars.allSatisfy { (33...126).contains($0.value) }
    }

    /// The password's bytes the way the official app reads them (vf9.N): pairs of hex digits,
    /// where a non-hex character counts as -1, as Java's Character.digit gives.
    static func passwordBytes(_ password: String) -> [UInt8] {
        let digits = password.replacingOccurrences(of: "0x", with: "", options: .anchored)
            .map { Int(String($0), radix: 16) ?? -1 }
        return stride(from: 0, to: digits.count - 1, by: 2).map { UInt8(truncatingIfNeeded: (digits[$0] << 4) + digits[$0 + 1]) }
    }

    /// What the vehicle reports without being asked for an action.
    struct Reading: Equatable {
        var locked: Bool?
        var voltage: Double?
    }

    /// Every challenge reply carries the battery voltage in tenths of a volt
    /// (`*AT,{PKE},10,008,{challenge},{126}…#`), and the prime reply carries the lock state
    /// (`*AT,{PKE},10,001,7,{1 locked | 2 unlocked}#`), as the official app reads them.
    static func reading(fields: [String], pke: String) -> Reading? {
        guard fields.count >= 6, ["*AT", "*BT"].contains(fields[0]), fields[1] == pke, fields[2] == "10" else { return nil }
        if fields[3] == "008" {
            guard let tenths = Double(fields[5]), (50...200).contains(tenths) else { return nil }
            return Reading(voltage: tenths / 10)
        }
        guard fields[3] == "001", fields[4] == "7" else { return nil }
        switch fields[5] {
        case "1": return Reading(locked: true)
        case "2": return Reading(locked: false)
        default: return nil
        }
    }

    enum Response: Equatable {
        case challenge(String)
        case acknowledged
        case rejected
        case ignored
    }

    static func response(fields: [String], pke: String, action: String, awaitingChallenge: Bool) -> Response {
        guard fields.count >= 5, fields[1] == pke, fields[2] == "10" else { return .ignored }
        if awaitingChallenge, ["*AT", "*BT"].contains(fields[0]), fields[3] == "008" {
            let value = fields[4]
            guard value.utf8.count == 8, value.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { return .ignored }
            return .challenge(value)
        }
        guard !awaitingChallenge, fields[0] == "*AT", fields[3] == "001", fields[4] == action else { return .ignored }
        if fields.count == 5 { return .acknowledged }
        // As in the official app, a trailing 0 is a refusal for every action.
        if fields.last == "0" { return .rejected }
        if fields[5] == "1" { return .acknowledged }
        // The version query answers with version data instead of a status flag.
        return action == versionQuery ? .acknowledged : .ignored
    }

    static func packet(action: String, pke: String, mcu: String, challenge: String, password: String) throws -> Data {
        func hex(_ string: String, count: Int) throws -> [UInt8] {
            guard string.utf8.count == count * 2 else { throw ZontesError.invalidVehicleKey }
            var result = [UInt8]()
            var index = string.startIndex
            while index < string.endIndex {
                let end = string.index(index, offsetBy: 2)
                guard let byte = UInt8(string[index..<end], radix: 16) else { throw ZontesError.invalidVehicleKey }
                result.append(byte)
                index = end
            }
            return result
        }
        let code = Array(pke.utf8)
        guard (1...64).contains(code.count), code.allSatisfy({ (33...126).contains($0) && $0 != 44 && $0 != 35 }),
              ["1", "2", "5", "6", versionQuery].contains(action) else { throw ZontesError.invalidVehicleKey }
        let seed = try hex(mcu, count: 16)
        let nonce = try hex(challenge, count: 4)
        let mixed = passwordBytes(password)
        guard !mixed.isEmpty else { throw ZontesError.invalidVehicleKey }
        var key = [UInt8](try LegacyRemoteProtocol.aesECBEncrypt(Data(seed), key: Data("TAYOBTa1YCWc2gTS".utf8)))
        for i in 0..<4 { key[12 + i] ^= nonce[i] }
        for i in 0..<min(3, mixed.count) { key[i] ^= mixed[i] }
        var block = Array(code.prefix(15))
        block += Array(repeating: 0, count: 16 - block.count)
        let signature = try LegacyRemoteProtocol.aesECBEncrypt(Data(block), key: Data(key))
            .map { String(format: "%02x", $0) }.joined()
        return Data("*BT,\(pke),10,001,\(action),\(signature)#".utf8)
    }
}

/// Run independently of BLE so failure/retry behavior can be tested without a vehicle.
enum VehicleSignalSequence {
    @MainActor
    static func run(locked: Bool?, send: (VehicleCommand) async throws -> Void,
                    pause: (UInt64) async -> Void = { duration in _ = try? await Task.sleep(nanoseconds: duration) }) async throws {
        if locked == false {
            try await send(.lock)
            return
        }
        var unlockFailure: Error?
        do { try await send(.unlock) } catch { unlockFailure = error }
        // Even a lost unlock acknowledgement may leave the vehicle unlocked.
        if unlockFailure == nil { await pause(1_200_000_000) }
        for attempt in 0..<3 {
            if attempt > 0 { await pause(800_000_000) }
            do {
                try await send(.lock)
            } catch { continue }
            if let unlockFailure { throw unlockFailure }
            return
        }
        throw ZontesError.message(String(localized: "ยังยืนยันการล็อกกลับไม่ได้ อยู่ใกล้รถแล้วกดล็อกรถอีกครั้ง"))
    }
}

@MainActor
final class VehicleBluetoothMonitor: NSObject, ObservableObject {
    enum Status: Equatable {
        case unavailable, unauthorized, poweredOff, ready, scanning, connecting, connected(String)
        var title: String {
            switch self {
            case .unavailable: return String(localized: "ไม่พร้อมใช้งาน")
            case .unauthorized: return String(localized: "ไม่ได้รับอนุญาต")
            case .poweredOff: return String(localized: "ปิดอยู่")
            case .ready: return String(localized: "ยังไม่เชื่อมต่อ")
            case .scanning: return String(localized: "กำลังค้นหารถ")
            case .connecting: return String(localized: "กำลังเชื่อมต่อ")
            case .connected: return String(localized: "เชื่อมต่อแล้ว")
            }
        }
        var symbol: String { isPositive ? "bolt.horizontal.circle.fill" : "antenna.radiowaves.left.and.right" }
        var isPositive: Bool { if case .connected = self { return true }; return false }
    }
    /// One link to the vehicle for the whole app: the screens, Siri and the widgets share it.
    static let shared = VehicleBluetoothMonitor()

    @Published private(set) var status: Status = .unavailable {
        didSet {
            guard status.isPositive != oldValue.isPositive else { return }
            VehicleWidgetSync.record(connected: status.isPositive)
        }
    }
    @Published private(set) var commandInProgress: VehicleCommand?
    /// Live from the vehicle while connected; nil until it reports.
    @Published private(set) var isLocked: Bool? {
        didSet { if let isLocked, isLocked != oldValue { VehicleWidgetSync.record(locked: isLocked) } }
    }
    /// Keep recovery visible across finder dismissal and Bluetooth reconnects.
    @Published private(set) var requiresRelock = false
    @Published private(set) var signalInProgress = false
    /// No known password works for this vehicle: ask the rider for the one set in the ZONTES app.
    @Published private(set) var needsPassword = false
    @Published private(set) var isCheckingPassword = false
    @Published private(set) var batteryVoltage: Double? {
        didSet { if let batteryVoltage, batteryVoltage != oldValue { VehicleWidgetSync.record(voltage: batteryVoltage) } }
    }
    /// Smoothed RSSI in dBm while the find screen measures it.
    @Published private(set) var signalStrength: Int?

    enum Event { case connected, locked, unlocked, disconnected }
    /// Called directly, not through SwiftUI, so it also runs while the app is in the background.
    var onEvent: (@MainActor (Event) -> Void)?
    /// The link to the bike came up (true) or went down; for the dash screen's auto connect.
    var onLinkChange: (@MainActor (Bool) -> Void)?
    private var proximityTimer: Timer?
    private var smoothedRSSI: Double?
    private let serviceID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private let writeID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private let notifyID = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writer: CBCharacteristic?
    private var pke = ""
    private var mcu = ""
    private var frameBuffer = ""
    private var continuation: CheckedContinuation<Void, Error>?
    private var action = ""
    /// The Bluetooth password the current exchange signs with.
    private var password = LegacyBluetoothProtocol.password
    /// A challenge the vehicle sent after this action was signed; it replaces the one used.
    private var newerChallenge: String?
    private var retriedWithNewerChallenge = false
    private var phase = 0 // 0 idle, 1 challenge, 2 action submitted, 3 battery reading
    private var readingID = 0
    private var chunks: [Data] = []
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var writePending = false
    private var generation = 0
    private var operationID = 0
    private var notificationCount = 0
    private var ignoredFrameCount = 0

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    /// First and last four characters, enough to tell two MCU IDs apart in a shared log.
    static func fingerprint(_ mcu: String) -> String {
        let value = mcu.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard value.count > 8 else { return value.isEmpty ? "(none)" : "(\(value.count) chars)" }
        return "\(value.prefix(4))…\(value.suffix(4)) (\(value.count) chars)"
    }

    func configure(pke: String, mcu: String) {
        guard self.pke != pke || self.mcu != mcu else { return }
        if self.pke != pke.trimmingCharacters(in: .whitespacesAndNewlines) { requiresRelock = false }
        generation += 1
        finish(ZontesError.commandConnectionClosed)
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        self.peripheral = nil
        writer = nil
        isLocked = nil; batteryVoltage = nil; needsPassword = false
        self.pke = pke.trimmingCharacters(in: .whitespacesAndNewlines)
        self.mcu = mcu.trimmingCharacters(in: .whitespacesAndNewlines)
        refresh()
    }

    var hasVehicle: Bool { !pke.isEmpty }

    /// Siri or a widget started the app with no screen: take the vehicle from the saved pairing.
    func configureFromSavedSession() {
        guard pke.isEmpty, let session = ZontesSessionStore.load(), !session.carCode.isEmpty else { return }
        configure(pke: session.carCode, mcu: session.mcuID)
    }

    /// Connects if needed and waits for the link, for actions started outside the app's screens.
    func waitUntilConnected(seconds: Double) async -> Bool {
        if status.isPositive, writer != nil { return true }
        refresh()
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if status.isPositive, writer != nil { return true }
            if status == .ready { refresh() }
        }
        return false
    }

    private static func peripheralKey(_ pke: String) -> String { "ble.peripheral.\(pke)" }

    func refresh() {
        guard central.state == .poweredOn else { update(central.state); return }
        guard !pke.isEmpty else { status = .ready; return }
        if status.isPositive || status == .connecting { return }
        generation += 1
        let current = generation
        // In the background iOS reports nothing to a scan without service UUIDs, so connect to
        // the vehicle seen before by its identifier instead.
        if UIApplication.shared.applicationState != .active,
           let saved = UserDefaults.standard.string(forKey: Self.peripheralKey(pke)).flatMap(UUID.init(uuidString:)),
           let known = central.retrievePeripherals(withIdentifiers: [saved]).first {
            status = .connecting
            peripheral = known
            known.delegate = self
            central.connect(known)
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak known] in
                guard let self, let known, self.generation == current, self.status == .connecting else { return }
                self.central.cancelPeripheralConnection(known); self.peripheral = nil; self.status = .ready
            }
            return
        }
        central.stopScan()
        status = .scanning
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.generation == current, self.status == .scanning else { return }
            self.central.stopScan()
            self.status = .ready
        }
    }

    func send(_ command: VehicleCommand, reportsEvent: Bool = true) async throws {
        guard !signalInProgress else { throw ZontesError.message(String(localized: "กำลังส่งสัญญาณและล็อกกลับ กรุณารอให้เสร็จก่อน")) }
        try await sendCommand(command, reportsEvent: reportsEvent)
    }

    private func sendCommand(_ command: VehicleCommand, reportsEvent: Bool) async throws {
        guard status.isPositive, writer != nil else { throw ZontesError.message(String(localized: "กรุณาเชื่อมต่อ Bluetooth กับรถก่อน")) }
        guard continuation == nil, commandInProgress == nil, !isCheckingPassword else { throw ZontesError.message(String(localized: "กำลังส่งคำสั่งอื่นอยู่")) }
        let code: String
        switch command {
        case .lock: code = "1"
        case .unlock: code = "2"
        case .fuelLid: code = "5"
        case .seat: code = "6"
        case .find: throw ZontesError.message(String(localized: "ค้นหารถใช้การเชื่อมต่อระบบรถ"))
        }
        guard pke.count >= 6 else { throw ZontesError.invalidVehicleKey }
        commandInProgress = command
        defer { commandInProgress = nil }
        let commandVehicle = pke
        let commandGeneration = generation
        let first = BluetoothPasswordStore.load(pke: pke) ?? LegacyBluetoothProtocol.password
        do {
            try await exchange(code, password: first)
        } catch let error as ZontesError where error == .commandRejected {
            // A wrong Bluetooth password gets every action refused. Find this vehicle's among the
            // known ones with the version query, which moves nothing, then send the action again.
            guard pke == commandVehicle, generation == commandGeneration else { throw ZontesError.commandConnectionClosed }
            guard let found = try await findPassword() else {
                needsPassword = true
                throw ZontesError.bluetoothPasswordRejected
            }
            // The password was right: the vehicle refused the action itself.
            if found == first { throw error }
            try await exchange(code, password: found)
        }
        guard pke == commandVehicle, generation == commandGeneration else {
            throw ZontesError.commandConnectionClosed
        }
        if command == .lock {
            isLocked = true
            requiresRelock = false
        }
        if command == .unlock { isLocked = false }
        guard reportsEvent else { return }
        if command == .lock { onEvent?(.locked) }
        if command == .unlock { onEvent?(.unlocked) }
    }

    /// Tries the known passwords with the version query; keeps and returns the one the vehicle takes.
    private func findPassword() async throws -> String? {
        let saved = BluetoothPasswordStore.load(pke: pke)
        let candidates = LegacyBluetoothProtocol.passwordCandidates(pke: pke, saved: saved)
        for candidate in candidates {
            do {
                try await exchange(LegacyBluetoothProtocol.versionQuery, password: candidate)
            } catch let error as ZontesError where error == .commandRejected {
                continue
            }
            let label = candidate == saved ? "saved"
                : candidate == LegacyBluetoothProtocol.factoryPassword(pke: pke) ? "factory"
                : LegacyBluetoothProtocol.commonPasswords.contains(candidate) || candidate == LegacyBluetoothProtocol.password ? candidate
                : "other"
            EventLog.record("BLE", "The vehicle takes the \(label) Bluetooth password.")
            try? BluetoothPasswordStore.save(candidate, pke: pke)
            needsPassword = false
            return candidate
        }
        EventLog.record("BLE", "The vehicle refuses all \(candidates.count) known Bluetooth passwords (signed with MCU \(Self.fingerprint(mcu))); asking the rider.")
        return nil
    }

    /// Checks the password the rider typed with the version query and keeps it if it is right.
    func verifyPassword(_ typed: String) async throws {
        let candidate = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LegacyBluetoothProtocol.isValidPassword(candidate) else {
            throw ZontesError.message(String(localized: "รหัส Bluetooth ต้องมี 6 ตัว"))
        }
        guard status.isPositive, writer != nil else { throw ZontesError.message(String(localized: "กรุณาเชื่อมต่อ Bluetooth กับรถก่อน")) }
        guard continuation == nil, commandInProgress == nil, !isCheckingPassword else { throw ZontesError.message(String(localized: "กำลังส่งคำสั่งอื่นอยู่")) }
        isCheckingPassword = true
        defer { isCheckingPassword = false }
        let target = pke
        do {
            try await exchange(LegacyBluetoothProtocol.versionQuery, password: candidate)
        } catch let error as ZontesError where error == .commandRejected {
            EventLog.record("BLE", "The typed Bluetooth password was refused.")
            throw ZontesError.bluetoothPasswordRejected
        }
        guard pke == target else { throw ZontesError.commandConnectionClosed }
        try BluetoothPasswordStore.save(candidate, pke: target)
        needsPassword = false
        EventLog.record("BLE", "The typed Bluetooth password works; kept for this vehicle.")
    }

    /// One signed action: ask for a challenge, sign with `password`, wait for the vehicle's answer.
    private func exchange(_ code: String, password: String) async throws {
        guard status.isPositive, writer != nil else { throw ZontesError.commandConnectionClosed }
        guard continuation == nil else { throw ZontesError.message(String(localized: "กำลังส่งคำสั่งอื่นอยู่")) }
        action = code
        self.password = password
        // A battery reading already asked for a challenge; its reply serves this action.
        let challengeRequested = phase == 3
        phase = 1
        newerChallenge = nil
        retriedWithNewerChallenge = false
        notificationCount = 0
        ignoredFrameCount = 0
        operationID += 1
        let operation = operationID
        let commandVehicle = pke
        let commandGeneration = generation
        try await withCheckedThrowingContinuation { (pending: CheckedContinuation<Void, Error>) in
            continuation = pending
            if !challengeRequested { enqueue(Data("*BT,\(pke),10,008#".utf8)) }
            let current = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.generation == current, self.operationID == operation, self.continuation != nil else { return }
                let text: String
                if self.phase == 2 {
                    text = String(localized: "ส่งคำสั่งแล้ว แต่ยังไม่ได้รับการยืนยัน กรุณาตรวจสอบรถก่อนลองอีกครั้ง")
                } else if self.notificationCount == 0 {
                    text = String(localized: "เชื่อมต่อ Bluetooth แล้ว แต่ไม่มีข้อมูลตอบกลับจากรถ กรุณาปิดแอป Zontes Smart แล้วเชื่อมต่อใหม่")
                } else {
                    text = String(localized: "ได้รับข้อมูล Bluetooth แต่ยังยืนยันตัวรถไม่ได้ (ข้อมูลที่ไม่ตรง \(String(describing: self.ignoredFrameCount)) รายการ) กรุณาติดต่อผู้พัฒนา")
                }
                self.finish(ZontesError.message(text))
            }
        }
        guard pke == commandVehicle, generation == commandGeneration else {
            throw ZontesError.commandConnectionClosed
        }
    }

    /// Makes the vehicle beep and flash. It only does so when its lock state changes, so a
    /// locked (or unknown) vehicle is unlocked and locked again. Failed locking needs recovery. Not a
    /// parking event: the phone may be tens of metres away.
    func signal() async throws {
        guard !signalInProgress else { throw ZontesError.message(String(localized: "กำลังส่งสัญญาณอยู่")) }
        guard commandInProgress == nil else { throw ZontesError.message(String(localized: "กำลังส่งคำสั่งอื่นอยู่")) }
        signalInProgress = true
        defer { signalInProgress = false }
        // Set before sending: an unlock may reach the bike even if its acknowledgement is lost.
        requiresRelock = true
        let originalVehicle = pke
        do {
            try await VehicleSignalSequence.run(locked: isLocked, send: { command in
                guard self.pke == originalVehicle else {
                    throw ZontesError.message(String(localized: "รถที่เชื่อมต่อเปลี่ยนไป กรุณาตรวจการล็อกของรถคันเดิม"))
                }
                try await self.sendCommand(command, reportsEvent: false)
            })
        } catch {
            if requiresRelock {
                EventLog.record("BLE", "Signal: could not confirm vehicle relock.")
            }
            throw error
        }
    }

    /// Reads RSSI twice a second while the find screen is open, and keeps scanning so the
    /// connection comes back as soon as the vehicle is in range.
    func startProximity() {
        guard proximityTimer == nil else { return }
        smoothedRSSI = nil
        signalStrength = nil
        proximityTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.proximityTick() }
        }
        proximityTick()
    }

    func stopProximity() {
        proximityTimer?.invalidate()
        proximityTimer = nil
        smoothedRSSI = nil
        signalStrength = nil
    }

    private func proximityTick() {
        if status.isPositive, let peripheral {
            peripheral.readRSSI()
        } else if status == .ready {
            refresh()
        }
    }

    private func record(rssi: Int) {
        guard proximityTimer != nil, rssi < 0, rssi > -127 else { return }
        let next = smoothedRSSI.map { $0 * 0.7 + Double(rssi) * 0.3 } ?? Double(rssi)
        smoothedRSSI = next
        signalStrength = Int(next.rounded())
    }

    /// Asks for a challenge only to read the battery voltage its reply carries.
    func readBattery() {
        guard status.isPositive, writer != nil, phase == 0, continuation == nil, pke.count >= 6 else { return }
        phase = 3
        readingID += 1
        let reading = readingID
        enqueue(Data("*BT,\(pke),10,008#".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.phase == 3, self.readingID == reading else { return }
            self.phase = 0
        }
    }

    private func update(_ state: CBManagerState) {
        switch state {
        case .poweredOn: refresh()
        case .poweredOff, .resetting: disconnect(); status = .poweredOff
        case .unauthorized: disconnect(); status = .unauthorized
        default: disconnect(); status = .unavailable
        }
    }

    private func disconnect() {
        generation += 1
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil; writer = nil; chunks.removeAll(); writePending = false; frameBuffer = ""
        isLocked = nil; batteryVoltage = nil; smoothedRSSI = nil; signalStrength = nil
        if phase == 3 { phase = 0 }
        finish(ZontesError.commandConnectionClosed)
    }

    private func finish(_ error: Error? = nil) {
        guard let pending = continuation else { return }
        continuation = nil; phase = 0
        if let error { chunks.removeAll(); pending.resume(throwing: error) } else { pending.resume() }
    }

    /// Frame text for the app log: PKE code masked, signature dropped.
    private func logFrame(_ direction: String, _ frame: String) {
        var fields = frame.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        if fields.count > 1, fields[1] == pke { fields[1] = "<PKE>" }
        if fields.first == "*BT", fields.count == 6 { fields[5] = "<sig>#" }
        EventLog.record("BLE", "\(direction) \(fields.joined(separator: ","))")
    }

    private func enqueue(_ data: Data) {
        logFrame("TX", String(decoding: data, as: UTF8.self))
        guard let peripheral, let writer else { finish(ZontesError.commandConnectionClosed); return }
        writeType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
        let length = peripheral.maximumWriteValueLength(for: writeType)
        guard length > 0 else { finish(ZontesError.commandConnectionClosed); return }
        chunks.append(contentsOf: stride(from: 0, to: data.count, by: length).map { data.subdata(in: $0..<min($0 + length, data.count)) })
        writeNext()
    }

    private func writeNext() {
        guard let peripheral, let writer else { finish(ZontesError.commandConnectionClosed); return }
        guard !writePending else { return }
        while !chunks.isEmpty {
            if writeType == .withoutResponse && !peripheral.canSendWriteWithoutResponse { return }
            peripheral.writeValue(chunks.removeFirst(), for: writer, type: writeType)
            if writeType == .withResponse { writePending = true; return }
        }
    }

    private func receive(_ data: Data) {
        if continuation != nil { notificationCount += 1 }
        frameBuffer += String(decoding: data, as: UTF8.self)
        if frameBuffer.count > 4096 { frameBuffer = ""; finish(ZontesError.invalidResponse); return }
        while let end = frameBuffer.firstIndex(of: "#") {
            let raw = String(frameBuffer[...end]); frameBuffer.removeSubrange(...end)
            guard let start = raw.lastIndex(of: "*") else { continue }
            logFrame("RX", String(raw[start...]))
            let fields = raw[start...].dropLast().split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if let reading = LegacyBluetoothProtocol.reading(fields: fields, pke: pke) {
                if let locked = reading.locked { isLocked = locked }
                if let voltage = reading.voltage {
                    batteryVoltage = voltage
                    VehicleAlerts.batteryReading(voltage, pke: pke)
                }
            }
            if phase == 3 {
                if fields.count > 3, fields[3] == "008" { phase = 0 }
                continue
            }
            guard phase == 1 || phase == 2 else { continue }
            if phase == 2, case let .challenge(value) = LegacyBluetoothProtocol.response(fields: fields, pke: pke, action: action, awaitingChallenge: true) {
                // A late reply to an earlier challenge request: the vehicle now expects this one.
                newerChallenge = value
                continue
            }
            switch LegacyBluetoothProtocol.response(fields: fields, pke: pke, action: action, awaitingChallenge: phase == 1) {
            case let .challenge(value):
                do {
                    let packet = try LegacyBluetoothProtocol.packet(action: action, pke: pke, mcu: mcu, challenge: value, password: password)
                    phase = 2
                    enqueue(packet)
                } catch { finish(error) }
            case .acknowledged: finish()
            case .rejected:
                // Refused because a newer challenge replaced the signed one: sign once more.
                if let challenge = newerChallenge, !retriedWithNewerChallenge,
                   let packet = try? LegacyBluetoothProtocol.packet(action: action, pke: pke, mcu: mcu, challenge: challenge, password: password) {
                    retriedWithNewerChallenge = true
                    newerChallenge = nil
                    EventLog.record("BLE", "Refused after a newer challenge; signing again with it.")
                    enqueue(packet)
                } else {
                    finish(ZontesError.commandRejected)
                }
            case .ignored: ignoredFrameCount += 1
            }
        }
    }
}

extension VehicleBluetoothMonitor: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) { Task { @MainActor [weak self] in self?.update(central.state) } }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data ?? Data()
        let serviceData = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]).values.reduce(into: Data()) { $0.append($1) }
        let advertisedRSSI = rssi.intValue
        Task { @MainActor [weak self] in
            guard let self, self.status == .scanning else { return }
            let target = self.pke.uppercased()
            let bytes = manufacturer + serviceData
            let raw = bytes.map { String(format: "%02X", $0) }.joined()
            let ascii = String(decoding: bytes, as: UTF8.self).uppercased()
            let targetHex = Data(target.utf8).map { String(format: "%02X", $0) }.joined()
            let simpleName = name.uppercased().filter { $0.isLetter || $0.isNumber }
            guard target.count >= 6, raw.contains(target) || raw.contains(targetHex) || ascii.contains(target) || simpleName == "PKE" + target.suffix(4) else { return }
            self.record(rssi: advertisedRSSI)
            self.central.stopScan(); self.status = .connecting; self.peripheral = peripheral
            peripheral.delegate = self
            self.central.connect(peripheral)
            let current = self.generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak peripheral] in
                guard let self, let peripheral, self.generation == current, self.status == .connecting else { return }
                self.central.cancelPeripheralConnection(peripheral); self.peripheral = nil; self.status = .ready
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in guard let self, self.peripheral === peripheral else { return }; peripheral.discoverServices([self.serviceID]) }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in guard let self, self.peripheral === peripheral else { return }; self.disconnect(); self.status = .ready }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            let wasConnected = self.status.isPositive
            // Unlocked, or a signal that may have left it unlocked, as the rider walks away.
            let leftUnlocked = self.isLocked == false || self.requiresRelock
            let vehicle = self.pke
            self.disconnect(); self.status = .ready
            if wasConnected {
                if leftUnlocked { VehicleAlerts.vehicleLeftUnlocked(pke: vehicle) }
                self.onEvent?(.disconnected); self.onLinkChange?(false)
            }
        }
    }
}

extension VehicleBluetoothMonitor: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == self.serviceID }) else { self.disconnect(); self.status = .ready; return }
            peripheral.discoverCharacteristics([self.writeID, self.notifyID], for: service)
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            guard error == nil, let write = service.characteristics?.first(where: { $0.uuid == self.writeID }),
                  !write.properties.intersection([.write, .writeWithoutResponse]).isEmpty,
                  let notify = service.characteristics?.first(where: { $0.uuid == self.notifyID }),
                  !notify.properties.intersection([.notify, .indicate]).isEmpty else { self.disconnect(); self.status = .ready; return }
            self.writer = write; peripheral.setNotifyValue(true, for: notify)
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral, characteristic.uuid == self.notifyID else { return }
            guard error == nil, characteristic.isNotifying, self.writer != nil else { self.disconnect(); self.status = .ready; return }
            self.status = .connected(peripheral.name ?? "ZONTES")
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.peripheralKey(self.pke))
            VehicleAlerts.vehicleReconnected(pke: self.pke)
            self.onEvent?(.connected)
            self.onLinkChange?(true)
            self.enqueue(Data("*BT,\(self.pke),10,001,7#".utf8))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.readBattery() }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral, characteristic.uuid == self.notifyID else { return }
            if let error { self.finish(error); return }
            if let data = characteristic.value { self.receive(data) }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral, characteristic.uuid == self.writeID else { return }
            self.writePending = false
            if let error { self.finish(error); self.disconnect(); self.status = .ready; return }; self.writeNext()
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let value = RSSI.intValue
        let failed = error != nil
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral, !failed else { return }
            self.record(rssi: value)
        }
    }
    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in guard let self, self.peripheral === peripheral else { return }; self.writeNext() }
    }
}
