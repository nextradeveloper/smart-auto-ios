import SwiftUI
import UniformTypeIdentifiers

enum AppDataFiles {
    static func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    /// Map tiles left by builds that drew their own dash map.
    static func clearMapCache() throws {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try removeIfPresent(caches.appendingPathComponent("DashTiles", isDirectory: true))
        try removeIfPresent(caches.appendingPathComponent("DashMaps", isDirectory: true))
    }

    /// Places searched for by builds that navigated on the dash.
    static func clearOldRecentPlaces() {
        UserDefaults.standard.removeObject(forKey: "dash.recentDestinations")
    }
}

struct HistoryExport: Codable {
    struct Trip: Codable {
        let summary: TripSummary
        let points: [TripPoint]
    }

    let version: Int
    let exportedAt: Date
    let trips: [Trip]
    let fuel: [FuelFill]

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

private struct HistoryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private enum DataRemoval: String, Identifiable {
    case cache, parking, trips, fuel, log, history
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cache: return String(localized: "ล้างแคชรูป")
        case .parking: return String(localized: "ลบจุดจอดที่บันทึกไว้")
        case .trips: return String(localized: "ลบทริปทั้งหมด")
        case .fuel: return String(localized: "ลบการเติมน้ำมันทั้งหมด")
        case .log: return String(localized: "ล้างบันทึกการทำงาน")
        case .history: return String(localized: "ลบประวัติทั้งหมด")
        }
    }

    var detail: String {
        switch self {
        case .cache: return String(localized: "ล้างภาพรถและรูปที่แอปเก็บไว้ชั่วคราว ประวัติและบัญชียังคงอยู่")
        case .parking: return String(localized: "ลบจุดจอดของรถทุกคันที่แอปเคยบันทึกในเครื่อง จุดจอดใหม่ยังบันทึกได้เมื่อมีการล็อกหรือออกห่างจากรถ")
        case .trips: return String(localized: "ลบประวัติทริป พิกัด และข้อมูลถนนของทุกบัญชีในเครื่อง กู้คืนจากแอปไม่ได้")
        case .fuel: return String(localized: "ลบรายการเติมน้ำมันและข้อมูลคำนวณอัตราสิ้นเปลืองของทุกบัญชีในเครื่อง กู้คืนจากแอปไม่ได้")
        case .log: return String(localized: "ล้าง log ที่แอปเก็บในเครื่อง บันทึกใหม่จะเกิดขึ้นตามการใช้งาน และไม่ลบสำเนาที่คุณเคยแชร์")
        case .history: return String(localized: "ลบทริป การเติมน้ำมัน จุดจอด และ log ของทุกบัญชีในเครื่อง กู้คืนจากแอปไม่ได้ บัญชี การตั้งค่า และแคชยังคงอยู่")
        }
    }
}

struct DataManagementView: View {
    @ObservedObject var ride: RideSession
    @ObservedObject var parking: ParkingSpotTracker
    @ObservedObject private var trips: TripRecorder
    @ObservedObject private var fuel = FuelLog.shared
    @State private var pendingRemoval: DataRemoval?
    @State private var isWorking = false
    @State private var status: String?
    @State private var error: String?
    @State private var exportDocument: HistoryDocument?
    @State private var showsExporter = false

    init(ride: RideSession, parking: ParkingSpotTracker) {
        self.ride = ride
        self.parking = parking
        trips = ride.trips
    }

    private var historyInUse: Bool { ride.isRiding && RideSettings.recordTrips || trips.current != nil }

