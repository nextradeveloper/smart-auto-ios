import SwiftUI

/// A button actually forwarded by the dash over EasyConn. The same physical switch
/// can send different codes on different bikes. Never infer a mapping from the model.
struct ForwardedButton: Identifiable, Equatable {
    let code: Int
    let type: Int
    var id: String { "\(code).\(type)" }

    init?(code: Int, type: Int) {
        guard (1...65535).contains(code), (2...4).contains(type) else { return nil }
        self.code = code
        self.type = type
    }

    var gesture: HandlebarGesture {
        switch type {
        case 3: .double
        case 4: .long
        default: .short
        }
    }

    var defaultAction: HandlebarAction {
        guard let control = CarPlayControl(dashKey: code, press: type) else { return .none }
        return HandlebarAction.allCases.first { $0.control == control } ?? .none
    }
}

/// Capture lasts for one explicit test on the current EasyConn link.
struct ForwardedButtonSession {
    let connected: Bool
    private(set) var testID: UUID?
    private(set) var buttons: [ForwardedButton] = []
    private(set) var presses = 0
    private(set) var tested = false
    private(set) var surveySignal: ((DashButtonTrial.Signal) -> Void)?

    init(connected: Bool = false) { self.connected = connected }

    mutating func begin(surveySignal: ((DashButtonTrial.Signal) -> Void)? = nil) {
        guard connected else { return }
        testID = UUID()
        self.surveySignal = surveySignal
        buttons = []
        presses = 0
        tested = true
    }

    mutating func capture(_ button: ForwardedButton) {
        guard testID != nil else { return }
        presses += 1
        buttons.removeAll { $0 == button }
        buttons.insert(button, at: 0)
        if buttons.count > 32 { buttons.removeLast() }
    }

    mutating func finish() {
        surveySignal = nil
        testID = nil
    }
}

struct ForwardedButtonsView: View {
    let pad: HandlebarPad
    @ObservedObject private var store = BikeDataStore.shared
    @Environment(\.scenePhase) private var scenePhase
    private var session: ForwardedButtonSession { store.forwardedButtons }

    var body: some View {
        List {
            Section {
                let testing = session.testID != nil
                let target: HandlebarKey.Button = pad == .v2 ? .ok : (session.presses.isMultiple(of: 2) ? .mod : .set)
                HandlebarGuide(pad: pad, button: testing ? target : nil,
                               text: testing ? (target == .ok ? String(localized: "กดกลางจอย OK สั้น ๆ")
                                                           : String(localized: "กด \(target.rawValue) สั้น ๆ"))
                                 : (!session.connected ? String(localized: "เปิด CarPlay ให้ภาพขึ้นจอรถ")
                                     : session.buttons.isEmpty ? String(localized: "จอดรถแล้วแตะเริ่มทดสอบ")
                                     : String(localized: "เลือกหน้าที่ของปุ่มที่ตรวจพบด้านล่าง")))
                    .frame(height: 240)
                    .listRowBackground(Color.clear)
            }
            Section {
                if !session.connected {
                    Label("รอการเชื่อมต่อจอรถ", systemImage: "wifi.slash")
                    Text("เริ่ม CarPlay ให้ภาพขึ้นจอรถ แล้วกลับมาหน้านี้")
                } else if session.testID != nil {
                    Label("ลองกดปุ่มที่แฮนด์ทีละปุ่ม", systemImage: "dot.radiowaves.left.and.right")
                    Text("รับสัญญาณแล้ว \(session.presses) ครั้ง")
                    Button("จบการทดสอบ") { finish() }
                } else {
                    if session.tested && session.presses == 0 {
                        Text("ยังไม่ได้รับสัญญาณ จอบางรุ่นใช้ปุ่มกับเมนูของรถเอง ลองอีกครั้งขณะที่จอแสดง CarPlay")
                    }
                    Button(session.tested ? "ทดสอบอีกครั้ง" : "เริ่มทดสอบ 30 วินาที") {
                        store.forwardedButtons.begin()
                        EventLog.record("DASH", "EasyConn button test started model=\(store.profile.model?.reportKey ?? "unknown")")
                    }
                }
            } footer: {
                Text("ทดสอบขณะจอดรถ แอปจะพักคำสั่งปุ่มแฮนด์ใน CarPlay ระหว่างทดสอบ ปุ่มยังสั่งงานเมนูรถได้ตามปกติ")
            }

            if !session.buttons.isEmpty {
                Section {
                    ForEach(session.buttons) { button in
                        Picker(selection: Binding(
                            get: { store.action(for: button) },
                            set: { store.setAction($0, for: button) }
                        )) {
                            ForEach(HandlebarAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        } label: {
                            Text("ปุ่ม \(String(button.code)) · \(button.gesture.title)")
                        }
                        .pickerStyle(.menu)
                        .disabled(session.testID != nil)
                    }
                } header: {
                    Text("สัญญาณล่าสุดอยู่ด้านบน")
                } footer: {
                    Text("เมื่อจบการทดสอบ แตะเพื่อเลือกหน้าที่ของแต่ละปุ่มสำหรับรถคันนี้")
                }
            }
            if store.profile.forwardedActions != nil && session.testID == nil {
                Button("คืนค่าปุ่มที่จอส่งมาเป็นค่าเริ่มต้น") { store.resetForwardedActions() }
            }
        }
        .appListStyle()
        .navigationTitle("ปุ่มที่จอส่งมา")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: session.testID) {
            guard let id = session.testID else { return }
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
            if store.forwardedButtons.testID == id { finish() }
        }
        .onChange(of: scenePhase) { if $0 != .active { finish() } }
        .onDisappear { finish() }
    }

    private func finish() {
        guard session.testID != nil else { return }
        EventLog.record("DASH", "EasyConn button test finished presses=\(session.presses) distinct=\(session.buttons.count)")
        store.forwardedButtons.finish()
    }
}
