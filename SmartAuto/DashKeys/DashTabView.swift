import SwiftUI

/// The dash tab: CarPlay on the bike's own screen, the way there (its Wi-Fi), and what else the
/// dash can do for the rider.
struct DashTabView: View {
    @ObservedObject private var network = DashNetwork.shared
    @StateObject private var launcher = BroadcastLauncher()
    @State private var showsCarPlay = false
    @State private var showsFallback = false
    @State private var showsCamera = false
    @State private var showsBlindSpot = false
    /// The rider came for the blind-spot warning: the camera's page goes on to it.
    @State private var wantsBlindSpot = false
    /// Read again whenever a page over this one closes.
    @State private var installed = DashCarPlay.isInstalled
    @State private var outdated = DashCarPlay.isOutdated
    @State private var model = DashModel.saved
    @State private var cameraState = RearCamera.state
    @State private var hasBlindSpot = RearCamera.hasBlindSpot

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    carPlay
                    if InAppCarPlayFallback.isOffered { fallback }
                    wifi
                    extras
                    tools
                    AppSupportSection()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .navigationTitle("จอรถ")
            .onAppear(perform: refresh)
            .fullScreenCover(isPresented: $showsCarPlay, onDismiss: refresh) { DashCarPlayView() }
            .fullScreenCover(isPresented: $showsFallback, onDismiss: refresh) { InAppCarPlayFallbackView() }
            .fullScreenCover(isPresented: $showsCamera, onDismiss: refresh) { [wantsBlindSpot] in RearCameraView(wantsBlindSpot: wantsBlindSpot) }
            .fullScreenCover(isPresented: $showsBlindSpot, onDismiss: { showsCamera = wantsBlindSpot }) {
                BlindSpotFilmView { wantsBlindSpot = true }
            }
        }
    }

    private func refresh() {
        installed = DashCarPlay.isInstalled
        outdated = DashCarPlay.isOutdated
        model = DashModel.saved
        cameraState = RearCamera.state
        hasBlindSpot = RearCamera.hasBlindSpot
    }

    // MARK: CarPlay

    /// The riders' reports say this dash lets nothing in.
    private var isClosed: Bool { model?.status == .closed && !installed }

    private var carPlay: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "carplay")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(installed ? AppTheme.accent : Color.primary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("CarPlay บนจอรถ (BETA)").font(.title3.weight(.semibold))
                    Text(carPlayText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if !isClosed {
                Button(carPlayAction) { showsCarPlay = true }
                    .buttonStyle(VehicleActionStyle(secondary: installed && !outdated))
                if installed { DashAudioOutput() }
                if installed, !outdated, #available(iOS 18.0, *) { DashRemoteRow() }
            }
        }
        .padding(.vertical, 4)
    }

    private var carPlayText: String {
        if isClosed, let model { return String(localized: "\(model.id) ยังไม่รองรับ") }
        if outdated { return String(localized: "CarPlay บนจอมีรุ่นใหม่") }
        if installed { return String(localized: "ต่อให้เองเมื่อเปิดกุญแจ ดูได้ที่หน้า Connection") }
        return String(localized: "ติดตั้งครั้งเดียว ไม่ต้องเปิดแอปอีก")
    }

    private var carPlayAction: String {
        if outdated { return String(localized: "อัปเดต") }
        return installed ? String(localized: "ดูการเชื่อมต่อ") : String(localized: "ติดตั้ง")
    }

    // MARK: In-app CarPlay fallback (iOS ≤ 27.3, bikes the dash version does not run on yet)

    private var fallback: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AppRowIcon(symbol: "iphone.gen3")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CarPlay ผ่านมือถือ (สำรอง)").font(.body.weight(.medium))
                        Text("สำหรับจอที่ยังติดตั้งไม่ได้ มือถือส่งภาพขึ้นจอให้แทน")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                Button("เปิด CarPlay ผ่านมือถือ") { showsFallback = true }
                    .buttonStyle(VehicleActionStyle(secondary: true))
            }
        }
    }

    // MARK: Wi-Fi

    private var wifi: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AppRowIcon(symbol: "wifi")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wi-Fi รถ").font(.body.weight(.medium))
                        Text(wifiText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if network.isJoining {
                        ProgressView().controlSize(.small)
                        Button("ยกเลิก") { network.cancel() }.buttonStyle(.bordered)
                    } else if network.isOnDash {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityHidden(true)
                    } else {
                        Button("ต่อ") { network.connect() }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(.black)
                            .accessibilityLabel("ต่อ Wi-Fi รถ")
                    }
                }
                RejoinButton(network: network)
                Divider()
                NavigationLink { DashWiFiSettingsView() } label: {
                    AppLinkRow(title: String(localized: "ตั้งค่า Wi-Fi รถ"), symbol: "gearshape")
                }
                .buttonStyle(VehiclePressStyle())
            }
        }
    }

    private var wifiText: String {
        if network.isOnDash { return String(localized: "เชื่อมต่อแล้ว") }
        if !network.message.isEmpty { return network.message }
        return network.ssid.isEmpty ? String(localized: "เปิดกุญแจแล้วกดต่อ") : network.ssid
    }

    // MARK: The rest

    private var extras: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 0) {
                NavigationLink { HandlebarKeysView() } label: {
                    AppLinkRow(title: String(localized: "ปุ่มแฮนด์"), symbol: "dpad")
                }
                if hasCamera {
                    Divider().padding(.leading, 40)
                    Button { openCamera() } label: {
                        AppLinkRow(title: String(localized: "กล้องหลังบนจอ (BETA)"), symbol: "video.fill", value: cameraState)
                    }
                    Divider().padding(.leading, 40)
                    Button { openBlindSpot() } label: {
                        AppLinkRow(title: String(localized: "เตือนมุมอับ (BETA)"), symbol: "exclamationmark.triangle.fill",
                                    value: hasBlindSpot ? String(localized: "เปิดอยู่") : "")
                    }
                }
                Divider().padding(.leading, 40)
                NavigationLink { BikeDataView() } label: {
                    AppLinkRow(title: String(localized: "ลมยางและข้อมูลรถ"), symbol: "gauge")
                }
            }
            .buttonStyle(VehiclePressStyle())
        }
    }

    /// Also when the rider has not said which model it is.
    private var hasCamera: Bool { model?.hasCamera ?? true }

    private func openCamera() {
        wantsBlindSpot = false
        showsCamera = true
    }

    /// One who has it turns it off on the camera's page.
    private func openBlindSpot() {
        if RearCamera.hasBlindSpot { return openCamera() }
        wantsBlindSpot = false
        showsBlindSpot = true
    }

    private var tools: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 0) {
                AppSectionTitle(title: String(localized: "เครื่องมือ")).padding(.bottom, 8)
                Button { launcher.launch() } label: { AppLinkRow(title: String(localized: "แชร์หน้าจอ"), symbol: "rectangle.on.rectangle") }
                    .background(BroadcastPickerHost(launcher: launcher).frame(width: 1, height: 1))
                if hasCamera {
                    Divider().padding(.leading, 40)
                    NavigationLink { DashcamView() } label: { AppLinkRow(title: String(localized: "กล้องรถ"), symbol: "video") }
                }
                Divider().padding(.leading, 40)
                DashFileSyncRow()
                Divider().padding(.leading, 40)
                NavigationLink { LegacyToolsView() } label: { AppLinkRow(title: String(localized: "ตั้งค่าจอและ log"), symbol: "slider.horizontal.3") }
            }
            .buttonStyle(VehiclePressStyle())
        }
    }
}

