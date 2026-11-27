import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The dash tab: real CarPlay from this iPhone on the ZONTES dash (CarPlayDash).
struct CarPlayTabView: View {
    @ObservedObject var carPlay: CarPlayDash
    @StateObject private var launcher = BroadcastLauncher()
    @State private var showsCarPlay = false
    @State private var importsIdentity = false
    @AppStorage(CarPlayDash.passthroughKey) private var passthrough = false
    @AppStorage(CarPlayDash.audioKey) private var audio = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    statusPanel
                    setupPanel
                    optionsPanel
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
            .fileImporter(isPresented: $importsIdentity, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case let .success(urls) = result { carPlay.importIdentity(urls) }
            }
            .onAppear { if carPlay.ssid.isEmpty { carPlay.detectWiFi() } }
            .onChange(of: carPlay.phase) { phase in
                // The picture is there: show it full screen, where it can be touched.
                if phase == .running { showsCarPlay = true }
            }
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
                        Label(carPlay.isRunning ? "หยุด CarPlay" : "เริ่ม CarPlay",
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
                AppSectionTitle(title: "ตั้งค่า")
                if !carPlay.hasIdentity {
                    HStack(alignment: .top, spacing: 12) {
                        if carPlay.isInitializingIdentity {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        Text(carPlay.identityMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !carPlay.isInitializingIdentity {
                        Button { importsIdentity = true } label: {
                            Label("นำเข้าไฟล์เชื่อมต่อ", systemImage: "square.and.arrow.down")
                        }
                        .disabled(carPlay.isRunning)
                    }
                    Divider()
                }
                HStack {
                    TextField("ชื่อ Wi-Fi ของรถ (ZT_…)", text: $carPlay.ssid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button { carPlay.detectWiFi() } label: { Image(systemName: "wifi") }
                        .buttonStyle(.bordered)
                }
                .disabled(carPlay.isRunning)
                SecureField("รหัส Wi-Fi ของรถ (เว้นว่างถ้าไม่มี)", text: $carPlay.password)
                    .disabled(carPlay.isRunning)
                Text("CarPlay ของ iPhone ใช้ Wi-Fi วงเดียวกับจอรถ ต้องต่อ Wi-Fi ของรถก่อนกดเริ่ม")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var optionsPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                AppSectionTitle(title: "การส่งภาพ")
                Toggle("เสียงผ่าน CarPlay", isOn: $audio)
                Divider()
                Toggle("ส่งภาพ CarPlay ตรง ไม่แปลง", isOn: $passthrough)
                Text(passthrough
                     ? "เบาเครื่องกว่า แต่จอรถบางรุ่นอาจไม่แสดงภาพ ถ้าจอดำให้ปิดตัวเลือกนี้"
                     : "ปรับภาพให้เหมาะกับจอรถ แสดงผลได้เสถียรกว่า")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .disabled(carPlay.isRunning)
        }
    }

    private var toolsPanel: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 0) {
                AppSectionTitle(title: "เครื่องมือ").padding(.bottom, 8)
                Button { launcher.launch() } label: { toolRow("แชร์หน้าจอ", symbol: "rectangle.on.rectangle") }
                    .buttonStyle(.plain)
                    .disabled(carPlay.isRunning)
                    .background(BroadcastPickerHost(launcher: launcher).frame(width: 1, height: 1))
                Divider().padding(.leading, 40)
                NavigationLink { DashcamView() } label: { toolRow("กล้องรถ", symbol: "video") }
                Divider().padding(.leading, 40)
                NavigationLink { LegacyToolsView() } label: { toolRow("ตั้งค่าจอและ log", symbol: "slider.horizontal.3") }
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
            if carPlay.isInitializingIdentity { return "กำลังเตรียมการ…" }
            return carPlay.hasIdentity ? "พร้อมเริ่ม" : "ยังไม่พร้อมใช้งาน"
        case let .starting(text): return text
        case .running: return "CarPlay ทำงานอยู่"
        case let .failed(text): return text
        }
    }

    private var dashText: String {
        switch carPlay.dashState {
        case .streaming: return "แสดงบนจอรถ"
        case .reconnecting, .failed: return carPlay.dashMessage.isEmpty ? "ต่อจอรถไม่ได้" : carPlay.dashMessage
        default: return carPlay.dashMessage.isEmpty ? "กำลังหาจอรถ" : carPlay.dashMessage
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
            CarPlaySurfaceView(surface: carPlay.surface)
                .aspectRatio(1280.0 / 528.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 14) {
                control(.home)
                control(.back)
                control(.siri)
                control(.playPause)
                Spacer(minLength: 8)
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .bold))
                        .frame(width: 44, height: 44)
                        .background(Color(white: 0.18), in: Circle())
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 10)
            .foregroundStyle(.white)
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { OrientationLock.set(.landscape, rotateTo: .landscapeRight) }
        .onDisappear { OrientationLock.set(.portrait, rotateTo: .portrait) }
        .onChange(of: carPlay.isRunning) { running in if !running { dismiss() } }
    }

    private func control(_ control: CarPlayControl) -> some View {
        Button { carPlay.press(control) } label: {
            Image(systemName: control.symbol)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Color(white: 0.18), in: Circle())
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
