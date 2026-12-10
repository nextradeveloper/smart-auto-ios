import CoreBluetooth
import SwiftUI

/// Read-only BLE diagnostic. It scans for every nearby peripheral, lets the rider pick one, then
/// subscribes to each of its notify/indicate characteristics and logs whatever arrives. Pressing a
/// handlebar key (MOD / SET, or the V2 OK pad) while connected shows whether the dash forwards keys
/// over BLE, and on which characteristic, so we can map them to CarPlay later.
///
/// It never sends an application command to the device: the only writes are the standard
/// subscription (CCCD) that `setNotifyValue` performs, and a one-time read of the readable
/// characteristics to capture model / software-revision strings. It uses its own central so the
/// lock/unlock link (`VehicleBluetoothMonitor`) is left untouched.
@MainActor
final class BLEKeySniffer: NSObject, ObservableObject {
    struct Device: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
        var services: [String]
        var candidate: Bool
    }
    struct LogLine: Identifiable, Equatable {
        let id = UUID()
        let time: Date
        let text: String
    }

    @Published private(set) var statusText = String(localized: "แตะเพื่อเริ่มค้นหา")
    @Published private(set) var scanning = false
    @Published private(set) var devices: [Device] = []
    @Published private(set) var connectedName: String?
    @Published private(set) var lines: [LogLine] = []
    /// A best-effort hint when a notification looks like a WRC key frame.
    @Published private(set) var lastKey: String?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    /// Discovered peripherals, held so CoreBluetooth keeps them and connect() has the real object.
    private var discovered: [UUID: CBPeripheral] = [:]
    private var notifyCharacteristics = 0

    /// Short service UUIDs the official app ties to a dash (HUD) or a WRC remote: a device that
    /// advertises one is worth inspecting, so it is shown first and marked.
    private static let candidateServices: Set<String> = [
        "FFF0", "FFE0", "FFE4", "FFE5", "FFE9", "FFB0", "6967", "474D", "474E", "B360",
    ]
    /// WRC press markers in the official app (MultifunctionKey.KEY_ACTION_SINGLE / LONG_PRESS).
    private static let singlePress: UInt8 = 0xA1 // -95
    private static let longPress: UInt8 = 0xA3  // -93

    func start() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: true])
        } else {
            beginScan()
        }
    }

    func stop() {
        central?.stopScan()
        scanning = false
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        connectedName = nil
        notifyCharacteristics = 0
        statusText = String(localized: "หยุดค้นหาแล้ว")
    }

    func clearLog() { lines.removeAll(); lastKey = nil }

    /// The whole log as text, for the copy button.
    var logText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return lines.map { "\(formatter.string(from: $0.time))  \($0.text)" }.joined(separator: "\n")
    }

    private func beginScan() {
        guard let central, central.state == .poweredOn else { return }
        devices.removeAll()
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanning = true
        statusText = String(localized: "กำลังค้นหาอุปกรณ์ BLE… แตะอุปกรณ์เพื่อส่อง")
    }

    func connect(_ device: Device) {
        guard let central else { return }
        central.stopScan()
        scanning = false
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        guard let found = discovered[device.id] ?? central.retrievePeripherals(withIdentifiers: [device.id]).first else {
            log("ต่อไม่ได้: หาอุปกรณ์ไม่พบ")
            return
        }
        peripheral = found
        found.delegate = self
        connectedName = device.name
        notifyCharacteristics = 0
        statusText = String(localized: "กำลังเชื่อม \(device.name)…")
        log("เชื่อมต่อ \(device.name) [\(device.id.uuidString.prefix(8))]")
        central.connect(found)
    }

    private func note(_ device: CBPeripheral, rssi: Int, advertisement: [String: Any]) {
        discovered[device.identifier] = device
        let advertisedName = advertisement[CBAdvertisementDataLocalNameKey] as? String
        let name = advertisedName ?? device.name ?? String(localized: "(ไม่มีชื่อ)")
        let uuids = (advertisement[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map { $0.uuidString.uppercased() }
        let candidate = uuids.contains { Self.candidateServices.contains($0) }
        let entry = Device(id: device.identifier, name: name, rssi: rssi, services: uuids, candidate: candidate)
        if let index = devices.firstIndex(where: { $0.id == entry.id }) {
            // Keep a name once learned; refresh signal and services.
            var merged = entry
            if entry.name.hasPrefix("("), !devices[index].name.hasPrefix("(") { merged.name = devices[index].name }
            devices[index] = merged
        } else {
            devices.append(entry)
        }
        devices.sort { ($0.candidate ? 0 : 1, -$0.rssi) < ($1.candidate ? 0 : 1, -$1.rssi) }
    }

    private func handle(_ data: Data, from characteristic: CBCharacteristic) {
        let hex = data.map { String(format: "%02x", $0) }.joined(separator: " ")
        let ascii = String(decoding: data, as: UTF8.self)
        let printable = ascii.unicodeScalars.allSatisfy { (32...126).contains($0.value) } && !ascii.isEmpty
        let uuid = characteristic.uuid.uuidString.uppercased()
        log("↓ \(uuid): \(hex)\(printable ? "  \"\(ascii)\"" : "")")
        if let hint = Self.keyHint(data) {
            lastKey = hint
            log("   ⤷ อาจเป็นปุ่ม: \(hint)")
        }
    }

    /// Best-effort read of a WRC-style key frame: an action marker (single/long) and the key
    /// bitmask the official app decodes (1 RightUp, 2 RightDown, 4 LeftUp, 8 LeftDown, 16 Center).
    static func keyHint(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard let index = bytes.firstIndex(where: { $0 == singlePress || $0 == longPress }) else { return nil }
        let press = bytes[index] == longPress ? String(localized: "กดค้าง") : String(localized: "กดสั้น")
        let keyName: (UInt8) -> String? = { mask in
            switch mask {
            case 1: return "RightUp"
            case 2: return "RightDown"
            case 4: return "LeftUp"
            case 8: return "LeftDown"
            case 16: return "Center"
            case 33: return "MiniLeft"
            case 36: return "MiniRight"
            default: return nil
            }
        }
        if index + 1 < bytes.count, let key = keyName(bytes[index + 1]) {
            return "\(key) · \(press)"
        }
        return String(localized: "action \(press) (ยังอ่าน bitmask ไม่ได้)")
    }

    private func log(_ text: String) {
        lines.append(LogLine(time: Date(), text: text))
        if lines.count > 400 { lines.removeFirst(lines.count - 400) }
        EventLog.record("BLEKEY", text)
    }
}

extension BLEKeySniffer: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch central.state {
            case .poweredOn: self.beginScan()
            case .poweredOff: self.statusText = String(localized: "Bluetooth ปิดอยู่")
            case .unauthorized: self.statusText = String(localized: "แอปไม่ได้รับสิทธิ์ Bluetooth")
            default: self.statusText = String(localized: "Bluetooth ไม่พร้อมใช้งาน")
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi: NSNumber) {
        let value = rssi.intValue
        Task { @MainActor [weak self] in self?.note(peripheral, rssi: value, advertisement: advertisementData) }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            self.statusText = String(localized: "ค้นหา service… แล้วกด MOD / SET ที่แฮนด์ได้เลย")
            self.log("เชื่อมแล้ว — ค้นหา service ทั้งหมด")
            peripheral.discoverServices(nil)
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let message = error?.localizedDescription ?? "unknown"
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            self.log("เชื่อมต่อไม่สำเร็จ: \(message)")
            self.connectedName = nil
            self.beginScan()
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            self.log("หลุดการเชื่อมต่อ\(message.map { ": \($0)" } ?? "")")
            self.connectedName = nil
            self.peripheral = nil
            self.notifyCharacteristics = 0
            self.beginScan()
        }
    }
}

