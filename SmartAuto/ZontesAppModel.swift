import Combine
import Foundation

@MainActor
final class ZontesAppModel: ObservableObject {
    @Published private(set) var session: ZontesSession?
    @Published private(set) var vehicle: VehicleSnapshot? {
        didSet {
            guard oldValue?.carCode != vehicle?.carCode else { return }
            BikeDataStore.shared.selectVehicle(vehicle?.carCode)
            selectedStyle = vehicle.flatMap { VehicleStyleStore.load(pke: $0.carCode) }
        }
    }
    /// Model and colour the owner picked, matching the artwork in the official app.
    @Published private(set) var selectedStyle: MotorStyle?
    @Published private(set) var motorCatalog: [MotorCategory] = []
    @Published private(set) var isBusy = false
    @Published private(set) var hasNoVehicle = false
    @Published private(set) var busyText = ""
    @Published private(set) var commandInProgress: VehicleCommand?
    @Published var message: String?
    private let vehicleLoader: (ZontesSession) async throws -> VehicleSnapshot
    private let sessionClearer: () -> Void
    private var refreshTask: Task<VehicleSnapshot, Error>?
    private var refreshID = UUID()
    private var catalogTask: Task<[MotorCategory], Error>?

    init(session: ZontesSession? = ZontesSessionStore.load(),
         automaticallyRefresh: Bool = true,
         sessionClearer: @escaping () -> Void = { ZontesSessionStore.clear() },
         vehicleLoader: @escaping (ZontesSession) async throws -> VehicleSnapshot = { try await ZontesAPI.shared.vehicle(session: $0) }) {
        self.session = session
        self.vehicleLoader = vehicleLoader
        self.sessionClearer = sessionClearer
        BikeDataStore.shared.selectVehicle(session?.carCode)
        if let session, session.isBluetoothOnly {
            vehicle = .bluetoothOnly(session)
            selectedStyle = VehicleStyleStore.load(pke: session.carCode)
        } else if session != nil && automaticallyRefresh {
            isBusy = true
            Task { await refresh() }
        }
    }

    func login(account: String, password: String) async {
        guard !account.isEmpty, !password.isEmpty else {
            message = String(localized: "กรุณากรอกอีเมลและรหัสผ่าน")
            return
        }
        isBusy = true
        busyText = String(localized: "กำลังเข้าสู่ระบบ…")
        defer {
            isBusy = false
            busyText = ""
        }
        do {
            let newSession = try await ZontesAPI.shared.login(account: account, password: password)
            try ZontesSessionStore.save(newSession)
            session = newSession
            BikeDataStore.shared.selectVehicle(newSession.carCode)
            busyText = String(localized: "กำลังโหลดข้อมูลรถ…")
            await refresh()
        } catch {
            message = error.localizedDescription
        }
    }

    /// Binds a vehicle from its pairing QR code, without a ZONTES account.
    func pair(with code: VehiclePairingCode) {
        let newSession = code.session
        do {
            try ZontesSessionStore.save(newSession)
            // A share code carries the password the owner's phone signs with; use it from the start.
            if let password = code.bluetoothPassword {
                try? BluetoothPasswordStore.save(password, pke: code.pkeCode)
            }
            Analytics.signal("vehicle.paired")
        } catch {
            message = error.localizedDescription
            return
        }
        refreshID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        hasNoVehicle = false
        session = newSession
        vehicle = .bluetoothOnly(newSession)
    }

    func refresh() async {
        await refreshVehicle(reportErrors: true)
    }

    private func refreshVehicle(reportErrors: Bool) async {
        guard let session, refreshTask == nil else { return }
        // Paired by QR code: nothing to fetch, the vehicle talks over Bluetooth.
        guard !session.isBluetoothOnly else { return }
        let id = UUID()
        refreshID = id
        let loader = vehicleLoader
        let task = Task { try await loader(session) }
        refreshTask = task
        if reportErrors {
            isBusy = true
            busyText = String(localized: "กำลังโหลดข้อมูลรถ…")
        }
        defer {
            if refreshID == id {
                refreshTask = nil
                isBusy = false
                busyText = ""
            }
        }
        do {
            let fresh = try await task.value
            guard refreshID == id, self.session == session else { return }
            hasNoVehicle = false
            vehicle = fresh
        } catch {
            guard refreshID == id, self.session == session else { return }
            if let failure = error as? ZontesError {
                if failure == .authenticationRequired {
                    logout()
                    message = failure.localizedDescription
                    return
                }
                if failure == .missingVehicle {
                    vehicle = nil
                    BikeDataStore.shared.selectVehicle(nil)
                    hasNoVehicle = true
                    return
                }
            }
            if reportErrors && !(error is CancellationError) { message = error.localizedDescription }
        }
    }

