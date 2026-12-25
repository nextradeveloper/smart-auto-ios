import Foundation
import SwiftUI
import UIKit

private let groupDefaults = UserDefaults(suiteName: AppConstants.appGroup)

struct ContentView: View {
    @StateObject private var model = ZontesAppModel()

    var body: some View {
        Group {
            if model.session == nil {
                LoginView()
            } else {
                MainShellView()
            }
        }
        .environmentObject(model)
        .preferredColorScheme(.dark)
        .tint(AppTheme.accent)
        .alert(
            "Smart Auto",
            isPresented: Binding(
                get: { model.message != nil },
                set: { if !$0 { model.message = nil } }
            )
        ) {
            Button("ตกลง", role: .cancel) { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}

private struct MainShellView: View {
    @EnvironmentObject private var model: ZontesAppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = 0
    /// The tab bar's top edge above the bottom of the screen: 83 on an iPhone with a home
    /// indicator, less on one with a home button.
    @State private var tabBarTop: CGFloat = 83
    /// iOS 26: the system's bar is invisible and GlassTabBar stands in its place.
    @State private var drawsTabBar = false
    @StateObject private var bluetooth = VehicleBluetoothMonitor.shared
    @StateObject private var ride = RideSession()
    @StateObject private var parking = ParkingSpotTracker()
    @AppStorage("ridingWarningAccepted") private var ridingWarningAccepted = 0
    /// The bike the first-run set-up is open for.
    @State private var setupPKE: String?

    private static let shopTab = 4

    var body: some View {
        TabView(selection: $selection) {
            VehicleDashboardView(bluetooth: bluetooth, parking: parking)
                // before tabItem: after it, the tab loses its icon and name
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { inset in
                    if (49...100).contains(inset) { tabBarTop = inset }   // more is the keyboard
                }
                .background {
                    if #available(iOS 26, *) {
                        SystemTabBarHider(selection: selection, isHidden: $drawsTabBar)
                    }
                }
                .tabItem { TabIcon.vehicle; Text("รถ") }
                .tag(0)
                .fullScreenCover(isPresented: Binding(
                    get: { setupPKE != nil && ridingWarningAccepted >= AppPolicy.ridingWarningVersion },
                    set: { if !$0 { finishSetup() } }
                )) {
                    VehicleSetupView { finishSetup() }
                        .environmentObject(model)
                }
                .onAppear { offerSetup() }
                .onChange(of: model.vehicle?.carCode) { _ in offerSetup() }
                // supported models and dash profiles, kept for the bike's Wi-Fi (no internet)
                .task { await DashConfig.refresh() }

            DashTabView()
                .tabItem { TabIcon.dash; Text("จอรถ") }
                .tag(1)

            // no icon or name of its own: the round button lies over it
            ShopView()
                .tabItem { Text(verbatim: " ") }
                .tag(Self.shopTab)

            ServiceView(trips: ride.trips)
                .tabItem { TabIcon.service; Text("ดูแลรถ") }
                .tag(2)

            AccountView(bluetooth: bluetooth, ride: ride, parking: parking)
                .tabItem { TabIcon.account; Text("บัญชี") }
                .tag(3)
        }
        // Both measured from the bottom of the screen, so they stay down when the keyboard comes up.
        .overlay {
            if #available(iOS 26, *), drawsTabBar {
                GlassTabBar(items: [
                    GlassTabBar.Item(id: 0, icon: TabIcon.vehicle, title: "รถ"),
                    GlassTabBar.Item(id: 1, icon: TabIcon.dash, title: "จอรถ"),
                    nil,
                    GlassTabBar.Item(id: 2, icon: TabIcon.service, title: "ดูแลรถ"),
                    GlassTabBar.Item(id: 3, icon: TabIcon.account, title: "บัญชี"),
                ], selection: $selection)
                .padding(.bottom, tabBarTop - GlassTabBar.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()
            }
        }
        .overlay {
            ShopTabButton(isSelected: selection == Self.shopTab) { selection = Self.shopTab }
                .padding(.bottom, tabBarTop + ShopTabButton.raise - ShopTabButton.diameter)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()
        }
        .onChange(of: model.vehicle?.carCode ?? model.session?.carCode) { _ in
            ride.changeBike()
        }
        .onAppear { PrivacyLock.shared.trips = ride.trips }
        // dash reports that waited for internet
        .task { await DashReports.sendPending() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await DashReports.sendPending() } }
        }
        .tint(AppTheme.accent)
        .modifier(AnnouncementOverlay(isRiding: ride.isRiding))
        .fullScreenCover(isPresented: Binding(
            get: { ridingWarningAccepted < AppPolicy.ridingWarningVersion },
            set: { _ in }
        )) {
            RidingWarningView { ridingWarningAccepted = AppPolicy.ridingWarningVersion }
        }
    }

    /// Once per bike, after binding: unless its model and colour are already chosen.
    private func offerSetup() {
        guard setupPKE == nil, let pke = model.vehicle?.carCode, !pke.isEmpty, !VehicleSetup.isDone(pke: pke) else { return }
        if model.selectedStyle != nil {
            VehicleSetup.markDone(pke: pke)   // chosen before this set-up existed
        } else {
            setupPKE = pke
        }
    }

    private func finishSetup() {
        guard let pke = setupPKE else { return }
        VehicleSetup.markDone(pke: pke)
        setupPKE = nil
    }
}