    var body: some View {
        List {
            if isWorking || status != nil {
                Section {
                    if isWorking {
                        HStack(spacing: 10) { ProgressView(); Text("กำลังจัดการข้อมูล…") }
                    } else if let status { Text(status).font(.subheadline) }
                }
            }

            Section {
                AppReadingRow(title: String(localized: "ทริปที่บันทึก"), value: "\(trips.trips.count)")
                AppReadingRow(title: String(localized: "การเติมน้ำมัน"), value: "\(fuel.fills.count)")
                Button {
                    exportHistory()
                } label: {
                    Label("ส่งออกทริปและการเติมน้ำมัน", systemImage: "square.and.arrow.up")
                }
                    .disabled(isWorking || (trips.trips.isEmpty && fuel.fills.isEmpty))
            } footer: {
                Text("ส่งออกประวัติที่บันทึกแล้วเป็นไฟล์ JSON ซึ่งมีพิกัดและเวลาเดินทาง ไม่รวมรหัสผ่านหรือเซสชัน การนำเข้าข้อมูลยังไม่รองรับ")
            }

            Section {
                removalButton(.cache)
            } header: { Text("พื้นที่จัดเก็บ") } footer: {
                Text("แคชจะถูกสร้างใหม่เมื่อเปิดภาพรถ")
            }

            Section {
                removalButton(.parking)
                removalButton(.trips, disabled: historyInUse)
                removalButton(.fuel)
                removalButton(.log)
            } header: { Text("ประวัติในเครื่อง") } footer: {
                Text("ข้อมูลส่วนนี้ใช้ร่วมกันในแอปและอาจมาจากหลายบัญชี ลบทริปได้เมื่อไม่ได้บันทึกอยู่")
            }

            Section {
                removalButton(.history, disabled: historyInUse)
            } footer: {
                Text("การลบประวัติไม่ใช่การลบบัญชี ZONTES และไม่ลบไฟล์ที่คุณส่งออกไว้")
            }
        }
        .appListStyle()
        .navigationTitle("จัดการข้อมูล")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(pendingRemoval?.title ?? String(localized: "ลบข้อมูล"), isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible) {
            if let removal = pendingRemoval {
                Button(removal.title, role: .destructive) { remove(removal) }
            }
            Button("ยกเลิก", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text(pendingRemoval?.detail ?? "")
        }
        .alert("ดำเนินการไม่สำเร็จ", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("ตกลง", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .fileExporter(isPresented: $showsExporter, document: exportDocument,
                      contentType: .json, defaultFilename: "SmartAuto-history") { result in
            switch result {
            case .success: status = String(localized: "ส่งออกประวัติแล้ว")
            case let .failure(failure):
                if (failure as NSError).code != NSUserCancelledError { error = failure.localizedDescription }
            }
            exportDocument = nil
        }
    }

    private func removalButton(_ removal: DataRemoval, disabled: Bool = false) -> some View {
        Button(removal.title, role: .destructive) { pendingRemoval = removal }
            .disabled(isWorking || disabled)
    }

    private func exportHistory() {
        guard !isWorking else { return }
        isWorking = true
        status = nil
        let summaries = trips.trips
        let fills = fuel.fills
        Task {
            defer { isWorking = false }
            do {
                let data = try await Task.detached(priority: .utility) {
                    let exportedTrips = try summaries.map {
                        HistoryExport.Trip(summary: $0, points: try TripStore.pointsForExport($0.id))
                    }
                    return try HistoryExport(version: 1, exportedAt: Date(), trips: exportedTrips, fuel: fills).data()
                }.value
                exportDocument = HistoryDocument(data: data)
                showsExporter = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func remove(_ removal: DataRemoval) {
        guard !isWorking else { return }
        // Recheck at confirmation: auto-connect may have started since the dialog opened.
        if (removal == .trips || removal == .history) && historyInUse {
            error = String(localized: "กำลังบันทึกทริปอยู่ ลบได้หลังออกจาก Wi-Fi รถ 3 นาที")
            return
        }
        isWorking = true
        status = nil
        Task {
            defer { isWorking = false }
            do {
                switch removal {
                case .cache:
                    await VehicleArtworkStore.shared.clearCache()
                    await DashcamImageStore.shared.clearCache()
                    try await Task.detached(priority: .utility) { try AppDataFiles.clearMapCache() }.value
                case .parking: parking.clearSavedSpots()
                case .trips: try trips.deleteAll()
                case .fuel: try fuel.deleteAll()
                case .log: try await EventLog.clearAndWait()
                case .history:
                    try trips.deleteAll()
                    try fuel.deleteAll()
                    parking.clearSavedSpots()
                    AppDataFiles.clearOldRecentPlaces()
                    try await EventLog.clearAndWait()
                }
                status = String(localized: "\(String(describing: removal.title))แล้ว")
            } catch {
                self.error = String(localized: "ดำเนินการไม่ครบ บางข้อมูลอาจถูกลบแล้ว: \(String(describing: error.localizedDescription))")
            }
        }
    }
}