    /// Fresh fuel, range and tyres for the dash, without the busy indicator or error messages.
    func refreshQuietly() async {
        await refreshVehicle(reportErrors: false)
    }

    func send(_ command: VehicleCommand) async {
        guard let session, let vehicle else {
            message = ZontesError.missingVehicle.localizedDescription
            return
        }
        commandInProgress = command
        defer { commandInProgress = nil }
        do {
            try await VehicleCommandClient.shared.send(command, session: session, vehicle: vehicle)
            Analytics.signal("vehicle.command", ["command": command.rawValue, "result": "ok"])
            message = String(localized: "รถตอบรับคำสั่ง “\(String(describing: command.title))” แล้ว")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await refresh()
        } catch {
            Analytics.signal("vehicle.command", ["command": command.rawValue, "result": "failed"])
            message = error.localizedDescription
        }
    }

    var vehicleImageURL: URL? {
        if let selectedStyle { return selectedStyle.imageURL }
        if let style = vehicleStyle, ThaiMotorCatalog.localImage(for: style.imageURL) != nil { return style.imageURL }
        return vehicle?.imageURL
    }

    /// The picked style, or the catalog entry whose artwork the account uses.
    var vehicleStyle: MotorStyle? {
        if let selectedStyle { return selectedStyle }
        guard let file = vehicle?.imageURL?.lastPathComponent else { return nil }
        let catalog = motorCatalog.isEmpty ? ThaiMotorCatalog.bundledCategories() : motorCatalog
        return catalog.lazy.flatMap(\.styles).first { $0.artworkFile == file }
    }

    var modelName: String {
        if let category = vehicleStyle?.category, !category.isEmpty { return "ZONTES \(category)" }
        if let name = vehicle?.name, !name.isEmpty { return name }
        return "ZONTES"
    }

    /// The owner's name for the vehicle, otherwise its model.
    var vehicleTitle: String {
        if let remark = vehicle?.remarkName, !remark.isEmpty { return remark }
        return modelName
    }

    /// Model and colour under the title, without repeating it.
    var vehicleSubtitle: String? {
        let candidate = vehicleStyle?.name ?? (vehicle?.remarkName.isEmpty == false ? modelName : nil)
        guard let detail = candidate, !detail.isEmpty, detail.uppercased() != vehicleTitle.uppercased() else { return nil }
        return detail
    }

    func loadMotorCatalog() async throws {
        guard motorCatalog.isEmpty else { return }
        if let catalogTask {
            motorCatalog = try await catalogTask.value
            return
        }
        let task = Task { try await ZontesAPI.shared.motorCatalog() }
        catalogTask = task
        defer { catalogTask = nil }
        motorCatalog = try await task.value
        refreshSelectedStyle()
    }

    /// A style saved earlier points at the catalog's own, slower pictures; use the same colour
    /// from the list just loaded.
    private func refreshSelectedStyle() {
        guard let saved = selectedStyle,
              let current = motorCatalog.flatMap({ $0.styles }).first(where: { $0.itemCode == saved.itemCode }),
              current != saved
        else { return }
        selectStyle(current)
    }

    /// nil goes back to the account's artwork.
    func selectStyle(_ style: MotorStyle?) {
        guard let pke = vehicle?.carCode, !pke.isEmpty else { return }
        VehicleStyleStore.save(style, pke: pke)
        selectedStyle = style
    }

    func logout() {
        refreshID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        isBusy = false
        busyText = ""
        sessionClearer()
        session = nil
        vehicle = nil
        BikeDataStore.shared.selectVehicle(nil)
        hasNoVehicle = false
        message = nil
    }
}
