import Foundation

/// Check the network before resolving the dash address for a user-initiated operation.
/// Never pick a nearby bike by prefix when joining, or fall back to a home router.
enum DashSetupWiFi {
    enum Action: String {
        case connected, waitForAddress, verifyGateway, joinSaved, chooseNetwork, otherBike
    }

    static func action(current: String?, saved: String?, hasAddress: Bool) -> Action {
        if let current, !current.isEmpty {
            if DashWiFi.matches(current, target: saved) {
                return hasAddress ? .connected : .waitForAddress
            }
            if DashWiFi.isDash(current) { return .otherBike }
        }
        // iOS may withhold the SSID. A manually joined dash may have a custom name.
        if hasAddress && (current == nil || current?.isEmpty == true || saved == nil) {
            return .verifyGateway
        }
        return saved == nil ? .chooseNetwork : .joinSaved
    }

    enum Failure: String, LocalizedError {
        case chooseNetwork, otherBike, noAddress, changedNetwork, notDash
        case joinDenied, invalidCredentials, joinTimedOut, networkNameUnavailable, savedCredentialsUnavailable

        var errorDescription: String? {
            switch self {
            case .joinDenied:
                String(localized: "ยังไม่ได้อนุญาตให้แอปต่อ Wi-Fi ของรถ กดอีกครั้งแล้วเลือก “เข้าร่วม”")
            case .invalidCredentials:
                String(localized: "ตรวจชื่อและรหัส Wi-Fi ของรถในหน้า CarPlay แล้วลองอีกครั้ง")
            case .joinTimedOut:
                String(localized: "ยังต่อ Wi-Fi ที่บันทึกไว้ไม่ได้ เลือก Wi-Fi ของรถในหน้าตั้งค่า iPhone แล้วลองอีกครั้ง")
            case .networkNameUnavailable:
                String(localized: "iPhone ยังยืนยันชื่อ Wi-Fi ไม่ได้ ลองเปิด CarPlay ให้ภาพขึ้นจอรถ แล้วกลับมาเก็บข้อมูลอีกครั้ง")
            case .savedCredentialsUnavailable:
                String(localized: "อ่านข้อมูล Wi-Fi ที่บันทึกไว้ไม่ได้ ปลดล็อก iPhone แล้วลองต่อจากหน้า CarPlay")
            case .chooseNetwork:
                String(localized: "ต่อ Wi-Fi ของรถในหน้า CarPlay หรือตั้งค่า Wi-Fi ของ iPhone แล้วลองอีกครั้ง")
            case .otherBike:
                String(localized: "Wi-Fi ที่ต่ออยู่ต่างจากรถที่บันทึกไว้ เลือก Wi-Fi ของรถคันนี้ในหน้า CarPlay ก่อน")
            case .noAddress:
                String(localized: "iPhone ยังไม่ได้รับที่อยู่ IP จากจอ ลองต่อ Wi-Fi ของรถอีกครั้ง")
            case .changedNetwork:
                String(localized: "เครือข่าย Wi-Fi เปลี่ยนระหว่างเชื่อมต่อ ตรวจว่าเลือก Wi-Fi ของรถคันนี้แล้วลองใหม่")
            case .notDash:
                String(localized: "ยืนยันจอรถไม่ได้ ตรวจ Wi-Fi ของรถและสิทธิ์เครือข่ายภายในของ Smart Auto")
            }
        }
    }

    @MainActor
    static func prepare(onPlan: (Action) -> Void) async throws -> String {
        let name = UserDefaults.standard.string(forKey: CarPlayDash.ssidKey)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        let saved: String? = name.isEmpty ? nil : name
        let current = await DashWiFi.currentSSID()
        try Task.checkCancellation()
        let plan = action(current: current, saved: saved, hasAddress: ReceiverConfiguration.wifiIPv4Address() != nil)
        onPlan(plan)
        EventLog.record("DASH_SETUP", "wifi=\(plan.rawValue)")
        switch plan {
        case .connected: break
        case .waitForAddress:
            for _ in 0..<60 {
                if ReceiverConfiguration.wifiIPv4Address() != nil { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            guard await DashWiFi.currentSSID() == current else { throw Failure.changedNetwork }
        case .verifyGateway:
            if !(await DashWiFi.gatewayIsDash(timeout: 8)) {
                guard let saved else { throw Failure.notDash }
                try await join(saved)
            }
        case .joinSaved:
            guard let saved else { throw Failure.chooseNetwork }
            try await join(saved)
        case .chooseNetwork: throw Failure.chooseNetwork
        case .otherBike: throw Failure.otherBike
        }
        try Task.checkCancellation()
        guard ReceiverConfiguration.wifiIPv4Address() != nil else { throw Failure.noAddress }
        let override = SharedStore.dashAddressOverride
        if !override.isEmpty { return override }
        guard let gateway = DashLocator.wifiGatewayGuess() else { throw Failure.noAddress }
        return gateway
    }

    private static func join(_ name: String) async throws {
        try Task.checkCancellation()
        let savedPassword: String?
        do { savedPassword = try WiFiCredentials.password(for: name) }
        catch { throw Failure.savedCredentialsUnavailable }
        guard let password = savedPassword, !password.isEmpty else {
            throw Failure.chooseNetwork
        }
        try await DashWiFi.join(ssid: name, password: password, forSetup: true)
    }
}
