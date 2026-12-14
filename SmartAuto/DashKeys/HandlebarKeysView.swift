import SwiftUI

/// Settings › Handlebar buttons: set up, test, remove; and whether the dash is reading them now.
struct HandlebarKeysView: View {
    @ObservedObject private var store = BikeDataStore.shared
    @Environment(\.scenePhase) private var scenePhase
    private var installed: Bool { store.profile.installed }
    private struct PreviewKey: Equatable {
        let generation: UUID
        let model: String?
        let carPlay: Bool
        let active: Bool
    }
    private var previewKey: PreviewKey {
        PreviewKey(generation: store.generation, model: store.profile.modelID,
                   carPlay: store.forwardedButtons.connected, active: scenePhase == .active)
    }
    private var hasDisplaySender: Bool {
        store.forwardedButtons.buttonSourceReady && store.forwardedButtons.acceptsSender(profile: store.profile.model)
            && store.forwardedButtons.buttonSourceModel == store.profile.model?.reportKey
    }
    private var isV1: Bool { store.profile.model?.is368GV1 == true }
    private var usingV1EasyConn: Bool { isV1 && store.pairedButtons != nil }
    private var pairingAvailable: Bool { store.profile.model?.canPairButtons == true && !isV1 }
    private var needsPairing: Bool {
        guard hasDisplaySender, let saved = store.pairedButtons, let layout = saved.controlLayout else { return false }
        return layout != store.forwardedButtons.controlLayout
    }
    @State private var pairingModel: DashModel?
    @State private var choosingBike = false
    @State private var flow: HandlebarSetupEntry?
    @State private var confirmRemove = false
    @StateObject private var monitor = HandlebarKeysMonitor()
    @State private var mappingRevision = 0

