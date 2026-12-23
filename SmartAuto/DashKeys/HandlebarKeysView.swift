import SwiftUI

/// Settings › Handlebar buttons: set up, test, remove; and whether the dash is reading them now.
struct HandlebarKeysView: View {
    @State private var installed = HandlebarKeys.isInstalled
    @State private var flow: HandlebarSetupEntry?
    @State private var confirmRemove = false
    @State private var showsCamera = false
    @State private var showsDashCarPlay = false
    @StateObject private var monitor = HandlebarKeysMonitor()
    @State private var mappingRevision = 0

    var body: some View {
        List {
            Section {
                VStack(spacing: 18) {
                    if let photo = HandlebarPhoto(model: DashModel.saved) {
                        HandlebarPicture(photo: photo)
                            .frame(height: 170)
                    } else {
                        HandlebarSwitch()
                            .scaleEffect(0.8)
                            .frame(height: 150)
                    }
                    StatusLine(installed: installed, link: monitor.link)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if installed {
                if monitor.needsUpdate {
                    Section {
                        Button("อัปเดตตัวส่งบนจอ") { flow = .setup }
                    }
                }
                Section {
                    ButtonLegend(buttons: DashModel.savedButtons, revision: mappingRevision)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                } header: {
                    Text("ใน CarPlay")
                }
                Section {
                    NavigationLink("ตั้งหน้าที่ของปุ่ม") {
                        HandlebarMappingView { mappingRevision += 1 }
                    }
                }
                Section {
                    Button("CarPlay บนจอรถ (BETA)") { showsDashCarPlay = true }
                    Button("กล้องหลังตอนเปิดไฟเลี้ยว (BETA)") { showsCamera = true }
                }
                Section {
                    Button("ทดสอบปุ่ม") { flow = .test }
                    Button("ถอนการติดตั้งและคืนค่าเดิม", role: .destructive) { confirmRemove = true }
                }
            } else {
                Section {
                    Button("ตั้งค่า") { flow = .setup }
                } footer: {
                    Text("อ่านอย่างเดียว ไม่แตะธีม ถอนออกได้")
                }
            }
        }
        .appListStyle()
        .navigationTitle("ปุ่มแฮนด์")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { monitor.watch(installed) }
        .task {
            await DashConfig.refresh()
            // a dash report collected without internet goes out now
            if !DashReports.pending().isEmpty { await DashReports.sendPending() }
        }
        .onDisappear { monitor.watch(false) }
        .fullScreenCover(item: $flow, onDismiss: {
            installed = HandlebarKeys.isInstalled
            monitor.watch(installed)
        }) { entry in
            HandlebarSetupView(entry: entry)
        }
        .fullScreenCover(isPresented: $showsCamera) { RearCameraView() }
        .fullScreenCover(isPresented: $showsDashCarPlay) { DashCarPlayView() }
        .confirmationDialog("ถอนตัวส่งปุ่มออกจากจอ?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("ถอนและคืนค่าเดิม", role: .destructive) { flow = .remove }
        } message: {
            Text("ต่อ Wi-Fi ของรถและเปิดกุญแจไว้ระหว่างถอน")
        }
    }
}

private struct StatusLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let installed: Bool
    let link: DashKeyClient.Link

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: link)
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        guard installed else { return String(localized: "ยังไม่ได้ติดตั้ง") }
        switch link {
        case .connected(.ready): return String(localized: "พร้อมใช้")
        case .connected(.unsupported): return String(localized: "ซอฟต์แวร์จอไม่รองรับ")
        case .connected: return String(localized: "รอหน้าปัดเปิด")
        case .connecting, .offline: return String(localized: "ติดตั้งแล้ว · ต่อ Wi-Fi รถเพื่อใช้")
        }
    }

    private var color: Color {
        guard installed else { return .secondary }
        switch link {
        case .connected(.ready): return .green
        case .connected(.unsupported): return .orange
        default: return .secondary
        }
    }
}

/// Listens to the dash only while the settings page shows it.
@MainActor
final class HandlebarKeysMonitor: ObservableObject {
    @Published private(set) var link: DashKeyClient.Link = .offline
    /// The installer should run again (DashKeyUpdateCheck).
    @Published private(set) var needsUpdate = false
    private var client: DashKeyClient?

    nonisolated init() {}

    func watch(_ on: Bool) {
        client?.stop()
        client = nil
        link = .offline
        guard on else { return }
        let client = DashKeyClient()
        let feed = BikeDataFeed()
        client.onLink = { [weak self] in self?.link = $0 }
        var check = DashKeyUpdateCheck()
        client.onMessage = { [weak self] message in
            check.receive(message)
            if self?.needsUpdate != check.needsUpdate { self?.needsUpdate = check.needsUpdate }
            feed.receive(message)
        }
        client.start()
        self.client = client
    }
}
