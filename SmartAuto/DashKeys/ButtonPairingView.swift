import SwiftUI

/// Pair on the active CarPlay link, independently of the opt-in report flow.
struct ButtonPairingView: View {
    let model: DashModel
    var onSave: () -> Void = {}
    @ObservedObject private var store = BikeDataStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var attempt: UUID?
    @State private var message: String?

    private var draft: ButtonPairing? {
        guard let attempt, attempt == store.forwardedButtons.testID else { return nil }
        return store.forwardedButtons.pairing
    }

    var body: some View {
        NavigationStack {
            List {
                if let draft {
                    if let prompt = draft.current {
                        step(draft, prompt: prompt)
                    } else {
                        review(draft)
                    }
                } else {
                    introduction
                }
            }
            .appListStyle()
            .navigationTitle("จับคู่ปุ่มแฮนด์")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { cancel(); dismiss() }
                }
            }
        }
        .onDisappear { cancel() }
        .onChange(of: scenePhase) { if $0 == .background { cancel() } }
        .onChange(of: store.forwardedButtons.testID) { id in
            if let attempt, id != attempt {
                self.attempt = nil
                message = String(localized: "การเชื่อมต่อเปลี่ยนไป ยังไม่ได้บันทึกการจับคู่")
            }
        }
        .onChange(of: store.generation) { _ in cancel(); dismiss() }
        .task(id: draft?.index) {
            guard let attempt, draft?.current != nil else { return }
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            guard self.attempt == attempt else { return }
            cancel()
            message = String(localized: "หมดเวลาจับคู่ ลองอีกครั้งขณะจอดรถและภาพ CarPlay ยังขึ้นจอ")
        }
    }

    @ViewBuilder private var introduction: some View {
        Section {
            Text(verbatim: model.id).font(.headline)
            if let message { Text(message).foregroundStyle(.orange) }
            if !store.forwardedButtons.connected {
                Label("เปิด CarPlay ให้ภาพขึ้นจอรถก่อน", systemImage: "wifi.slash")
            } else {
                Label("จอดรถก่อนเริ่ม แล้วกดปุ่มตามคำแนะนำทีละปุ่ม", systemImage: "hand.tap")
            }
            Button("เริ่มจับคู่") {
                guard store.profile.model == model, store.forwardedButtons.testID == nil else { return }
                store.forwardedButtons.startPairing(for: model)
                attempt = store.forwardedButtons.testID
                message = nil
            }
            .disabled(!store.forwardedButtons.connected || store.forwardedButtons.testID != nil || store.profile.model != model)
        } footer: {
            Text("ต้องได้รับสัญญาณจากจอหรือจากตัวส่งที่พร้อมใช้งาน ขณะจับคู่แอปจะพักคำสั่ง CarPlay แต่ปุ่มยังควบคุมเมนูรถได้")
        }
        if let saved = store.pairedButtons {
            Section("ปุ่มที่บันทึกไว้") {
                ForEach(saved.bindings, id: \.prompt) { binding in
                    actionPicker(binding) { store.setPairedAction($0, for: binding.prompt) }
                }
                Button("เลิกใช้ชุดนี้และกลับไปใช้ค่าเดิม", role: .destructive) { store.resetPairing() }
            }
        }
    }

    private func actionPicker(_ item: PairedButtons.Binding, set: @escaping (HandlebarAction) -> Void) -> some View {
        Picker(item.prompt.pairingTitle, selection: Binding(get: { item.action }, set: set)) {
            ForEach(HandlebarAction.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private func step(_ draft: ButtonPairing, prompt: DashButtonTrial.Prompt) -> some View {
        Section {
            ProgressView(value: Double(draft.index + 1), total: Double(draft.prompts.count))
            let tip = draft.stage == .listening ? prompt.instruction : prompt.pairingTitle
            if let pad = HandlebarPad(model: model) {
                HandlebarGuide(pad: pad, button: prompt.highlight, text: tip)
                    .frame(height: 220)
            } else {
                Label(tip, systemImage: "hand.tap").font(.headline)
            }
            switch draft.stage {
            case .listening:
                Text("รอสัญญาณครั้งแรก")
            case .first:
                Label("ได้รับสัญญาณแล้ว ปล่อยปุ่มก่อน", systemImage: "checkmark.circle")
                Button("พร้อมกดซ้ำ") { change { $0.confirmAgain() } }
            case .confirming:
                Text("กดปุ่มเดิมอีกครั้งเพื่อยืนยัน").font(.headline)
            case .matched:
                Label("ได้รับสัญญาณตรงกันทั้งสองครั้ง", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button("ใช้ปุ่มนี้") { change { $0.advance(skip: false) } }
            case .different:
                Text("ได้รับสัญญาณต่างกัน ลองกดปุ่มเดิมด้วยจังหวะเดียวกัน").foregroundStyle(.orange)
            case .duplicate:
                Text("ปุ่มนี้จับคู่ไปแล้ว ลองปุ่มอื่นหรือข้ามขั้นนี้").foregroundStyle(.orange)
            case .finished: EmptyView()
            }
            if draft.stage != .listening {
                Button("ลองปุ่มนี้ใหม่") { change { $0.retry() } }
            }
            Button("ข้ามปุ่มนี้") { change { $0.advance(skip: true) } }
        } header: {
            Text("ปุ่มที่ \(draft.index + 1) จาก \(draft.prompts.count) · \(model.id)")
        } footer: {
            Text("หากกดแล้วไม่มีสัญญาณ ให้ข้ามปุ่มนั้น แอปจะบันทึกเฉพาะปุ่มที่ยืนยันได้")
        }
    }

    @ViewBuilder private func review(_ draft: ButtonPairing) -> some View {
        if draft.result == nil {
            Section {
                Label("ยังจับคู่ปุ่มไม่ได้", systemImage: "exclamationmark.triangle")
                Text("ตรวจว่าภาพ CarPlay ยังขึ้นจอ หากจอไม่ส่งปุ่ม แอปจะรับคำสั่งไม่ได้ ค่าที่เคยบันทึกไว้จะยังอยู่")
                Button("กลับไปเริ่มใหม่") { cancel() }
            }
        } else {
            Section {
                ForEach(Array(draft.bindings.enumerated()), id: \.offset) { index, item in
                    actionPicker(item) { action in change { $0.setAction(action, at: index) } }
                }
                Button(store.canPersistButtons ? "บันทึกสำหรับรถคันนี้" : "ใช้ชั่วคราวในแอป") {
                    guard let attempt, store.savePairing(attempt) else { return }
                    self.attempt = nil
                    dismiss()
                    onSave()
                }
                .disabled(draft.bindings.allSatisfy { $0.action == .none })
            } header: {
                Text("เลือกหน้าที่ของปุ่ม")
            } footer: {
                Text("เมื่อบันทึก แอปจะใช้เฉพาะปุ่มที่จับคู่ในชุดนี้แทนการตั้งค่าปุ่มเดิม เลิกใช้ชุดนี้ได้ในหน้าจับคู่")
            }
        }
    }

    private func change(_ update: (inout ButtonPairing) -> Void) {
        if let attempt { store.forwardedButtons.changePairing(attempt, update) }
    }

    private func cancel() {
        if let attempt, attempt == store.forwardedButtons.testID { store.forwardedButtons.finish() }
        attempt = nil
    }
}
