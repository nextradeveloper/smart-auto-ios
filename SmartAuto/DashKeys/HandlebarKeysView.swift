import SwiftUI

/// Settings › Handlebar buttons: set up, test, remove; and whether the dash is reading them now.
struct HandlebarKeysView: View {
    @State private var installed = HandlebarKeys.isInstalled
    @State private var flow: HandlebarSetupEntry?
    @State private var confirmRemove = false
    @StateObject private var monitor = HandlebarKeysMonitor()
    @State private var mappingRevision = 0

    var body: some View {
        List {
            Section {
                VStack(spacing: 18) {
                    HandlebarSwitch()
                        .scaleEffect(0.8)
                        .frame(height: 150)
                    StatusLine(installed: installed, link: monitor.link)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if installed {
                if monitor.needsUpdate {
                    Section {
                        Button("อัปเดตตัวส่งปุ่มและข้อมูลบนจอ") { flow = .setup }
                    } footer: {
                        Text("รุ่นใหม่ส่งเลขไมล์ ลมยาง และข้อมูลรถจากจอมาที่แอป และบอกได้ว่าจออยู่หน้าตั้งค่า ปุ่มจะได้ไม่สั่ง CarPlay ระหว่างนั้น")
                    }
                }
                Section {
                    ButtonLegend(revision: mappingRevision)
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
                    Button("ทดสอบปุ่ม") { flow = .test }
                    Button("ถอนการติดตั้งและคืนค่าเดิม", role: .destructive) { confirmRemove = true }
                }
            } else {
                Section {
                    Button("ตั้งค่า") { flow = .setup }
                } footer: {
                    Text("จอรุ่นนี้ไม่ส่งปุ่ม MOD/SET ออกมาเอง แอปจะติดตั้งตัวส่งปุ่มขนาดเล็กลงจอ ซึ่งอ่านปุ่มอย่างเดียว ไม่แก้ไฟล์ของจอหรือธีม สำรองข้อมูลก่อนทุกครั้งและถอนออกได้")
                }
            }
        }
        .appListStyle()
        .navigationTitle("ปุ่มแฮนด์")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { monitor.watch(installed) }
        .task {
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
        .confirmationDialog("ถอนตัวส่งปุ่มออกจากจอ?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("ถอนและคืนค่าเดิม", role: .destructive) { flow = .remove }
        } message: {
            Text("ต่อ Wi-Fi ของรถและเปิดกุญแจไว้ระหว่างถอน")
        }
    }
}

private struct StatusLine: View {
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
        .animation(.easeInOut(duration: 0.2), value: link)
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        guard installed else { return String(localized: "ยังไม่ได้ติดตั้ง") }
        switch link {
        case .connected(.ready): return String(localized: "จออ่านปุ่มอยู่ พร้อมใช้กับ CarPlay")
        case .connected(.unsupported): return String(localized: "จออ่านปุ่มไม่ได้ ซอฟต์แวร์จออาจถูกอัปเดต")
        case .connected: return String(localized: "รอหน้าปัดเปิดเสร็จ")
        case .connecting, .offline: return String(localized: "ติดตั้งแล้ว ใช้ได้เมื่อต่อ Wi-Fi ของรถ")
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
    /// The dash runs an older zt_keyd than the app carries.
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
        client.onMessage = { [weak self] message in
            if case let .hello(version) = message { self?.needsUpdate = version < DashKeyClient.currentVersion }
            feed.receive(message)
        }
        client.start()
        self.client = client
    }
}