/// Tab icons drawn into one small box, so wide symbols such as the motorcycle and the wrench
/// do not look bigger than the others.
private enum TabIcon {
    static let vehicle = make("motorcycle")
    static let dash = make("speedometer")
    static let service = make("wrench.and.screwdriver.fill")
    static let account = make("person.fill")

    private static func make(_ name: String) -> Image {
        let box = CGSize(width: 24, height: 18)
        let configuration = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        guard let symbol = UIImage(systemName: name, withConfiguration: configuration),
              symbol.size.width > 0, symbol.size.height > 0
        else { return Image(systemName: name) }
        let scale = min(box.width / symbol.size.width, box.height / symbol.size.height, 1)
        let size = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        let image = UIGraphicsImageRenderer(size: box).image { _ in
            symbol.withTintColor(.black).draw(in: CGRect(
                x: (box.width - size.width) / 2,
                y: (box.height - size.height) / 2,
                width: size.width,
                height: size.height
            ))
        }
        return Image(uiImage: image.withRenderingMode(.alwaysTemplate))
    }
}

private struct VehicleDashboardView: View {
    @EnvironmentObject private var model: ZontesAppModel
    @ObservedObject var bluetooth: VehicleBluetoothMonitor
    @ObservedObject var parking: ParkingSpotTracker
    @State private var showsStylePicker = false
    @State private var showsFinder = false
    /// Seat or fuel lid that just opened; lit for a few seconds, as in the official app.
    @State private var justOpened: VehicleCommand?
    /// After the fuel lid opens or the fuel level jumps: offer to log the fill-up for a while.
    @State private var fuelPromptUntil: Date?
    @State private var showsFuelEntry = false
    @State private var lastFuelPercent: Int?
    /// No known Bluetooth password works: ask for the one set when binding in the ZONTES app.
    @State private var asksBluetoothPassword = false
    @State private var bluetoothPassword = ""
    /// The command the password prompt interrupted; sent again once a password works.
    @State private var pendingCommand: VehicleCommand?
    /// Reading the official app's share QR code, which carries the Bluetooth password.
    @State private var scansShareCode = false
    /// Tyres and the rest from the dash.
    @State private var showsBikeData = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(bluetooth: VehicleBluetoothMonitor, parking: ParkingSpotTracker) {
        self.bluetooth = bluetooth
        self.parking = parking
    }

    private var isLocked: Bool? {
        bluetooth.requiresRelock ? nil : (bluetooth.isLocked ?? model.vehicle?.isLocked)
    }
    private var batteryVoltage: Double? { bluetooth.batteryVoltage ?? model.vehicle?.batteryVoltage }

