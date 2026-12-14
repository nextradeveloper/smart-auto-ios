import SwiftUI

/// Showing an unassigned byte never creates a binding. Keep it distinct from decoded presses.
struct LiveButtonReadout: View {
    let reading: LiveButtonReading
    var model: DashModel?

    private var label: String {
        switch reading.last {
        case .easyConn(let code, let type):
            let gesture = ForwardedButton(code: code, type: type)?.gesture.title ?? String(localized: "ยังไม่รองรับจังหวะนี้")
            return "EasyConn · \(LiveButtonReading.hex(code)) · \(gesture)"
        case .named(let key):
            let name = key.button == .mod && model?.usesModeAndSet == true ? "MODE" : key.button.displayName
            return "Wi-Fi · \(name) · \(title(key.press))"
        case .control(let code, let press):
            return "\(LiveButtonReading.hex(Int(code))) · \(title(press))"
        case nil:
            return reading.lastByte == nil ? String(localized: "รอการกดปุ่ม") : String(localized: "ยังไม่ทราบชื่อปุ่ม")
        }
    }

    private func title(_ press: HandlebarKey.Press) -> String {
        press == .short ? String(localized: "กดสั้น") : String(localized: "กดค้าง")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("ปุ่มล่าสุด", systemImage: "waveform")
                Spacer()
                if reading.last == nil && reading.sampleCount > 0 {
                    Text("รับค่า \(reading.sampleCount) ครั้ง").monospacedDigit()
                } else if reading.count > 0 {
                    Text("รับแล้ว \(reading.count) ครั้ง").monospacedDigit()
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Text(label).font(.headline.monospacedDigit())
            if let byte = reading.lastNonzeroByte ?? reading.lastByte {
                Text("รหัสจากจอ \(LiveButtonReading.hex(Int(byte)))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if reading.unreadable {
                Text("ได้รับข้อความที่ยังใช้สั่งงานไม่ได้").font(.footnote).foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Use the active CarPlay link or a ready, matching display sender on the vehicle's Wi-Fi.
struct ButtonPairingView: View {
    let model: DashModel
    @ObservedObject private var store = BikeDataStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var attempt: UUID?
    @State private var message: String?
    @State private var signalDelayed = false

    private var draft: ButtonPairing? {
        guard let attempt, attempt == store.forwardedButtons.testID else { return nil }
        return store.forwardedButtons.pairing
    }

    var body: some View {
        NavigationStack {
            List {
                if model.is368GV1, let draft {
                    Section {
                        Label("EasyConn รับปุ่ม \(draft.projectionClicks) ครั้ง", systemImage: "waveform")
                        Text("ตัวส่งผ่าน Wi-Fi รับปุ่ม \(draft.senderClicks) ครั้ง")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if draft == nil && store.forwardedButtons.canStartPairing(for: model) {
                    Section { LiveButtonReadout(reading: store.forwardedButtons.live, model: model) }
                }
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
            .navigationTitle(model.is368GV1 ? "368G V1 · EasyConn" : "ตั้งค่าปุ่มแฮนด์")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { cancel(); dismiss() }
                }
            }
        }
        .onDisappear { cancel() }
        .onChange(of: scenePhase) { if $0 != .active { cancel() } }
        .onChange(of: store.forwardedButtons.testID) { id in
            if let attempt, id != attempt {
                self.attempt = nil
                message = String(localized: "การเชื่อมต่อเปลี่ยนไป ยังไม่ได้บันทึกการจับคู่")
            }
        }
        .onChange(of: store.generation) { _ in cancel(); dismiss() }
        .task(id: draft?.stage == .listening ? draft?.current : nil) {
            signalDelayed = false
            guard draft?.stage == .listening else { return }
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            signalDelayed = true
        }
        .task(id: draft?.current) {
            guard let attempt, draft?.current != nil else { return }
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            guard self.attempt == attempt else { return }
            cancel()
            message = String(localized: "หมดเวลาจับคู่ จอดรถแล้วตรวจการเชื่อมต่อก่อนลองอีกครั้ง")
        }
    }

    @ViewBuilder private var introduction: some View {
        Section {
            Text(verbatim: model.is368GV1 ? "368G V1 · MOD / SET" : model.id).font(.headline)
            if let message { Text(message).foregroundStyle(.orange) }
            if model.is368GV1 && !store.forwardedButtons.connected {
                Label("เปิด CarPlay ให้ภาพขึ้นจอรถก่อนเริ่มทดลอง EasyConn", systemImage: "car")
            } else if model.is368GV1 {
                Label("จอดรถแล้วลอง MOD และ SET ทีละปุ่ม แอปจะใช้เฉพาะการกดสั้นที่ได้รับผ่าน EasyConn", systemImage: "hand.tap")
            } else if store.forwardedButtons.awaitingLegacyKey(for: model) {
                Label(model == .g368ETC ? "จอดรถแล้วกดกลางจอย OK สั้น ๆ" : "จอดรถแล้วกด MODE หรือ SET สั้น ๆ", systemImage: "hand.tap")
            } else if !store.forwardedButtons.canStartPairing(for: model) {
                Label("ต่อ Wi-Fi ของรถ ถ้ายังไม่พบปุ่มให้เปิด CarPlay", systemImage: "wifi.slash")
            } else if model.usesModeAndSet {
                Label("จอดรถแล้วกดสั้น ๆ ตามภาพ ใช้ MODE เลื่อนรายการและ SET เลือก เปลี่ยนหน้าที่ได้ก่อนบันทึก", systemImage: "hand.tap")
            } else {
                Label("จอดรถก่อนเริ่ม แล้วเลือกปุ่มที่ต้องการสอน", systemImage: "hand.tap")
            }
            Button(store.pairedButtons == nil ? "เริ่มสอนปุ่ม" : "สอนปุ่มใหม่") {
                guard store.profile.model == model, store.forwardedButtons.testID == nil else { return }
                store.forwardedButtons.startPairing(for: model)
                attempt = store.forwardedButtons.testID
                message = nil
            }
            .disabled(!store.forwardedButtons.canStartPairing(for: model) || store.forwardedButtons.testID != nil || store.profile.model != model)
        } footer: {
            Text("เก็บการตั้งค่าใน iPhone เท่านั้น ระหว่างสอนปุ่มแอปจะไม่สั่ง CarPlay แต่ปุ่มยังควบคุมเมนูรถได้")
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
        Picker(item.prompt.pairingTitle(for: model), selection: Binding(get: { item.action }, set: set)) {
            ForEach(HandlebarAction.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
    }

    private func guidance(_ stage: ButtonPairing.Stage, prompt: DashButtonTrial.Prompt) -> String {
        switch stage {
        case .listening, .confirming: return prompt.instruction(for: model)
        case .first: return String(localized: "ปล่อยปุ่ม แล้วแตะพร้อมกดซ้ำ")
        case .matched: return String(localized: "ยืนยัน \(prompt.pairingTitle(for: model)) แล้ว")
        default: return prompt.pairingTitle(for: model)
        }
    }

    @ViewBuilder
    private func step(_ draft: ButtonPairing, prompt: DashButtonTrial.Prompt) -> some View {
        Section {
            if draft.remaining.count > 1 {
                Picker("ปุ่มที่จะสอน", selection: Binding(get: { prompt }, set: { target in
                    change { $0.choose(target) }
                })) {
                    ForEach(draft.remaining, id: \.self) { item in
                        Text(item.pairingTitle(for: model)).tag(item)
                    }
                }
                .pickerStyle(.menu)
            }
            ProgressView(value: Double(draft.bindings.count), total: Double(draft.prompts.count))
            if draft.prompts == [.ok] {
                Text("ตัวส่งเดิมรองรับเฉพาะปุ่มกลาง OK").font(.footnote).foregroundStyle(.secondary)
            }
            let tip = guidance(draft.stage, prompt: prompt)
            if let pad = HandlebarPad(model: model) {
                HandlebarGuide(pad: pad, button: prompt.highlight, text: tip)
                    .frame(height: 220)
            } else {
                Label(tip, systemImage: "hand.tap").font(.headline)
            }
            switch draft.stage {
            case .listening:
                if let hint = draft.hint {
                    Label(hint.title, systemImage: "info.circle").foregroundStyle(.orange)
                } else if signalDelayed && model.is368GV1 && draft.projectionClicks == 0 && draft.senderClicks > 0 {
                    Label("พบปุ่มจากตัวส่งเดิมเท่านั้น", systemImage: "info.circle").foregroundStyle(.orange)
                    Text("ยังไม่มีปุ่มผ่าน EasyConn ปิดการทดลองได้เลย การตั้งค่าเดิมยังอยู่")
                        .font(.subheadline)
                } else if signalDelayed {
                    Label("ยังไม่ได้รับปุ่มนี้", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text(draft.remaining.count > 1
                         ? "กดสั้น ๆ แล้วปล่อย ถ้ายังเงียบ ลองเลือกปุ่มอื่น แอปจำได้เฉพาะปุ่มที่จอส่งมา"
                         : "กดสั้น ๆ แล้วปล่อย แอปจำได้เฉพาะปุ่มที่จอส่งมา")
                        .font(.subheadline)
                } else {
                    Text("รอสัญญาณครั้งแรก")
                }
                if signalDelayed && draft.bindings.isEmpty {
                    Button("หยุดโดยไม่บันทึก") { cancel() }
                }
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
                Text("ปุ่มนี้จับคู่ไปแล้ว ลองกดปุ่มอื่น").foregroundStyle(.orange)
            case .finished: EmptyView()
            }
            if draft.stage != .listening {
                Button("ลองปุ่มนี้ใหม่") { change { $0.retry() } }
            }
            if !draft.bindings.isEmpty && draft.stage != .finished {
                Button("ตั้งหน้าที่เฉพาะ \(draft.bindings.count) ปุ่มที่ยืนยันแล้ว") {
                    change { $0.reviewBindings() }
                }
            }
        } header: {
            Text("\(model.id) · ยืนยันแล้ว \(draft.bindings.count) จาก \(draft.prompts.count) ปุ่ม")
        } footer: {
            Text("แอปจะบันทึกเฉพาะปุ่มที่กดยืนยันตรงกันสองครั้ง")
        }
    }

    @ViewBuilder private func review(_ draft: ButtonPairing) -> some View {
        if draft.result == nil {
            Section {
                Label("ยังจับคู่ปุ่มไม่ได้", systemImage: "exclamationmark.triangle")
                Text("แอปยังไม่ได้รับสัญญาณที่ยืนยันได้ ค่าที่เคยบันทึกไว้จะยังอยู่")
                Button("กลับไปเริ่มใหม่") { cancel() }
            }
        } else {
            Section {
                if let item = draft.previewBinding {
                    Label("\(item.prompt.pairingTitle(for: model)) → \(item.action.title)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if draft.previewInput != nil {
                    Text("ยังไม่ได้ตั้งค่าปุ่มนี้")
                } else {
                    Text("ลองกดปุ่มที่สอนเพื่อดูคำสั่งก่อนบันทึก")
                }
            } header: {
                Text("ลองปุ่มโดยไม่สั่ง CarPlay")
            }
            Section {
                ForEach(Array(draft.bindings.enumerated()), id: \.offset) { index, item in
                    actionPicker(item) { action in change { $0.setAction(action, at: index) } }
                }
                Button(store.canPersistButtons ? "บันทึกสำหรับรถคันนี้" : "ใช้ชั่วคราวในแอป") {
                    guard let attempt, store.savePairing(attempt) else { return }
                    self.attempt = nil
                    dismiss()
                }
                .disabled(draft.bindings.allSatisfy { $0.action == .none })
            } header: {
                Text("เลือกหน้าที่ของปุ่ม")
            } footer: {
                if model.is368GV1 {
                    Text("เมื่อบันทึก แอปจะใช้เฉพาะปุ่ม EasyConn ที่สอนไว้ ตัวส่งเดิมยังอยู่บนจอหากเคยติดตั้งไว้ เลือก “กลับไปใช้ปุ่มแบบเดิม” ได้ที่หน้าปุ่มแฮนด์")
                } else {
                    Text("เมื่อบันทึก แอปจะใช้เฉพาะปุ่มที่จับคู่ในชุดนี้แทนการตั้งค่าปุ่มเดิม เลิกใช้ชุดนี้ได้ในหน้าจับคู่")
                }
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