extension BLEKeySniffer: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            if let error { self.log("ค้นหา service ไม่ได้: \(error.localizedDescription)"); return }
            for service in peripheral.services ?? [] {
                self.log("service \(service.uuid.uuidString.uppercased())")
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            if let error { self.log("characteristic ของ \(service.uuid.uuidString): \(error.localizedDescription)"); return }
            for characteristic in service.characteristics ?? [] {
                let properties = characteristic.properties
                var tags: [String] = []
                if properties.contains(.notify) { tags.append("notify") }
                if properties.contains(.indicate) { tags.append("indicate") }
                if properties.contains(.read) { tags.append("read") }
                if properties.contains(.write) { tags.append("write") }
                if properties.contains(.writeWithoutResponse) { tags.append("writeNR") }
                self.log("  char \(characteristic.uuid.uuidString.uppercased()) [\(tags.joined(separator: ","))]")
                if properties.contains(.notify) || properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: characteristic)
                    self.notifyCharacteristics += 1
                }
                // One read of static values (model, software revision) helps identify the dash.
                if properties.contains(.read) {
                    peripheral.readValue(for: characteristic)
                }
            }
            if self.notifyCharacteristics > 0 {
                self.statusText = String(localized: "พร้อมแล้ว · กด MOD / SET ที่แฮนด์ (\(self.notifyCharacteristics) ช่องกำลังฟัง)")
            }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let data = characteristic.value
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, self.peripheral === peripheral else { return }
            if let message { self.log("อ่าน \(characteristic.uuid.uuidString) ไม่ได้: \(message)"); return }
            guard let data, !data.isEmpty else { return }
            self.handle(data, from: characteristic)
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        let uuid = characteristic.uuid.uuidString
        Task { @MainActor [weak self] in self?.log("เปิด notify ของ \(uuid) ไม่ได้: \(error.localizedDescription)") }
    }
}