    var body: some View {
        ZStack {
            AppTheme.vehicleBackdrop.ignoresSafeArea()

            GeometryReader { proxy in
                ScrollView {
                    dashboardContent(compact: !dynamicTypeSize.isAccessibilitySize && proxy.size.height < 700)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .sheet(isPresented: $showsStylePicker) {
            VehicleStylePicker()
                .environmentObject(model)
        }
        .sheet(isPresented: $showsBikeData) {
            NavigationStack {
                BikeDataView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("เสร็จ") { showsBikeData = false }
                        }
                    }
            }
            .environmentObject(model)
        }
        .onAppear { configureBluetooth() }
        .onChange(of: model.vehicle?.carCode) { _ in configureBluetooth() }
        .onChange(of: model.vehicle?.mcuID) { _ in configureBluetooth() }
        .onChange(of: model.vehicle?.fuelPercent) { fuel in
            if let fuel, let before = lastFuelPercent, fuel - before >= 20 {
                fuelPromptUntil = Date().addingTimeInterval(20 * 60)
            }
            if let fuel { lastFuelPercent = fuel }
        }
        .overlay(alignment: .bottom) {
            if let until = fuelPromptUntil, until > Date() { fuelPrompt }
        }
        .sheet(isPresented: $showsFuelEntry, onDismiss: { fuelPromptUntil = nil }) {
            FuelEntryView(fill: nil)
        }
        .alert("รหัส Bluetooth ของรถ", isPresented: $asksBluetoothPassword) {
            SecureField("รหัส 6 หลัก", text: $bluetoothPassword)
                .keyboardType(.numberPad)
            Button("ตรวจสอบ") { checkBluetoothPassword(bluetoothPassword) }
            Button("สแกน QR ของรถ") { bluetoothPassword = ""; scansShareCode = true }
            Button("ยกเลิก", role: .cancel) { bluetoothPassword = ""; pendingCommand = nil }
        } message: {
            Text("ตอนผูกรถ แอป ZONTES Smart ให้เจ้าของตั้งรหัส Bluetooth 6 หลักเอง รถคันนี้ไม่รับรหัสที่ใช้กันบ่อย (000000, 123456, 888888 และรหัสโรงงาน) กรอกรหัสที่ตั้งไว้ หรือสแกน QR แชร์รถจากแอป ZONTES Smart ซึ่งมีรหัสอยู่ในนั้น ถ้ารหัสคือ 000000 อยู่แล้ว ให้สแกน QR บนกล่อง PKE ใหม่ เพื่ออัปเดตรหัสประจำตัวรถ")
        }
        .sheet(isPresented: $scansShareCode) {
            PairingScannerView { code in
                scansShareCode = false
                useShareCode(code)
            }
        }
    }

    @ViewBuilder
    private func dashboardContent(compact: Bool) -> some View {
        let artworkHeight: CGFloat = compact ? 126 : 196
        VStack(spacing: compact ? 6 : 10) {
            header
            if bluetooth.requiresRelock {
                VStack(alignment: .leading, spacing: 8) {
                    Label(bluetooth.signalInProgress ? String(localized: "กำลังส่งสัญญาณและล็อกกลับ") : String(localized: "ยังยืนยันการล็อกกลับไม่ได้"),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    if !bluetooth.signalInProgress {
                        Button("ตรวจสอบและล็อกรถ") { showsFinder = true }
                            .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(compact ? 10 : 16)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius))
            }
            if model.vehicle == nil && model.isBusy {
                dashboardSkeleton(compact: compact, artworkHeight: artworkHeight)
            } else if model.hasNoVehicle {
                VStack(spacing: 16) {
                    Image(systemName: "motorcycle").font(.largeTitle).foregroundStyle(.secondary)
                    Text("ยังไม่มีรถที่พร้อมใช้งาน").font(.headline)
                    Text("ตรวจสอบการผูกรถใน ZONTES Smart แล้วกลับมาลองอีกครั้ง")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("ตรวจสอบอีกครั้ง") { Task { await model.refresh() } }
                        .buttonStyle(.borderedProminent)
                    Button("เปลี่ยนบัญชี") { model.logout() }
                }
                .padding(.vertical, 32)
            } else {
                connectionStrip
                vehicleImage(height: artworkHeight)
                VStack(spacing: 0) {
                    if dynamicTypeSize.isAccessibilitySize { accessibleStatus } else { statusBar(compact: compact) }
                    BikeDataStrip { showsBikeData = true }
                }
                .background(AppTheme.graphite, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
                if dynamicTypeSize.isAccessibilitySize { controlGrid } else { controlWheel(diameter: compact ? 210 : 236) }
                searchButton
                if !compact { lastUpdate }
                if model.vehicle == nil {
                    Text("โหลดข้อมูลรถไม่สำเร็จ แตะรีเฟรชเพื่อลองอีกครั้ง")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, compact ? 4 : 8)
        .padding(.bottom, compact ? 4 : 12)
    }

    private func dashboardSkeleton(compact: Bool, artworkHeight: CGFloat) -> some View {
        VStack(spacing: compact ? 6 : 10) {
            HStack(spacing: 8) {
                SkeletonBlock().frame(height: 48)
                SkeletonBlock().frame(height: 48)
            }
            SkeletonBlock().frame(height: artworkHeight)
            SkeletonBlock().frame(height: compact ? 46 : 54)
            if dynamicTypeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(0..<4, id: \.self) { _ in
                        SkeletonBlock().frame(height: 76)
                    }
                }
            } else {
                Circle().fill(AppTheme.surface).frame(width: compact ? 210 : 236, height: compact ? 210 : 236)
            }
            SkeletonBlock().frame(height: 44)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("กำลังโหลดข้อมูลรถ")
    }

    private func configureBluetooth() {
        let pke = model.vehicle?.carCode ?? ""
        parking.configure(pke: pke)
        let tracker = parking
        bluetooth.onEvent = { event in
            tracker.handle(event)
            // Asked once the vehicle is in reach, where the alerts start to matter.
            if event == .connected { VehicleAlerts.requestPermission() }
        }
        if !pke.isEmpty { VehicleWidgetSync.record(name: model.vehicleTitle) }
        let mcu = model.vehicle?.mcuID ?? ""
        if !pke.isEmpty {
            EventLog.record("BLE", "Vehicle key from \(model.session?.isBluetoothOnly == true ? "QR code" : "ZONTES account"): MCU \(VehicleBluetoothMonitor.fingerprint(mcu)).")
        }
        bluetooth.configure(pke: pke, mcu: mcu)
    }

    private func run(_ command: VehicleCommand) {
        Task {
            do {
                try await bluetooth.send(command)
                guard command == .seat || command == .fuelLid else { return }
                justOpened = command
                if command == .fuelLid { fuelPromptUntil = Date().addingTimeInterval(20 * 60) }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if justOpened == command { justOpened = nil }
            } catch ZontesError.bluetoothPasswordRejected {
                bluetoothPassword = ""
                pendingCommand = command
                asksBluetoothPassword = true
            } catch {
                model.message = error.localizedDescription
            }
        }
    }

    /// Checks a password with the vehicle; if it works, sends the interrupted command again.
    private func checkBluetoothPassword(_ candidate: String) {
        bluetoothPassword = ""
        let command = pendingCommand
        pendingCommand = nil
        Task {
            do {
                try await bluetooth.verifyPassword(candidate)
            } catch ZontesError.bluetoothPasswordRejected {
                model.message = String(localized: "รหัส Bluetooth ไม่ถูกต้อง กดสั่งงานอีกครั้งเพื่อกรอกรหัสใหม่")
                return
            } catch {
                model.message = error.localizedDescription
                return
            }
            if let command {
                run(command)
            } else {
                model.message = String(localized: "รหัส Bluetooth ถูกต้องและบันทึกแล้ว")
            }
        }
    }

    /// A QR code of the connected vehicle. Its MCU ID signs every Bluetooth command, so a
    /// different one replaces the kept one; a share code also carries the owner's password.
    private func useShareCode(_ code: VehiclePairingCode) {
        guard let vehicle = model.vehicle,
              code.pkeCode.uppercased() == vehicle.carCode.trimmingCharacters(in: .whitespaces).uppercased() else {
            pendingCommand = nil
            model.message = String(localized: "QR นี้เป็นของรถคันอื่น ใช้ QR ของรถคันที่เชื่อมอยู่")
            return
        }
        if code.mcuID.uppercased() != vehicle.mcuID.trimmingCharacters(in: .whitespaces).uppercased() {
            pendingCommand = nil
            EventLog.record("BLE", "The QR code's MCU \(VehicleBluetoothMonitor.fingerprint(code.mcuID)) differs from the kept \(VehicleBluetoothMonitor.fingerprint(vehicle.mcuID)).")
            guard model.session?.isBluetoothOnly == true else {
                model.message = String(localized: "รหัสประจำตัวรถใน QR ไม่ตรงกับที่ได้จากบัญชี ZONTES กด เลิกเชื่อม แล้วเชื่อมรถใหม่ด้วย QR นี้")
                return
            }
            model.pair(with: code)
            model.message = String(localized: "อัปเดตรหัสประจำตัวรถจาก QR แล้ว รอเชื่อมต่อ Bluetooth แล้วกดสั่งงานอีกครั้ง")
            return
        }
        guard let password = code.bluetoothPassword else {
            pendingCommand = nil
            model.message = String(localized: "QR นี้ไม่มีรหัส Bluetooth ใช้ QR จากเมนูแชร์รถในแอป ZONTES Smart บนเครื่องที่ผูกรถไว้")
            return
        }
        checkBluetoothPassword(password)
    }

    private var fuelPrompt: some View {
        HStack(spacing: 14) {
            Button { showsFuelEntry = true } label: {
                Label("บันทึกการเติมน้ำมัน", systemImage: "fuelpump.fill")
                    .font(.subheadline.weight(.semibold))
            }
            Button { fuelPromptUntil = nil } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("ไม่บันทึก")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.bottom, 10)
    }

    private func refreshAll() {
        if bluetooth.status.isPositive {
            bluetooth.readBattery()
        } else {
            bluetooth.refresh()
        }
        Task { await model.refresh() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("รถของฉัน")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(model.vehicleTitle.uppercased())
                    .font(.title.weight(.semibold))
                    .tracking(-0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let subtitle = model.vehicleSubtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .redacted(reason: model.vehicle == nil && model.isBusy ? .placeholder : [])
            Spacer(minLength: 0)
            RoundIconButton(systemImage: "arrow.clockwise", label: String(localized: "รีเฟรช"), isWorking: model.isBusy) {
                refreshAll()
            }
        }
    }

    private var connectionStrip: some View {
        HStack(spacing: 8) {
            // Paired by QR code there is no ZONTES cloud to be online in.
            if model.session?.isBluetoothOnly != true {
                ConnectionBadge(
                    title: String(localized: "ระบบรถ"),
                    value: model.vehicle.map { $0.isOnline ? String(localized: "ออนไลน์") : String(localized: "ออฟไลน์") } ?? "—",
                    symbol: "network",
                    isPositive: model.vehicle?.isOnline == true
                )
            }

            Button { bluetooth.refresh() } label: {
                ConnectionBadge(
                    title: "Bluetooth",
                    value: bluetooth.status.title,
                    symbol: bluetooth.status.symbol,
                    isPositive: bluetooth.status.isPositive
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func statusBar(compact: Bool) -> some View {
        HStack(alignment: .center, spacing: 0) {
            statusMetric(String(localized: "น้ำมัน"), value: model.vehicle?.fuelPercent.map { "\($0)%" } ?? "—")
            Divider().frame(height: compact ? 28 : 34)
            statusMetric(String(localized: "แบตเตอรี่"), value: batteryVoltage.map { String(format: "%.1f V", $0) } ?? "—", color: batteryColor)
            Divider().frame(height: compact ? 28 : 34)
            statusMetric(String(localized: "ระยะทางที่เหลือ"), value: model.vehicle?.rangeKilometers.map { "\($0) km" } ?? "—")
        }
        .padding(.vertical, compact ? 6 : 10)
    }

    private func statusMetric(_ title: String, value: String, color: Color = .primary) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font(.title3.monospacedDigit().weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var accessibleStatus: some View {
        VStack(spacing: 12) {
            LabeledContent("น้ำมัน", value: model.vehicle?.fuelPercent.map { "\($0)%" } ?? "—")
            LabeledContent("แบตเตอรี่", value: batteryVoltage.map { String(format: "%.1f V", $0) } ?? "—")
            LabeledContent("ระยะทางที่เหลือ", value: model.vehicle?.rangeKilometers.map { "\($0) km" } ?? "—")
        }
        .padding(16)
    }

    private var controlGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            ForEach([VehicleCommand.lock, .unlock, .seat, .fuelLid]) { command in
                WheelButton(title: command.title, systemImage: command.systemImage,
                            isActive: (command == .lock && isLocked == true) || (command == .unlock && isLocked == false) || justOpened == command,
                            isWorking: bluetooth.commandInProgress == command, expanded: true) { run(command) }
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius))
            }
        }
        .disabled(!bluetooth.status.isPositive || bluetooth.signalInProgress || bluetooth.commandInProgress != nil || bluetooth.isCheckingPassword)
    }

    /// Rough 12 V battery charge from the resting voltage; charging reads as full.
    private var batterySymbol: String {
        guard let volts = batteryVoltage else { return "battery.0" }
        if volts >= 12.6 { return "battery.100" }
        if volts >= 12.4 { return "battery.75" }
        if volts >= 12.2 { return "battery.50" }
        if volts >= 12.0 { return "battery.25" }
        return "battery.0"
    }

    private var batteryColor: Color {
        guard let volts = batteryVoltage else { return .secondary }
        if volts >= 12.4 { return .green }
        if volts >= 12.0 { return .orange }
        return .red
    }

    private func vehicleImage(height: CGFloat) -> some View {
        ZStack {
            if let url = model.vehicleImageURL {
                VehicleArtwork(url: url, maxPixelSize: 900)
                    .overlay {
                        // only over the picture the layers were drawn for
                        if let style = model.vehicleStyle, style.imageURL == url || style.artworkFile == url.lastPathComponent {
                            VehicleLights(style: style, isOn: isLocked == false, maxPixelSize: 900)
                        }
                    }
            } else {
                vehiclePlaceholder
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(alignment: .bottom) {
            if model.vehicleImageURL != nil {
                Ellipse()
                    .fill(LinearGradient(colors: [.clear, .black.opacity(0.55), .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: height * 1.45, height: height * 0.07)
                    .padding(.bottom, height * 0.04)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { showsStylePicker = true }
        .overlay(alignment: .topTrailing) {
            Button { showsStylePicker = true } label: {
                Image(systemName: "paintpalette")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("เลือกรุ่นและสีรถ")
        }
    }

    private var vehiclePlaceholder: some View {
        Image(systemName: "motorcycle")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white.opacity(0.28))
            .padding(36)
    }

    private func controlWheel(diameter: CGFloat) -> some View {
        let scale = diameter / 252
        return ZStack {
            Circle()
                .fill(LinearGradient(colors: [AppTheme.graphite, AppTheme.surface],
                                     startPoint: .top, endPoint: .bottom))
                .overlay { Circle().strokeBorder(.white.opacity(0.1), lineWidth: 1) }

            wheelDivider(height: 236 * scale).rotationEffect(.degrees(45))
            wheelDivider(height: 236 * scale).rotationEffect(.degrees(-45))

            Group {
                WheelButton(title: String(localized: "ฝาถัง"), systemImage: "fuelpump.fill",
                            isActive: justOpened == .fuelLid,
                            isWorking: bluetooth.commandInProgress == .fuelLid) { run(.fuelLid) }
                    .offset(y: -82 * scale)

                WheelButton(title: String(localized: "ล็อก"), systemImage: "lock.fill",
                            isActive: isLocked == true,
                            isWorking: bluetooth.commandInProgress == .lock) { run(.lock) }
                    .offset(x: -82 * scale)

                WheelButton(title: String(localized: "ปลดล็อก"), systemImage: "lock.open.fill",
                            isActive: isLocked == false,
                            isWorking: bluetooth.commandInProgress == .unlock) { run(.unlock) }
                    .offset(x: 82 * scale)

                WheelButton(title: String(localized: "เบาะ"), systemImage: VehicleCommand.seat.systemImage,
                            isActive: justOpened == .seat,
                            isWorking: bluetooth.commandInProgress == .seat) { run(.seat) }
                    .offset(y: 82 * scale)
            }
            .disabled(!bluetooth.status.isPositive || bluetooth.signalInProgress || bluetooth.commandInProgress != nil || bluetooth.isCheckingPassword)

            Image(systemName: bluetooth.status.isPositive ? "bolt.fill" : "bolt.slash.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(bluetooth.status.isPositive ? Color.cyan : Color.secondary)
                .frame(width: 68 * scale, height: 68 * scale)
                .background(.black, in: Circle())
                .overlay {
                    Circle().stroke(bluetooth.status.isPositive ? AppTheme.accent.opacity(0.28) : Color.white.opacity(0.12))
                }
                .accessibilityLabel(bluetooth.status.isPositive ? String(localized: "เชื่อมต่อ Bluetooth แล้ว") : String(localized: "ยังไม่เชื่อมต่อ Bluetooth"))
        }
        .frame(width: diameter, height: diameter)
    }

    private func wheelDivider(height: CGFloat) -> some View {
        Rectangle()
            .fill(.white.opacity(0.07))
            .frame(width: 1, height: height)
    }

    /// Thai vehicles have no 4G module, so this opens the phone-side finder instead of the
    /// remote find command.
    private var searchButton: some View {
        Button { showsFinder = true } label: {
            HStack(spacing: 8) {
                Image(systemName: VehicleCommand.find.systemImage)
                Text(VehicleCommand.find.title)
            }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(AppTheme.graphite, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(VehiclePressStyle())
        .sheet(isPresented: $showsFinder) {
            FindVehicleView(bluetooth: bluetooth, parking: parking, vehicleName: model.vehicleTitle)
        }
    }

    @ViewBuilder
    private var lastUpdate: some View {
        if let updated = model.vehicle?.updatedAt, !updated.isEmpty {
            Text(String(localized: "อัปเดตล่าสุด \(String(describing: updated))"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct RoundIconButton: View {
    let systemImage: String
    let label: String
    var isWorking = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isWorking {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: systemImage).font(.title3)
                }
            }
            .frame(width: 44, height: 44)
            .background(.white.opacity(0.06), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .accessibilityLabel(label)
    }
}

/// The official app shows the model and colour chosen while binding, which only that phone
/// knows; this lets the owner pick the same artwork from the models sold in Thailand.
private struct VehicleStylePicker: View {
    @EnvironmentObject private var model: ZontesAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var loadError: String?
    @Environment(\.dynamicTypeSize) private var textSize

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 260 : 134), spacing: 12, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if model.motorCatalog.isEmpty {
                    if let loadError {
                        VStack(spacing: 14) {
                            Text(loadError)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("ลองอีกครั้ง") { Task { await load() } }
                                .buttonStyle(.bordered)
                        }
                        .padding(24)
                    } else {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(0..<6) { _ in SkeletonBlock().frame(height: 156) }
                        }
                        .padding(16)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("กำลังโหลดรุ่นรถ")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        if model.session?.isBluetoothOnly != true {
                            Button {
                                model.selectStyle(nil)
                                dismiss()
                            } label: {
                                HStack {
                                    Text("ใช้ภาพจากบัญชี ZONTES")
                                    Spacer()
                                    selectionMark(model.selectedStyle == nil)
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(14)
                                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .accessibilityAddTraits(model.selectedStyle == nil ? .isSelected : [])
                        }
                        Text("เลือกรุ่นและสีรถของคุณ")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(orderedCategories) { category in
                                Section {
                                    ForEach(category.styles) { style in
                                        styleButton(style)
                                    }
                                } header: {
                                    AppSectionTitle(title: category.name).padding(.top, 8)
                                }
                            }
                        }
                    }
                    .buttonStyle(VehiclePressStyle())
                    .padding(16)
                }
            }
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .navigationTitle("รุ่นและสีรถ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { dismiss() }
                }
            }
            .task { await load() }
        }
        .preferredColorScheme(.dark)
    }

    /// The family whose artwork the account already uses comes first.
    private var orderedCategories: [MotorCategory] {
        var categories = model.motorCatalog
        let current = model.vehicle?.imageURL?.lastPathComponent
        if let current, let index = categories.firstIndex(where: { category in
            category.styles.contains { $0.artworkFile == current }
        }) {
            let match = categories.remove(at: index)
            categories.insert(match, at: 0)
        }
        return categories
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.body)
            .foregroundStyle(selected ? AppTheme.accent : Color.secondary)
            .accessibilityHidden(true)
    }

    private func styleButton(_ style: MotorStyle) -> some View {
        let selected = model.selectedStyle?.id == style.id
        let shape = RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
        return Button {
            model.selectStyle(style)
            dismiss()
        } label: {
            VStack(spacing: 8) {
                // The catalog's "small" file is usually the larger download.
                VehicleArtwork(url: style.imageURL, maxPixelSize: 360)
                    .frame(maxWidth: .infinity)
                    .frame(height: 104)
                HStack(alignment: .top, spacing: 6) {
                    Text(style.name)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    selectionMark(selected)
                }
            }
            .padding(12)
            .background(AppTheme.graphite, in: shape)
            .overlay {
                if selected { shape.strokeBorder(AppTheme.accent, lineWidth: 2) }
            }
            .contentShape(shape)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func load() async {
        loadError = nil
        do {
            try await model.loadMotorCatalog()
        } catch {
            loadError = error.localizedDescription
        }
    }
}

private struct ConnectionBadge: View {
    let title: String
    let value: String
    let symbol: String
    let isPositive: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isPositive ? Color.green : Color.secondary)
                .frame(width: 18)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 30)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct WheelButton: View {
    let title: String
    let systemImage: String
    var isActive = false
    var isWorking = false
    var expanded = false
    let action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if isWorking {
                    ProgressView().tint(.cyan)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isActive ? Color.cyan : Color.white)
                }
                Text(title)
                    .font(expanded ? .body.weight(.medium) : .caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(expanded ? 12 : 0)
            .frame(width: expanded ? nil : 64)
            .frame(maxWidth: expanded ? .infinity : nil, minHeight: 52)
            .contentShape(Rectangle())
            .opacity(isEnabled || isWorking ? 1 : 0.4)
        }
        .buttonStyle(VehiclePressStyle())
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityValue(isWorking ? "กำลังส่งคำสั่ง" : "")
    }
}

private struct ServiceView: View {
    @EnvironmentObject private var model: ZontesAppModel
    let trips: TripRecorder

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        AppSectionTitle(title: String(localized: "เช็คระยะ"))
                        NavigationLink { MaintenanceView() } label: {
                            AppPanel { MaintenanceSummaryRow() }
                        }
                        .buttonStyle(VehiclePressStyle())
                    }
                    RideLinks(recorder: trips)
                    VStack(alignment: .leading, spacing: 10) {
                        AppSectionTitle(title: String(localized: "ข้อมูลรถ"))
                        readings
                        Button {
                            Task { await model.refresh() }
                        } label: {
                            HStack(spacing: 8) {
                                if model.isBusy { ProgressView().controlSize(.small) }
                                else { Image(systemName: "arrow.clockwise") }
                                Text("รีเฟรชข้อมูลรถ")
                            }
                        }
                        .buttonStyle(VehicleActionStyle(secondary: true))
                        .disabled(model.isBusy)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .navigationTitle("ดูแลรถ")
        }
    }

    private var readings: some View {
        AppPanel {
            VStack(spacing: 10) {
                AppReadingRow(title: String(localized: "แบตเตอรี่"), value: model.vehicle?.batteryVoltage.map { String(format: "%.1f V", $0) } ?? "--")
                Divider()
                AppReadingRow(title: String(localized: "ลมยางหน้า"), value: model.vehicle?.frontTireKPa.map { "\($0) kPa" } ?? "--")
                Divider()
                AppReadingRow(title: String(localized: "ลมยางหลัง"), value: model.vehicle?.rearTireKPa.map { "\($0) kPa" } ?? "--")
                Divider()
                AppReadingRow(title: String(localized: "ระยะถึงเช็กระยะ"), value: model.vehicle?.maintenanceKilometers.map { "\($0) km" } ?? "--")
                Divider()
                AppReadingRow(title: String(localized: "ดาวเทียม"), value: model.vehicle?.satelliteCount.map(String.init) ?? "--")
            }
        }
        .redacted(reason: model.vehicle == nil && model.isBusy ? .placeholder : [])
    }
}

private struct RideLinks: View {
    @ObservedObject var recorder: TripRecorder
    @ObservedObject private var fuel = FuelLog.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppSectionTitle(title: String(localized: "การขับขี่"))
            AppPanel {
                VStack(spacing: 0) {
                    NavigationLink { TripsView(recorder: recorder) } label: {
                        AppLinkRow(title: String(localized: "ทริป"), symbol: "point.topleft.down.curvedto.point.bottomright.up",
                                   value: recorder.current != nil ? String(localized: "กำลังบันทึก") : (recorder.trips.isEmpty ? "" : "\(recorder.trips.count)"))
                    }
                    Divider().padding(.leading, 40)
                    FuelLink(trips: recorder.trips, fills: fuel.fills).equatable()
                }
                .buttonStyle(VehiclePressStyle())
            }
        }
    }
}

/// GPS changes the current trip frequently. Only saved trips and fills affect this average.
private struct FuelLink: View, Equatable {
    let trips: [TripSummary]
    let fills: [FuelFill]

    var body: some View {
        let efficiency = FuelStats(fills, trips: trips).overallKmPerLiter
        NavigationLink { FuelLogView(trips: trips) } label: {
            AppLinkRow(title: String(localized: "เติมน้ำมัน"), symbol: "fuelpump.fill",
                       value: efficiency.map { String(format: NSLocalizedString("%.1f กม./ลิตร", comment: ""), $0) } ?? "")
        }
    }
}

struct LegacyToolsView: View {
    @State private var probeRunning = false
    @State private var probeResult: String?
    @AppStorage("profileID", store: groupDefaults) private var profileID = DashProfile.zontesH.id
    @AppStorage("quality", store: groupDefaults) private var quality: VideoQuality = .normal
    @AppStorage("flipPicture", store: groupDefaults) private var flipPicture = false
    @AppStorage("dashAddressOverride", store: groupDefaults) private var dashAddress = ""

    var body: some View {
        List {
            Section("การเชื่อมต่อ") {
                LabeledContent("Wi-Fi ของ iPhone", value: DashLocator.wifiAddressDescription())
                Button {
                    runProbe()
                } label: {
                    HStack {
                        Text("ทดสอบหาจอรถ")
                        if probeRunning {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(probeRunning)
                if let probeResult {
                    Text(probeResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("ต่อ Wi-Fi ของรถก่อนใช้งานการส่งภาพขึ้นหน้าจอ")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("ตั้งค่าจอ") {
                Picker("ตัวตนที่ส่งให้จอ", selection: $profileID) {
                    ForEach(DashProfile.all) { profile in
                        Text(profile.title).tag(profile.id)
                    }
                }
                TextField("IP ของจอ (ว่าง = อัตโนมัติ)", text: $dashAddress)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("คุณภาพภาพ", selection: $quality) {
                    ForEach(VideoQuality.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                Toggle("กลับภาพ 180°", isOn: $flipPicture)
            }

            Section {
                NavigationLink("ดู log") { LogView() }
            }
        }
        .appListStyle()
        .navigationTitle("เครื่องมือจอรถ")
    }

    private func runProbe() {
        probeRunning = true
        probeResult = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = DashLocator.locate(log: { line in
                EventLog.record("APP", line)
            })
            let text: String
            switch result {
            case let .success(endpoint):
                text = String(localized: "พบจอที่ \(String(describing: endpoint.host)) (ตอบรับเป็น \(String(describing: endpoint.probePackage))) พร้อมส่งภาพ")
            case let .failure(failure):
                text = failure.description
            }
            DispatchQueue.main.async {
                probeResult = text
                probeRunning = false
            }
        }
    }
}

struct AppSupportSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppSectionTitle(title: String(localized: "สนับสนุนแอป"))
            AppPanel {
                LabeledContent {
                    Text("507-427320-3")
                        .font(.body.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                } label: {
                    Text("ธนาคารไทยพาณิชย์ (SCB)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AccountView: View {
    @EnvironmentObject private var model: ZontesAppModel
    let bluetooth: VehicleBluetoothMonitor
    let ride: RideSession
    let parking: ParkingSpotTracker
    @AppStorage(Analytics.enabledKey) private var analyticsEnabled = true
    @AppStorage(VehicleAlerts.leftUnlockedKey) private var leftUnlockedAlert = true
    @AppStorage(VehicleAlerts.lowBatteryKey) private var lowBatteryAlert = true
    @ObservedObject private var privacyLock = PrivacyLock.shared
    @State private var showsDashFiles = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    profile
                    AppSectionTitle(title: String(localized: "รถที่เชื่อมต่อ"))
                    vehicle
                    AppSectionTitle(title: String(localized: "การตั้งค่า"))
                    AppPanel {
                        VStack(spacing: 0) {
                            NavigationLink {
                                ConnectionDiagnosticsView(bluetooth: bluetooth)
                            } label: {
                                AppLinkRow(title: String(localized: "ตรวจการเชื่อมต่อ"), symbol: "antenna.radiowaves.left.and.right")
                            }
                            Divider().padding(.leading, 40)
                            NavigationLink {
                                DataManagementView(ride: ride, parking: parking)
                            } label: {
                                AppLinkRow(title: String(localized: "จัดการข้อมูล"), symbol: "externaldrive")
                            }
                            Divider().padding(.leading, 40)
                            Button { showsDashFiles = true } label: {
                                AppLinkRow(title: String(localized: "ส่งไฟล์จอรถ"), symbol: "square.and.arrow.up")
                            }
                            .fullScreenCover(isPresented: $showsDashFiles) { DashFilesView() }
                            Divider().padding(.leading, 40)
                            NavigationLink {
                                PrivacyLockSettingsView()
                            } label: {
                                AppLinkRow(title: String(localized: "ล็อกด้วยรหัส"), symbol: "lock",
                                           value: privacyLock.hasPasscode ? String(localized: "เปิดอยู่") : String(localized: "ปิดอยู่"))
                            }
                        }
                        .buttonStyle(VehiclePressStyle())
                    }

                    AppSectionTitle(title: String(localized: "การแจ้งเตือน"))
                    AppPanel {
                        VStack(spacing: 12) {
                            alertToggle(String(localized: "เตือนลืมล็อกรถ"), detail: String(localized: "เมื่อเดินออกห่างจนสัญญาณ Bluetooth หลุดแต่รถยังปลดล็อกอยู่"),
                                        isOn: $leftUnlockedAlert)
                            Divider()
                            alertToggle(String(localized: "เตือนแบตเตอรี่อ่อน"), detail: String(localized: "เมื่อแบตเตอรี่รถต่ำกว่า 12.0 V ซึ่งอาจสตาร์ทไม่ติด"),
                                        isOn: $lowBatteryAlert)
                        }
                    }

                    if Analytics.isAvailable {
                        AppPanel {
                            Toggle(isOn: Binding(get: { analyticsEnabled },
                                                 set: { analyticsEnabled = $0; Analytics.setEnabled($0) })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("ส่งสถิติการใช้งานแบบไม่ระบุตัวตน")
                                    Text("ช่วยให้รู้ว่าฟังก์ชันไหนถูกใช้ ไม่มีบัญชี รหัสรถ หรือตำแหน่ง")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tint(AppTheme.accent)
                        }
                    }

                    AppSectionTitle(title: String(localized: "เกี่ยวกับแอปและข้อมูล"))
                    AppPanel {
                        VStack(spacing: 0) {
                            ForEach(AppPolicy.allCases) { policy in
                                NavigationLink {
                                    AppPolicyView(policy: policy)
                                } label: {
                                    AppLinkRow(title: policy.title, symbol: policy.symbol)
                                }
                                if policy.id != AppPolicy.allCases.last?.id {
                                    Divider().padding(.leading, 40)
                                }
                            }
                        }
                        .buttonStyle(VehiclePressStyle())
                    }

                    AppSupportSection()

                    Button(isBluetoothOnly ? String(localized: "เลิกเชื่อมรถคันนี้") : String(localized: "ออกจากระบบ"), role: .destructive) { model.logout() }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .buttonStyle(.bordered)
                    Text(isBluetoothOnly ? String(localized: "ลบรหัสรถที่ได้จาก QR Code ออกจากเครื่อง สแกนใหม่ได้ทุกเมื่อ")
                                         : String(localized: "ไม่บันทึกรหัสผ่าน · ลบเซสชันเมื่อออกจากระบบ"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .navigationTitle("บัญชี")
        }
    }

    private func alertToggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: Binding(get: { isOn.wrappedValue }, set: { value in
            isOn.wrappedValue = value
            if value { VehicleAlerts.requestPermission() }
        })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .tint(AppTheme.accent)
    }

    private var profile: some View {
        HStack(spacing: 16) {
            Image(systemName: isBluetoothOnly ? "qrcode" : "person.crop.circle")
                .font(.system(size: 30, weight: .regular))
                .frame(width: 56, height: 56)
                .background(AppTheme.graphite, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(isBluetoothOnly ? String(localized: "เชื่อมด้วย QR Code") : model.session?.account ?? "")
                    .font(.title3.weight(.semibold))
                Text(isBluetoothOnly ? String(localized: "สั่งรถผ่าน Bluetooth ไม่ใช้บัญชี ZONTES") : "ZONTES Smart")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var vehicle: some View {
        AppPanel {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    if let url = model.vehicleImageURL {
                        VehicleArtwork(url: url, maxPixelSize: 240)
                            .frame(width: 88, height: 60)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ชื่อรถ").font(.caption).foregroundStyle(.secondary)
                        Text(model.vehicle == nil ? "--" : model.vehicleTitle)
                            .font(.headline)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                Divider()
                AppReadingRow(title: "PKE Code", value: masked(model.vehicle?.carCode ?? model.session?.carCode ?? ""))
                Divider()
                AppReadingRow(title: String(localized: "สิทธิ์"), value: model.session?.isOwner == true ? String(localized: "เจ้าของรถ") : String(localized: "ผู้ได้รับอนุญาต"))
            }
        }
    }

    private var isBluetoothOnly: Bool { model.session?.isBluetoothOnly == true }

    private func masked(_ value: String) -> String {
        guard value.count > 6 else { return value.isEmpty ? "--" : value }
        return String(value.prefix(3)) + "••••" + String(value.suffix(3))
    }
}

struct LogView: View {
    @State private var text = EventLog.read()

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? String(localized: "ยังไม่มี log") : text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("ล้าง") {
                    EventLog.clear()
                    text = ""
                }
                ShareLink(item: SharedStore.logURL)
                Button {
                    text = EventLog.read()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
    }
}
