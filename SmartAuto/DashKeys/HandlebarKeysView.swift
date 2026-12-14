import SwiftUI

/// Settings › Handlebar buttons: set up, test, remove; and whether the dash is reading them now.
struct HandlebarKeysView: View {
    @ObservedObject private var store = BikeDataStore.shared
    private var installed: Bool { store.profile.installed }
    private var hasDisplaySender: Bool {
        store.forwardedButtons.buttonSourceReady && store.forwardedButtons.acceptsSender(profile: store.profile.model)
            && store.forwardedButtons.buttonSourceModel == store.profile.model?.reportKey
    }
    private var unsupported: Bool {
        if hasDisplaySender { return false }
        if monitor.link == .connected(.ready) { return false }
        if monitor.link == .connected(.unsupported) { return true }
        guard let variant = store.profile.variant else { return false }
        return store.compatibility(of: variant) == .unsupported
    }
    @State private var surveyModel: DashModel?
    @State private var pairingModel: DashModel?
    @State private var choosingReport = false
    @State private var flow: HandlebarSetupEntry?
    @State private var confirmRemove = false
    @StateObject private var monitor = HandlebarKeysMonitor()
    @State private var mappingRevision = 0
    @State private var previewPad: HandlebarPad?
    private var pad: HandlebarPad { previewPad ?? HandlebarPad(model: store.profile.model) ?? .v1 }