struct BLEKeySnifferView: View {
    @StateObject private var sniffer = BLEKeySniffer()
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let key = sniffer.lastKey { keyPanel(key) }
                deviceList
                logPanel
            }
            .padding()
        }
        .navigationTitle(String(localized: "ส่องปุ่ม BLE"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { sniffer.start() }
        .onDisappear { sniffer.stop() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(sniffer.connectedName.map { String(localized: "เชื่อมกับ \($0)") } ?? sniffer.statusText)
                .font(.headline)
            Text("อ่านอย่างเดียว ไม่ส่งคำสั่งใดๆ ลงหน้าปัด · เปิด CarPlay บนจอแล้วกด MOD / SET หรือปุ่ม OK ที่แฮนด์")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func keyPanel(_ key: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("ปุ่มล่าสุดที่จับได้")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(key)
                .font(.title3.bold())
                .foregroundStyle(AppTheme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(AppTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("อุปกรณ์ที่พบ")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if sniffer.scanning { ProgressView().controlSize(.small) }
            }
            if sniffer.devices.isEmpty {
                Text("ยังไม่พบอุปกรณ์…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(sniffer.devices) { device in
                Button { sniffer.connect(device) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: device.candidate ? "star.fill" : "dot.radiowaves.left.and.right")
                            .foregroundStyle(device.candidate ? AppTheme.accent : .secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.callout)
                            Text("\(device.services.isEmpty ? String(localized: "ไม่โฆษณา service") : device.services.joined(separator: " ")) · \(device.rssi) dBm")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if sniffer.connectedName == device.name {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                Divider()
            }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("บันทึกสด").font(.subheadline.weight(.semibold))
                Spacer()
                Button(copied ? String(localized: "คัดลอกแล้ว") : String(localized: "คัดลอก")) {
                    UIPasteboard.general.string = sniffer.logText
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .font(.caption)
                Button(String(localized: "ล้าง")) { sniffer.clearLog() }
                    .font(.caption)
            }
            if sniffer.lines.isEmpty {
                Text("ยังไม่มีข้อมูล")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sniffer.lines.suffix(80)) { line in
                    Text(line.text)
                        .font(.system(.caption2, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("บันทึกนี้เก็บลง log ของแอปด้วย (ดูได้ที่ \"ดู log\")")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
