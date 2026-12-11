import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The dash tab: real CarPlay from this iPhone on the ZONTES dash (CarPlayDash).
struct CarPlayTabView: View {
    @ObservedObject var carPlay: CarPlayDash
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var launcher = BroadcastLauncher()
    @State private var showsCarPlay = false
    @State private var showsWiFiScanner = false
    @AppStorage(CarPlayDash.passthroughKey) private var passthrough = false
    @AppStorage(CarPlayDash.audioKey) private var audio = true
    @AppStorage(CarPlayDash.pipKey) private var pictureInPicture = CarPlayDash.defaultPiP
    @AppStorage(CarPlayDash.rhdKey) private var rightHandDrive = false
    @AppStorage(CarPlayDash.bottomBarKey) private var bottomStatusBar = false
    @AppStorage(CarPlayVehicleButton.enabledKey) private var vehicleButton = true
    @AppStorage(CarPlayDash.appearanceKey) private var appearance = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    statusPanel
                    setupPanel
                    dashExtrasPanel
                    AppSupportSection()
                    optionsPanel
                    displayPanel
                    toolsPanel
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle("จอรถ")
            .fullScreenCover(isPresented: $showsCarPlay) {
                CarPlayScreen(carPlay: carPlay)
            }
            .sheet(isPresented: $showsWiFiScanner) {
                DashWiFiScannerView { code in carPlay.useScanned(code) }
            }
            .onAppear { if carPlay.ssid.isEmpty { carPlay.detectWiFi() } }
            .onChange(of: carPlay.phase) { phase in
                // The picture is there: show it full screen, where it can be touched.
                if phase == .running { showsCarPlay = true }
            }
            // Follow the phone's day/night while CarPlay runs (appearance setting 0).
            .onChange(of: colorScheme) { scheme in carPlay.applyAppearance(systemDark: scheme == .dark) }
            .onChange(of: appearance) { _ in carPlay.applyAppearance(systemDark: colorScheme == .dark) }
        }
    }

    // MARK: Panels

    private var statusPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    AppRowIcon(symbol: "car.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CarPlay บนจอรถ").font(.headline)
                        Text(phaseText).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Spacer(minLength: 8)
                }
                if carPlay.isRunning {
                    HStack(spacing: 10) {
                        Circle().fill(dashColor).frame(width: 9, height: 9)
                        Text(dashText).font(.subheadline.weight(.medium))
                        Spacer(minLength: 8)
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        carPlay.isRunning ? carPlay.stop() : carPlay.start()
                    } label: {
                        Label(carPlay.isRunning ? String(localized: "หยุด CarPlay") : String(localized: "เริ่ม CarPlay"),
                              systemImage: carPlay.isRunning ? "stop.fill" : "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(carPlay.isRunning ? .red : .accentColor)
                    .disabled(!carPlay.isRunning && !carPlay.hasIdentity)
                    if carPlay.phase == .running {
                        Button { showsCarPlay = true } label: {
                            Label("เปิดหน้า CarPlay", systemImage: "arrow.up.left.and.arrow.down.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
            }
        }
    }

    private var setupPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                AppSectionTitle(title: String(localized: "ตั้งค่า"))
                if carPlay.isInitializingIdentity {
                    HStack(alignment: .top, spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text("กำลังเตรียมการ…").font(.footnote).foregroundStyle(.secondary)
                    }
                    Divider()
                }
                HStack(spacing: 12) {
                    AppRowIcon(symbol: "wifi")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wi-Fi ของรถ").font(.subheadline.weight(.medium))
                        Text(carPlay.ssid.isEmpty ? String(localized: "แอปต่อให้เองเมื่อกดเริ่ม CarPlay") : carPlay.ssid)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if carPlay.isJoiningWiFi { ProgressView().controlSize(.small) }
                }
                if !carPlay.wifiMessage.isEmpty {
                    Text(carPlay.wifiMessage)
                        .font(.footnote.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(String(localized: "ไม่ต้องตั้งค่าอะไร: กด \"เริ่ม CarPlay\" แอปจะต่อ Wi-Fi ของรถ (ZT_…) ให้เอง ถ้า Wi-Fi รถชื่ออื่น ให้ต่อใน ตั้งค่า iPhone ครั้งเดียว (รหัส \(String(describing: DashWiFi.defaultPassword))) แอปจะจำได้เอง ครั้งแรก iOS จะถาม ให้กด \"เข้าร่วม\" ครั้งต่อไป iPhone ต่อเองและ CarPlay เริ่มอัตโนมัติ"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("ตั้งค่า Wi-Fi เอง (ถ้าเคยเปลี่ยนรหัสจอรถ)") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            TextField("ชื่อ Wi-Fi ของรถ (เช่น ZT_…)", text: $carPlay.ssid)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button { carPlay.detectWiFi() } label: { Image(systemName: "wifi") }
                                .buttonStyle(.bordered)
                        }
                        SecureField("รหัส Wi-Fi ของรถ", text: $carPlay.password)
                        HStack(spacing: 10) {
                            Button { showsWiFiScanner = true } label: {
                                Label("สแกน QR", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            Button { carPlay.connectWiFi() } label: {
                                Label("ต่อ Wi-Fi", systemImage: "wifi").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        Text(String(localized: "รหัสเริ่มต้นของจอรถคือ \(String(describing: DashWiFi.defaultPassword)) ถ้าเปลี่ยนไว้ ให้ใส่รหัสใหม่แล้วกด \"ต่อ Wi-Fi\" ครั้งเดียว แอปจะจำไว้"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline)
                .disabled(carPlay.isRunning || carPlay.isJoiningWiFi)
            }
        }
    }

    /// What the small program on the dash adds: the handlebar buttons in CarPlay, and the
    /// odometer, tyres and the rest read from the dash.
    private var dashExtrasPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 0) {
                AppSectionTitle(title: String(localized: "ปุ่มแฮนด์และข้อมูลรถ")).padding(.bottom, 8)
                NavigationLink { HandlebarKeysView() } label: {
                    toolRow(String(localized: "ปุ่มแฮนด์คุม CarPlay (BETA)"), symbol: "dpad")
                }
                Divider().padding(.leading, 40)
                NavigationLink { BikeDataView() } label: {
                    toolRow(String(localized: "ลมยางและข้อมูลรถ"), symbol: "gauge")
                }
            }
        }
    }

    private var optionsPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                AppSectionTitle(title: String(localized: "การส่งภาพ"))
                Toggle("เสียงผ่าน CarPlay", isOn: $audio)
                Divider()
                Toggle("ส่งภาพ CarPlay ตรง ไม่แปลง", isOn: $passthrough)
                Text(passthrough
                     ? String(localized: "เบาเครื่องกว่า แต่จอรถบางรุ่นอาจไม่แสดงภาพ ถ้าจอดำให้ปิดตัวเลือกนี้")
                     : String(localized: "ปรับภาพให้เหมาะกับจอรถ แสดงผลได้เสถียรกว่า"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .disabled(carPlay.isRunning)
        }
    }

    private var displayPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                AppSectionTitle(title: String(localized: "การแสดงผลและปุ่มรถ"))
                Picker("โหมดกลางวัน/กลางคืน", selection: $appearance) {
                    Text("ตามเครื่อง").tag(0)
                    Text("กลางวัน").tag(1)
                    Text("กลางคืน").tag(2)
                }
                .pickerStyle(.segmented)
                Divider()
                Toggle("ภาพต่อเนื่อง (PiP) ตอนล็อกจอ", isOn: $pictureInPicture)
                Text("คง CarPlay ไว้บนหน้าล็อกเครื่องเมื่อออกจากหน้า CarPlay")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                Toggle("ปุ่มรถบนหน้า CarPlay", isOn: $vehicleButton)
                Text("ปุ่มไอคอนรถบนหน้าแรกของ CarPlay แตะเพื่อกลับออกจากหน้า CarPlay (มีผลเมื่อเริ่มใหม่)")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                Text("ตำแหน่งแถบเมนู CarPlay").font(.subheadline.weight(.medium))
                BarPositionCarousel(selection: barPosition)
            }
            .disabled(carPlay.isRunning)
        }
    }

    private enum BarPosition: String, CaseIterable {
        case left, right, bottom

        var title: LocalizedStringKey {
            switch self {
            case .left: "ซ้าย"
            case .right: "ขวา"
            case .bottom: "ล่าง"
            }
        }

        var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

        func adjacent(_ step: Int) -> Self {
            let positions = Self.allCases
            return positions[(index + step + positions.count) % positions.count]
        }
    }

    private var barPosition: Binding<BarPosition> {
        Binding {
            if bottomStatusBar { return .bottom }
            return rightHandDrive ? .right : .left
        } set: { position in
            if position != .bottom { rightHandDrive = position == .right }
            bottomStatusBar = position == .bottom
        }
    }

    private struct BarPositionCarousel: View {
        @Binding var selection: BarPosition
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @GestureState private var drag: CGFloat = 0

        var body: some View {
            VStack(spacing: 3) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let spacing = width * 0.34
                    let progress = reduceMotion ? 0 : Double(drag / max(spacing, 1))

                    ZStack {
                        ForEach(BarPosition.allCases, id: \.self) { position in
                            let angle = (Double(position.index - selection.index) + progress) * (2 * .pi / 3)
                            let offset = sin(angle)
                            let depth = (cos(angle) + 1) / 2

                            Button { selection = position } label: {
                                Image(decorative: "carplay-menu-\(position.rawValue)")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: width * 0.57)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .scaleEffect(CGFloat(0.72 + 0.28 * depth))
                            .rotation3DEffect(.degrees(reduceMotion ? 0 : -19 * offset),
                                              axis: (x: 0, y: 1, z: 0), perspective: 0.4)
                            .brightness(-0.12 * (1 - depth))
                            .opacity(0.67 + 0.33 * depth)
                            .offset(x: CGFloat(offset) * spacing, y: CGFloat(1 - depth) * 7)
                            .zIndex(depth)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12)
                            .updating($drag) { value, state, _ in
                                let movement = value.translation
                                guard isEnabled, abs(movement.width) > abs(movement.height) else { return }
                                let limit = spacing * 0.8
                                state = min(max(movement.width, -limit), limit)
                            }
                            .onEnded { value in
                                let movement = value.translation
                                guard isEnabled, abs(movement.width) > abs(movement.height) else { return }
                                let projected = value.predictedEndTranslation.width
                                guard abs(movement.width) >= 30 || abs(projected) >= 60 else { return }
                                selection = selection.adjacent(movement.width < 0 ? 1 : -1)
                            }
                    )
                }
                .aspectRatio(2.55, contentMode: .fit)

                Text(selection.title).font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: 360)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: selection)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("ตำแหน่งแถบเมนู CarPlay")
            .accessibilityValue(Text(selection.title))
            .accessibilityAdjustableAction { direction in
                guard isEnabled else { return }
                switch direction {
                case .increment: selection = selection.adjacent(1)
                case .decrement: selection = selection.adjacent(-1)
                @unknown default: break
                }
            }
        }
    }

    private var toolsPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 0) {
                AppSectionTitle(title: String(localized: "เครื่องมือ")).padding(.bottom, 8)
                Button { launcher.launch() } label: { toolRow(String(localized: "แชร์หน้าจอ"), symbol: "rectangle.on.rectangle") }
                    .buttonStyle(.plain)
                    .disabled(carPlay.isRunning)
                    .background(BroadcastPickerHost(launcher: launcher).frame(width: 1, height: 1))
                Divider().padding(.leading, 40)
                NavigationLink { DashcamView() } label: { toolRow(String(localized: "กล้องรถ"), symbol: "video") }
                Divider().padding(.leading, 40)
                NavigationLink { LegacyToolsView() } label: { toolRow(String(localized: "ตั้งค่าจอและ log"), symbol: "slider.horizontal.3") }
            }
        }
    }

    private func toolRow(_ title: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            AppRowIcon(symbol: symbol)
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    // MARK: Text

    private var phaseText: String {
        switch carPlay.phase {
        case .idle:
            if carPlay.isInitializingIdentity { return String(localized: "กำลังเตรียมการ…") }
            return carPlay.hasIdentity ? String(localized: "พร้อมเริ่ม") : String(localized: "ยังไม่พร้อมใช้งาน")
        case let .starting(text): return text
        case .running: return String(localized: "CarPlay ทำงานอยู่")
        case let .failed(text): return text
        }
    }

    private var dashText: String {
        switch carPlay.dashState {
        case .streaming: return String(localized: "แสดงบนจอรถ")
        case .reconnecting, .failed: return carPlay.dashMessage.isEmpty ? String(localized: "ต่อจอรถไม่ได้") : carPlay.dashMessage
        default: return carPlay.dashMessage.isEmpty ? String(localized: "กำลังหาจอรถ") : carPlay.dashMessage
        }
    }

    private var dashColor: Color {
        switch carPlay.dashState {
        case .streaming: return .green
        case .reconnecting, .failed: return .red
        default: return .orange
        }
    }
}