    var body: some View {
        List {
            Section {
                VStack(spacing: 18) {
                    if let model = store.profile.model, let actualPad = HandlebarPad(model: model) {
                        Text(verbatim: model.id).font(.headline)
                        HandlebarPreview(pad: actualPad, paired: store.pairedButtons, showGuide: model.canPairButtons)
                            .frame(height: 235).id(actualPad)
                    } else {
                        Picker("แผงปุ่มตัวอย่าง", selection: Binding(get: { pad }, set: { previewPad = $0 })) {
                            Text("MOD / SET").tag(HandlebarPad.v1)
                            Text("จอย OK").tag(HandlebarPad.v2)
                            Text("OK · FUEL").tag(HandlebarPad.joystickFuel)
                            Text("150X").tag(HandlebarPad.x150)
                        }
                        .pickerStyle(.segmented)
                        HandlebarPreview(pad: pad, showGuide: true)
                            .frame(height: 235)
                            .id(pad)
                    }
                    if let source = store.forwardedButtons.buttonSourceModel {
                        if source != store.profile.model?.reportKey {
                            Label("รุ่นที่จอแจ้งไม่ตรงกับรถที่เลือก", systemImage: "exclamationmark.triangle")
                        } else if store.forwardedButtons.buttonSourceReady {
                            Label("จอพร้อมส่งปุ่ม", systemImage: "checkmark.circle")
                        } else if store.forwardedButtons.buttonSourceStatus == .unsupported {
                            Label("จอยังรับสัญญาณปุ่มไม่ได้", systemImage: "exclamationmark.triangle")
                        } else {
                            Label("รอจอพร้อมส่งปุ่ม", systemImage: "clock")
                        }
                    } else if let paired = store.pairedButtons {
                        Label("จับคู่ไว้ \(paired.bindings.count) ปุ่ม", systemImage: "link")
                    } else if store.profile.model?.canPairButtons == true && !installed {
                        Text(store.forwardedButtons.connected ? "เชื่อมต่อภาพแล้ว · ลองจับคู่ปุ่ม" : "เปิด CarPlay เพื่อจับคู่ปุ่ม")
                    } else {
                        StatusLine(installed: installed, link: monitor.link)
                    }
                    if let version = store.profile.senderVersion {
                        Text(verbatim: "zt_keyd v\(version)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let variant = store.profile.variant {
                        Text(verbatim: "\(variant.model.id) · Launcher \(variant.checksum.prefix(12))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if let model = store.profile.model, model.canPairButtons {
                Section {
                    Button("จับคู่ปุ่มแฮนด์กับ CarPlay") { pairingModel = model }
                } footer: {
                    Text("กดปุ่มเดิมสองครั้งตามคำแนะนำ แล้วเลือกหน้าที่ให้ปุ่มที่แอปรับสัญญาณได้")
                }
            }

            Section {
                Button("เก็บข้อมูลจอ") { choosingReport = true }
                    .confirmationDialog("เลือกรุ่นรถและแผงปุ่ม", isPresented: $choosingReport, titleVisibility: .visible) {
                        ForEach(DashModel.all) { model in
                            Button(model.id == "368G" ? "368G V1" : model.id) { surveyModel = model }
                        }
                    }
            } footer: {
                if unsupported {
                    Text("ตัวส่งปุ่มยังไม่รองรับจอนี้ ส่งผลตรวจให้ทีมพัฒนาได้")
                } else {
                    Text("ส่งผลตรวจให้ทีมเมื่อตั้งค่าปุ่มไม่ได้ เลือกรุ่นได้โดยไม่เปลี่ยนรถในโปรไฟล์")
                }
            }

            if installed || hasDisplaySender {
                if installed && !hasDisplaySender && (store.profile.needsUpdate || monitor.link == .connected(.unsupported)) {
                    Section {
                        Button("อัปเดตตัวส่งบนจอ") { flow = .setup }
                    } footer: {
                        Text("เพิ่มเลขไมล์ ลมยาง และไฟเตือน")
                    }
                }
                if store.pairedButtons == nil {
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
                }
                if installed {
                    Section {
                        Button("ทดสอบปุ่ม") { flow = .test }
                        Button("ถอนการติดตั้งและคืนค่าเดิม", role: .destructive) { confirmRemove = true }
                    }
                }
            } else {
                Section {
                    Button("ตั้งค่า") { flow = .setup }
                } footer: {
                    Text("อ่านอย่างเดียว ไม่แตะธีม ถอนออกได้")
                }
            }

            if store.pairedButtons == nil {
                Section {
                    NavigationLink("ทดสอบปุ่มผ่าน EasyConn") { ForwardedButtonsView(pad: pad) }
                } footer: {
                    Text("ทางเลือกสำหรับจอที่ส่งสัญญาณปุ่มมาเองขณะใช้ CarPlay")
                }
            }
        }
        .appListStyle()
        .navigationTitle("ปุ่มแฮนด์")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.generation) { await monitor.watch() }
        .task {
            // a dash report collected without internet goes out now
            if !DashReports.pending().isEmpty { await DashReports.sendPending() }
        }
        .fullScreenCover(item: $surveyModel) { DashSurveyView(model: $0) }
        .sheet(item: $pairingModel) { ButtonPairingView(model: $0) }
        .fullScreenCover(item: $flow) { entry in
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
        switch link {
        case .connected(.ready): return String(localized: "พร้อมใช้")
        case .connected(.unsupported): return String(localized: "ตัวส่งปุ่มยังไม่รองรับจอนี้")
        case .connected: return String(localized: "รอหน้าปัดเปิด")
        case .connecting, .offline:
            return installed ? String(localized: "ติดตั้งแล้ว · ต่อ Wi-Fi รถเพื่อใช้") : String(localized: "ยังไม่ได้ติดตั้งตัวส่งปุ่ม")
        }
    }

    private var color: Color {
        switch link {
        case .connected(.ready): return .green
        case .connected(.unsupported): return .orange
        default: return .secondary
        }
    }
}

/// Discover senders even on a fresh phone. Recheck the Wi-Fi before each new connection.
@MainActor
final class HandlebarKeysMonitor: ObservableObject {
    @Published private(set) var link: DashKeyClient.Link = .offline
    private var client: DashKeyClient?
    private var feed: BikeDataFeed?
    private var watchID = UUID()

    nonisolated init() {}

    func watch() async {
        stop()
        let id = UUID()
        watchID = id
        defer { if watchID == id { stop() } }
        while !Task.isCancelled && watchID == id {
            if client == nil {
                let current = await DashWiFi.currentSSID()
                let saved = UserDefaults.standard.string(forKey: CarPlayDash.ssidKey)
                let known = current.map { !$0.isEmpty && (DashWiFi.isDash($0) || $0 == saved) } ?? false
                guard !Task.isCancelled, watchID == id else { return }
                if known { connect() }
                else if current == nil, ReceiverConfiguration.wifiIPv4Address() != nil,
                        await DashWiFi.gatewayIsDash(), !Task.isCancelled, watchID == id {
                    connect()
                }
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
    }

    private func stop() {
        client?.stop()
        client = nil
        feed?.disconnect()
        feed = nil
        link = .offline
    }

    private func connect() {
        let client = DashKeyClient(reconnect: false)
        let feed = BikeDataFeed()
        client.onLink = { [weak self, weak client] link in
            guard let self, let client, self.client === client, feed.isCurrent else { return }
            if link == .offline { self.stop() }
            else { self.link = link }
        }
        client.onMessage = { [weak self, weak client] message in
            guard let self, let client, self.client === client else { return }
            feed.receive(message)
        }
        self.feed = feed
        client.start()
        self.client = client
    }
}
