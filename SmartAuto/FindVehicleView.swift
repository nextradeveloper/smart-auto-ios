import CoreLocation
import MapKit
import SwiftUI
import UIKit

/// How close the vehicle is, from its Bluetooth signal. Rough: a body, a wall or another
/// vehicle in between weakens it.
enum ProximityLevel: Int, Equatable {
    case far = 1, medium, near, veryClose

    init(rssi: Int) {
        if rssi >= -62 {
            self = .veryClose
        } else if rssi >= -74 {
            self = .near
        } else if rssi >= -86 {
            self = .medium
        } else {
            self = .far
        }
    }

    var bars: Int { rawValue }

    var title: String {
        switch self {
        case .far: return String(localized: "ไกล")
        case .medium: return String(localized: "ปานกลาง")
        case .near: return String(localized: "ใกล้")
        case .veryClose: return String(localized: "ใกล้มาก")
        }
    }

    var distanceText: String {
        switch self {
        case .far: return String(localized: "มากกว่า 30 ม.")
        case .medium: return String(localized: "ประมาณ 20 ม.")
        case .near: return String(localized: "ประมาณ 10 ม.")
        case .veryClose: return String(localized: "น้อยกว่า 3 ม.")
        }
    }

    /// Seconds between vibrations; quicker as the vehicle gets closer.
    var pulseInterval: TimeInterval? {
        switch self {
        case .far: return nil
        case .medium: return 1.2
        case .near: return 0.7
        case .veryClose: return 0.35
        }
    }

    var intensity: CGFloat {
        switch self {
        case .far: return 0.3
        case .medium: return 0.5
        case .near: return 0.75
        case .veryClose: return 1
        }
    }
}

private struct BikePin: Identifiable {
    let id = 0
    let coordinate: CLLocationCoordinate2D
}