    private func configure(_ model: DashModel) {
        store.chooseModel(model)
        if model.canPairButtons { pairingModel = model }
        else { flow = .setup }
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 18) {
                    if let model = store.profile.model, let actualPad = HandlebarPad(model: model) {
                        Text(verbatim: isV1 ? "368G V1" : model.id).font(.headline)
                        HandlebarPreview(pad: actualPad, paired: needsPairing ? nil : store.pairedButtons, showGuide: pairingAvailable, model: model)
                            .frame(height: 235).id(actualPad)
                    } else {
                        Label("เลือกรุ่นรถเพื่อดูปุ่มที่ต้องกด", systemImage: "motorcycle")
                    }
                    if let model = store.profile.model {
                        if let source = store.forwardedButtons.buttonSourceModel, source != model.reportKey {
                            Label("รุ่นรถที่เลือกไม่ตรงกับจอ", systemImage: "exclamationmark.triangle")
                        } else if needsPairing {
                            Label("จอเปลี่ยนรูปแบบปุ่ม กรุณาตั้งค่าใหม่", systemImage: "exclamationmark.triangle")
                        } else if usingV1EasyConn {
                            Label("กำลังใช้ชุดปุ่ม EasyConn", systemImage: "checkmark.circle")
                        } else if let paired = store.pairedButtons {
                            Label("บันทึกไว้ \(paired.bindings.count) ปุ่ม", systemImage: "link")
                        } else if pairingAvailable {
                            if store.forwardedButtons.awaitingLegacyKey(for: model) {
                                Text(model == .g368ETC ? "จอดรถแล้วกดกลางจอย OK เพื่อทดสอบ" : "จอดรถแล้วกด MODE หรือ SET สั้น ๆ เพื่อทดสอบ")
                            } else if store.forwardedButtons.directReady(for: model) {
                                Label("รับข้อมูลผ่าน Wi-Fi รถ", systemImage: "wifi")
                            } else if store.forwardedButtons.connected {
                                Text("จอดรถก่อนเริ่มตั้งค่าปุ่ม")
                            } else {
                                Text("ยังไม่พบตัวส่งปุ่ม ต่อ Wi-Fi รถ หรือเปิด CarPlay")
                            }
                        } else if hasDisplaySender || store.forwardedButtons.buttonSourceStatus == .ready {
                            Label("จอพร้อมส่งปุ่ม", systemImage: "checkmark.circle")
                        } else {
                            StatusLine(installed: installed, link: store.forwardedButtons.connected
                                       ? .connected(store.forwardedButtons.buttonSourceStatus) : monitor.link)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if let model = store.profile.model, store.forwardedButtons.connected || store.forwardedButtons.directReady(for: model) {
                Section {
                    LiveButtonReadout(reading: store.forwardedButtons.live, model: model)
                }
            }

            if isV1, let model = store.profile.model {
                Section {
                    Button(usingV1EasyConn ? "ตั้งค่าปุ่ม EasyConn" : "ทดลองปุ่มผ่าน EasyConn") {
                        pairingModel = model
                    }
                    if usingV1EasyConn {
                        Button("กลับไปใช้ปุ่มแบบเดิม") { store.resetPairing() }
                            .disabled(store.forwardedButtons.testID != nil)
                    }
                } footer: {
                    if usingV1EasyConn {
                        Text("ใช้เฉพาะปุ่มที่สอนผ่าน EasyConn กลับไปใช้ค่าเดิมได้โดยไม่ต้องติดตั้งใหม่")
                    } else {
                        Text("เปิด CarPlay แล้วลอง MOD และ SET แอปจะแยกสัญญาณจากตัวส่งเดิมและคงค่าเดิมไว้จนกว่าจะบันทึก")
                    }
                }
            }

            if isV1 && !installed && !hasDisplaySender && !usingV1EasyConn {
                Section {
                    Button("ตั้งค่าตัวส่งเดิมของ 368G V1") { flow = .setup }
                }
            } else if !isV1 && (pairingAvailable || (!installed && !hasDisplaySender) || store.profile.model == nil) {
                Section {
                    Button("ตั้งค่าปุ่มแฮนด์") {
                        if let model = store.profile.model { configure(model) }
                        else { choosingBike = true }
                    }
                } footer: {
                    if pairingAvailable {
                        Text("เลือกปุ่มที่ต้องการ กดยืนยันสองครั้ง แล้วตั้งหน้าที่ใน CarPlay แอปเก็บการตั้งค่าไว้ใน iPhone เครื่องนี้")
                    }
                }
            }

            if installed || hasDisplaySender {
                if !pairingAvailable && installed && !hasDisplaySender && (store.profile.needsUpdate || monitor.link == .connected(.unsupported)) {
                    Section {
                        Button("อัปเดตตัวส่งบนจอ") { flow = .setup }
                    } footer: {
                        Text("เพิ่มเลขไมล์ ลมยาง และไฟเตือน")
                    }
                }
                if !pairingAvailable && !usingV1EasyConn && store.profile.model != nil {
                    Section {
                        ButtonLegend(revision: mappingRevision)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    } header: {
                        Text("ใน CarPlay")
                    }
                    Section {
                        NavigationLink("ตั้งค่าปุ่มแฮนด์") {
                            HandlebarMappingView { mappingRevision += 1 }
                        }
                    }
                }
                if installed {
                    Section {
                        if !pairingAvailable && !usingV1EasyConn {
                            Button("ทดสอบปุ่ม") { flow = .test }
                        }
                        Button("ถอนการติดตั้งและคืนค่าเดิม", role: .destructive) { confirmRemove = true }
                    }
                }
            }

            Section {
                if !installed && store.profile.model != nil {
                    Button("เปลี่ยนรุ่นรถ") { choosingBike = true }
                }
                if store.profile.forwardedActions != nil && store.pairedButtons == nil {
                    Button("คืนค่าปุ่มเดิม", role: .destructive) { store.resetForwardedActions() }
                        .disabled(store.forwardedButtons.testID != nil)
                }
            }
        }
        .confirmationDialog("เลือกรุ่นรถ", isPresented: $choosingBike, titleVisibility: .visible) {
            ForEach(DashModel.all) { model in
                Button(model.id == "368G" ? "368G V1" : model.id) { configure(model) }
            }
        }
        .appListStyle()
        .navigationTitle("ปุ่มแฮนด์")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: previewKey) {
            guard previewKey.active else { return }
            await monitor.watch(preview: true)
        }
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

    func watch(preview: Bool = false) async {
        stop()
        let id = UUID()
        watchID = id
        let store = BikeDataStore.shared
        if preview { store.forwardedButtons.beginPreview(id) }
        defer {
            if watchID == id { stop() }
            if preview { store.forwardedButtons.endPreview(id) }
        }
        while !Task.isCancelled && watchID == id {
            // CarPlay has a subscription already. Never capture the same callback twice.
            if client == nil && !(preview && store.forwardedButtons.connected) {
                let current = await DashWiFi.currentSSID()
                let saved = UserDefaults.standard.string(forKey: CarPlayDash.ssidKey)
                let known = current.map { !$0.isEmpty && (DashWiFi.isDash($0) || $0 == saved) } ?? false
                guard !Task.isCancelled, watchID == id else { return }
                if known { connect(previewID: preview ? id : nil) }
                else if current == nil, ReceiverConfiguration.wifiIPv4Address() != nil,
                        await DashWiFi.gatewayIsDash(), !Task.isCancelled, watchID == id {
                    connect(previewID: preview ? id : nil)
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

    private func connect(previewID: UUID?) {
        let store = BikeDataStore.shared
        if let previewID, store.forwardedButtons.connected || store.forwardedButtons.previewID != previewID { return }
        let client = DashKeyClient(reconnect: false, allowButtons: previewID != nil)
        let feed = BikeDataFeed()
        client.onLink = { [weak self, weak client] link in
            guard let self, let client, self.client === client, feed.isCurrent else { return }
            if link == .offline {
                if let previewID, previewID == store.forwardedButtons.previewID, !store.forwardedButtons.connected {
                    store.forwardedButtons.clearSource()
                }
                self.stop()
            } else { self.link = link }
        }
        client.onRejectedButton = { [weak self, weak client] signal in
            guard let self, let client, self.client === client, feed.isCurrent,
                  let previewID, store.forwardedButtons.previewID == previewID,
                  !store.forwardedButtons.connected else { return }
            store.observeButton(signal)
        }
        client.onMessage = { [weak self, weak client] message in
            guard let self, let client, self.client === client, feed.isCurrent else { return }
            if let previewID {
                guard store.forwardedButtons.previewID == previewID, !store.forwardedButtons.connected else { return }
                store.receivePreview(message, id: previewID)
            }
            feed.receive(message)
        }
        self.feed = feed
        client.start()
        self.client = client
    }
}