/// The phone is on the bike's Wi-Fi but gets no address: only a fresh start helps, and that
/// removes the network iOS has kept, so the rider says so.
private struct RejoinButton: View {
    @ObservedObject var network: DashNetwork
    @State private var confirms = false

    var body: some View {
        if let rejoin = network.rejoin {
            Button("เชื่อมต่อ Wi-Fi รถใหม่") { confirms = true }
                .buttonStyle(.bordered)
                .confirmationDialog("ลบแล้วเพิ่ม Wi-Fi รถใหม่?", isPresented: $confirms, titleVisibility: .visible) {
                    Button("ลบแล้วต่อใหม่", role: .destructive) { rejoin.confirmed = true }
                } message: {
                    Text(String(localized: "แอปจะลบ \(String(describing: rejoin.ssid)) ที่บันทึกไว้ใน iPhone แล้วขอเชื่อมต่อด้วยรหัสเดิม หาก iOS ถาม ให้กด \"เข้าร่วม\""))
                }
        }
    }
}

/// For a bike whose Wi-Fi has another name or password than ZONTES gives it.
struct DashWiFiSettingsView: View {
    @ObservedObject private var network = DashNetwork.shared
    @State private var ssid = DashNetwork.shared.ssid
    @State private var password = ""
    @State private var showsScanner = false

    var body: some View {
        List {
            Section {
                Button { showsScanner = true } label: { Label("สแกน QR", systemImage: "qrcode.viewfinder") }
            } footer: {
                Text("QR Wi-Fi อยู่ที่หน้า Connection ของจอรถ")
            }
            Section {
                TextField("ชื่อ Wi-Fi ของรถ (เช่น ZT_…)", text: $ssid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("รหัส Wi-Fi ของรถ", text: $password)
                Button("ต่อ Wi-Fi รถ") { network.use(ssid: ssid, password: password) }
                    .disabled(network.isJoining)
            } footer: {
                Text(network.isOnDash ? String(localized: "เชื่อมต่อแล้ว") : network.message.isEmpty
                     ? String(localized: "เว้นรหัสว่างไว้ถ้าไม่เคยเปลี่ยน (\(DashWiFi.defaultPassword))") : network.message)
            }
        }
        .appListStyle()
        .navigationTitle("Wi-Fi รถ")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsScanner) {
            DashWiFiScannerView { code in
                ssid = code.ssid
                network.use(ssid: code.ssid, password: code.password)
            }
        }
    }
}