/// Find the vehicle without a 4G module: the parked spot on a map, the Bluetooth signal for
/// the last stretch, and a chirp from the vehicle.
struct FindVehicleView: View {
    @ObservedObject var bluetooth: VehicleBluetoothMonitor
    @ObservedObject var parking: ParkingSpotTracker
    let vehicleName: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 13.7563, longitude: 100.5018),
        span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
    )
    @State private var hasCentered = false
    @State private var vibrates = true
    @State private var isSignalling = false
    @State private var isRelocking = false
    @State private var confirmsSignal = false
    @State private var signalError: String?

    private var level: ProximityLevel? { bluetooth.signalStrength.map { ProximityLevel(rssi: $0) } }
    private var needsLockRecovery: Bool { bluetooth.requiresRelock || bluetooth.isLocked == false }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 0) {
                        map
                        spotCard
                    }
                    .background(AppTheme.surface)
                    .clipShape(AppTheme.panelShape)
                    signalCard
                    actions
                }
                .padding(16)
            }
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if needsLockRecovery && !bluetooth.signalInProgress { lockRecovery }
            }
            .navigationTitle("ค้นหารถ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .confirmationDialog("ให้รถส่งเสียงและกระพริบไฟ?", isPresented: $confirmsSignal, titleVisibility: .visible) {
            Button("ส่งเสียงและไฟ") { signal() }
            Button("ยกเลิก", role: .cancel) {}
        } message: {
            Text(bluetooth.isLocked == false
                 ? String(localized: "รถจะล็อกเพื่อส่งเสียงและไฟ ตรวจสอบว่าพร้อมล็อกรถก่อนดำเนินการ")
                 : String(localized: "แอปจะปลดล็อกแล้วล็อกกลับเพื่อส่งเสียงและไฟ อยู่ใกล้รถจนยืนยันการล็อกกลับได้"))
        }
        .onAppear { start() }
        .onDisappear { stop() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { start() } else { stop() }
        }
        .onChange(of: parking.spot) { _ in centerOnSpot() }
        .onChange(of: parking.currentLocation) { _ in centerOnUserIfNoSpot() }
        .task { await pulse() }
    }

    // MARK: - Sections

    private var map: some View {
        Map(coordinateRegion: $region, showsUserLocation: true, annotationItems: pins) { pin in
            MapAnnotation(coordinate: pin.coordinate) {
                Image(systemName: "motorcycle")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 36, height: 36)
                    .background(AppTheme.accent, in: Circle())
                    .overlay { Circle().stroke(.white, lineWidth: 2) }
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
            }
        }
        .frame(height: 280)
    }

    private var pins: [BikePin] {
        parking.spot.map { [BikePin(coordinate: $0.coordinate)] } ?? []
    }

    @ViewBuilder
    private var spotCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(vehicleName.uppercased())
                .font(.headline)
            if let spot = parking.spot {
                Text(String(localized: "จอดไว้เมื่อ \(String(describing: Self.timeText(spot.date))) · \(String(describing: spot.source.title))"))
                    .font(.subheadline)
                if let here = parking.currentLocation {
                    Text(String(localized: "ห่างจากคุณ \(String(describing: Self.distanceText(here.distance(from: spot.location))))"))
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                if spot.source == .walkAway {
                    Text("ตำแหน่งโดยประมาณ: บันทึกตอนสัญญาณหลุด รถอาจอยู่ห่างจากหมุด 20–50 ม. ใช้สัญญาณ Bluetooth ด้านล่างช่วยหาต่อ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("ยังไม่มีจุดจอด แอปจะจำให้เมื่อล็อกรถหรือเดินออกห่างจน Bluetooth หลุด")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            permissionNote
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    @ViewBuilder
    private var permissionNote: some View {
        switch parking.authorization {
        case .denied, .restricted:
            settingsNote(String(localized: "แอปยังไม่ได้รับสิทธิ์ตำแหน่ง จึงจำจุดจอดไม่ได้"))
        case .authorizedWhenInUse:
            settingsNote(String(localized: "เลือกตำแหน่งเป็น \"ตลอดเวลา\" เพื่อให้จำจุดจอดได้แม้ไม่ได้เปิดแอป"))
        default:
            EmptyView()
        }
    }

    private func settingsNote(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.orange)
            Button("เปิดการตั้งค่า") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .font(.caption.weight(.semibold))
        }
        .padding(.top, 4)
    }

    private var signalCard: some View {
        let layout = textSize >= .xLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: 12) {
            layout {
                Label("สัญญาณ Bluetooth ของรถ", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("สั่นเตือน", isOn: $vibrates)
                    .font(.subheadline)
                    .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
                    .tint(AppTheme.accent)
            }
            if let level {
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(1 ... 4, id: \.self) { bar in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(bar <= level.bars ? AppTheme.accent : Color.white.opacity(0.12))
                            .frame(width: 11, height: CGFloat(8 + bar * 8))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: level.bars)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(level.title)
                            .font(.title3.bold())
                        Text(level.distanceText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 12)
                }
            } else {
                Text(bluetoothHelp)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            switch bluetooth.status {
            case .unauthorized, .poweredOff:
                Button("เปิดตั้งค่าแอป") { openSettings() }
            case .ready:
                Button("ค้นหา Bluetooth อีกครั้ง") { bluetooth.refresh() }
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.surface, in: AppTheme.panelShape)
    }

    private var actions: some View {
        VStack(spacing: 10) {
            actionButton(
                title: String(localized: "ให้รถส่งเสียงและกระพริบไฟ"),
                systemImage: "speaker.wave.2.fill",
                isWorking: isSignalling || bluetooth.signalInProgress,
                isProminent: true
            ) { confirmsSignal = true }
            .disabled(!bluetooth.status.isPositive || isSignalling || bluetooth.signalInProgress || isRelocking || bluetooth.requiresRelock || bluetooth.commandInProgress != nil)

            Text(signalError ?? String(localized: "ใช้ได้เมื่ออยู่ในระยะ Bluetooth · รถจะปลดล็อกแล้วล็อกกลับทันทีเพื่อส่งเสียงและไฟ"))
                .font(.caption)
                .foregroundStyle(signalError == nil ? Color.secondary : Color.orange)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let spot = parking.spot {
                actionButton(title: String(localized: "นำทางไปที่รถ"), systemImage: "figure.walk") { navigate(to: spot) }
            }

            actionButton(title: String(localized: "บันทึกตำแหน่งนี้เป็นจุดจอด"), systemImage: "mappin.and.ellipse") {
                parking.saveCurrentLocation()
            }
            .disabled(parking.manualSaveState == .saving)
            manualSaveFeedback
        }
    }

    private var bluetoothHelp: String {
        switch bluetooth.status {
        case .poweredOff: return String(localized: "Bluetooth ปิดอยู่ เปิด Bluetooth ในตั้งค่า iOS ก่อนค้นหารถ")
        case .unauthorized: return String(localized: "ยังไม่ได้รับสิทธิ์ Bluetooth อนุญาตในตั้งค่าแอปก่อนค้นหารถ")
        case .unavailable: return String(localized: "Bluetooth ยังไม่พร้อมใช้งาน ลองตรวจ Bluetooth ในตั้งค่า iOS")
        case .scanning: return String(localized: "กำลังค้นหารถผ่าน Bluetooth อยู่ใกล้รถเพื่อเชื่อมต่อ")
        case .connecting: return String(localized: "พบรถแล้ว กำลังเชื่อมต่อ Bluetooth")
        case .ready: return String(localized: "ยังไม่พบรถ อยู่ใกล้รถแล้วค้นหาอีกครั้ง")
        case .connected: return String(localized: "กำลังวัดสัญญาณ…")
        }
    }

    private var lockRecovery: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(bluetooth.requiresRelock ? String(localized: "ยังยืนยันการล็อกกลับไม่ได้") : String(localized: "รถยังปลดล็อกอยู่"), systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            if let signalError {
                Text(signalError).font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
            if !bluetooth.status.isPositive {
                Text("อยู่ใกล้รถและเชื่อมต่อ Bluetooth เพื่อล็อกอีกครั้ง")
                    .font(.footnote)
            }
            actionButton(title: String(localized: "ล็อกรถอีกครั้ง"), systemImage: "lock.fill", isWorking: isRelocking, isProminent: true) {
                relock()
            }
            .disabled(!bluetooth.status.isPositive || isRelocking || bluetooth.signalInProgress || bluetooth.commandInProgress != nil)
        }
        .padding(16)
        .background(AppTheme.surface)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var manualSaveFeedback: some View {
        switch parking.manualSaveState {
        case .idle: EmptyView()
        case .saving:
            HStack(spacing: 8) {
                ProgressView()
                Text("กำลังหาตำแหน่งจอด…")
            }
            .font(.footnote)
        case .saved:
            Label("บันทึกจุดจอดแล้ว", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case let .failed(message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func actionButton(
        title: String,
        systemImage: String,
        isWorking: Bool = false,
        isProminent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isWorking {
                    ProgressView().tint(isProminent ? .black : .white)
                } else {
                    Image(systemName: systemImage)
                }
                Text(title)
            }
        }
        .buttonStyle(VehicleActionStyle(secondary: !isProminent))
    }

    // MARK: - Behaviour

    private func start() {
        bluetooth.startProximity()
        parking.startLive()
        centerOnSpot()
    }

    private func stop() {
        bluetooth.stopProximity()
        parking.stopLive()
    }

    private func centerOnSpot() {
        guard let spot = parking.spot else { return }
        region = MKCoordinateRegion(center: spot.coordinate, latitudinalMeters: 400, longitudinalMeters: 400)
        hasCentered = true
    }

    private func centerOnUserIfNoSpot() {
        guard parking.spot == nil, !hasCentered, let here = parking.currentLocation else { return }
        region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 600, longitudinalMeters: 600)
        hasCentered = true
    }

    private func signal() {
        isSignalling = true
        signalError = nil
        Task {
            defer { isSignalling = false }
            do {
                try await bluetooth.signal()
            } catch {
                signalError = error.localizedDescription
            }
        }
    }

    private func relock() {
        isRelocking = true
        signalError = nil
        Task {
            defer { isRelocking = false }
            do { try await bluetooth.send(.lock) }
            catch { signalError = error.localizedDescription }
        }
    }

    /// Google Maps when installed, otherwise Apple Maps, on foot.
    private func navigate(to spot: ParkedSpot) {
        let coordinate = spot.coordinate
        if let url = URL(string: "comgooglemaps://?daddr=\(coordinate.latitude),\(coordinate.longitude)&directionsmode=walking"),
           UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
            return
        }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = vehicleName
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }

    /// Vibrates quicker as the signal gets stronger.
    private func pulse() async {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        while !Task.isCancelled {
            guard vibrates, let level, let interval = level.pulseInterval else {
                try? await Task.sleep(nanoseconds: 500_000_000)
                continue
            }
            generator.impactOccurred(intensity: level.intensity)
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
    }

    private static func timeText(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return String(localized: "วันนี้ \(String(describing: time))") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "เมื่อวาน \(String(describing: time))") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private static func distanceText(_ meters: CLLocationDistance) -> String {
        if meters < 1000 { return String(localized: "\(String(describing: Int(meters.rounded()))) ม.") }
        return String(format: NSLocalizedString("%.1f กม.", comment: ""), meters / 1000)
    }
}