/// CarPlay full screen and landscape, like the dash: touch it here, buttons along the side.
private struct CarPlayScreen: View {
    @ObservedObject var carPlay: CarPlayDash
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 0) {
            // The whole picture takes touches: swipe, drag and tap control CarPlay here, since the
            // dash has no touch screen. Two fingers pinch and rotate (CarPlay Maps).
            CarPlaySurfaceView(surface: carPlay.surface)
                .aspectRatio(1280.0 / 528.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            controlBar
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { OrientationLock.set(.landscape, rotateTo: .landscapeRight) }
        .onDisappear { OrientationLock.set(.portrait, rotateTo: .portrait) }
        .onChange(of: carPlay.isRunning) { running in if !running { dismiss() } }
        // Tapping the vehicle button on the CarPlay home screen leaves the full-screen view.
        .onChange(of: carPlay.exitFullscreenRequests) { _ in dismiss() }
    }

    /// The control panel along the side, like CarWithin's bar: exit and PiP on top, then the CarPlay
    /// knob and media/phone keys. The dash mirrors the picture; these keys act for both.
    private var controlBar: some View {
        VStack(spacing: 12) {
            iconButton("chevron.down", tint: Color(white: 0.26)) { dismiss() }
            iconButton("pip.enter", tint: Color(white: 0.26)) { carPlay.startPictureInPicture() }
            Divider().frame(width: 28).overlay(Color.white.opacity(0.2))
            control(.home)
            control(.back)
            control(.siri)
            HStack(spacing: 10) {
                control(.previous, size: 36)
                control(.playPause, size: 36)
                control(.next, size: 36)
            }
            control(.hookSwitch, tint: Color.green.opacity(0.85))
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .foregroundStyle(.white)
    }

    private func control(_ control: CarPlayControl, size: CGFloat = 44, tint: Color = Color(white: 0.18)) -> some View {
        iconButton(control.symbol, size: size, tint: tint) { carPlay.press(control) }
    }

    private func iconButton(_ symbol: String, size: CGFloat = 44, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .frame(width: size, height: size)
                .background(tint, in: Circle())
        }
    }
}

/// Hosts CarPlayDash's one H264Surface; it is only ever shown here.
private struct CarPlaySurfaceView: UIViewRepresentable {
    let surface: H264Surface

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .black
        surface.removeFromSuperview()
        surface.frame = host.bounds
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(surface)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        for view in uiView.subviews { view.removeFromSuperview() }
    }
}
