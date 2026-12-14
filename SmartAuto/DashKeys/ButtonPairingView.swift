import SwiftUI

/// Showing an unassigned byte never creates a binding. Keep it distinct from decoded presses.
struct LiveButtonReadout: View {
    let reading: LiveButtonReading

    private var label: String {
        switch reading.last {
        case .easyConn(let code, let type):
            let gesture = ForwardedButton(code: code, type: type)?.gesture.title ?? String(localized: "ยังไม่รองรับจังหวะนี้")
            return "\(LiveButtonReading.hex(code)) · \(gesture)"
        case .named(let key):
            return "\(key.button.displayName) · \(title(key.press))"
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
    @State private var askingToContinue = false
    @State private var survey: DashSurvey?

    private var draft: ButtonPairing? {
        guard let attempt, attempt == store.forwardedButtons.testID else { return nil }
        return store.forwardedButtons.pairing
    }

    var body: some View {
        if let survey {
            DashSurveyView(started: survey)
        } else {
            setup
        }
    }

    private var setup: some View {
        NavigationStack {
            List {
                if store.forwardedButtons.canStartPairing(for: model) {
                    Section { LiveButtonReadout(reading: store.forwardedButtons.live) }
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
            .navigationTitle("ตั้งค่าปุ่มแฮนด์")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { cancel(); dismiss() }
                }
            }
        }
        .alert("ช่วยลองปุ่มที่เหลือต่อไหม", isPresented: $askingToContinue) {
            Button("กดปุ่มแรกแล้ว · ลองต่อ") { continueTesting() }
            Button("กลับไปตั้งค่า", role: .cancel) {}
        } message: {
            Text("ไม่ต้องกดปุ่มแรกซ้ำ เมื่อกดครบและแตะเก็บและส่ง แอปจะส่งผลลองปุ่มตั้งแต่ปุ่มแรก เวอร์ชันระบบ ส่วนของโปรแกรมหน้าปัดและผลเชื่อมต่อให้ทีม Smart Auto คุณยกเลิกได้")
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
        .task(id: draft?.stage == .listening ? draft?.index : nil) {
            signalDelayed = false
            guard draft?.stage == .listening else { return }
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            signalDelayed = true
        }
        .task(id: draft?.index) {
            guard let attempt, draft?.current != nil else { return }
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            guard self.attempt == attempt else { return }
            cancel()
            message = String(localized: "หมดเวลาจับคู่ จอดรถแล้วตรวจการเชื่อมต่อก่อนลองอีกครั้ง")
        }
    }

    @ViewBuilder private var introduction: some View {
        Section {
            Text(verbatim: model.id).font(.headline)
            if let message { Text(message).foregroundStyle(.orange) }
            if !store.forwardedButtons.canStartPairing(for: model) {
                Label("ต่อ Wi-Fi ของรถ ถ้ายังไม่พบปุ่มให้เปิด CarPlay", systemImage: "wifi.slash")
            } else {
                Label("จอดรถก่อนเริ่ม แล้วกดปุ่มตามคำแนะนำทีละปุ่ม", systemImage: "hand.tap")
            }
            Button(store.pairedButtons == nil ? "เริ่มสอนปุ่ม" : "สอนปุ่มใหม่") {
                guard store.profile.model == model, store.forwardedButtons.testID == nil else { return }
                store.forwardedButtons.startPairing(for: model)
                attempt = store.forwardedButtons.testID
                message = nil
            }
            .disabled(!store.forwardedButtons.canStartPairing(for: model) || store.forwardedButtons.testID != nil || store.profile.model != model)
        } footer: {
            Text("กดแล้วปล่อยตามภาพ ปุ่มยังควบคุมเมนูรถได้ ผลการลองปุ่มอยู่ในเครื่องจนกว่าคุณจะเลือกส่ง")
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

    private func guidance(_ stage: ButtonPairing.Stage, prompt: DashButtonTrial.Prompt) -> String {
        switch stage {
        case .listening: return prompt.instruction
        case .confirming: return prompt.instruction
        case .first: return String(localized: "ปล่อยปุ่ม แล้วแตะพร้อมกดซ้ำ")
        case .matched: return String(localized: "ยืนยัน \(prompt.pairingTitle) แล้ว")
        default: return prompt.pairingTitle
        }
    }

    @ViewBuilder
    private func step(_ draft: ButtonPairing, prompt: DashButtonTrial.Prompt) -> some View {
        Section {
            ProgressView(value: Double(draft.index + 1), total: Double(draft.prompts.count))
            let tip = guidance(draft.stage, prompt: prompt)
            if let pad = HandlebarPad(model: model) {
                HandlebarGuide(pad: pad, button: prompt.highlight, text: tip)
                    .frame(height: 220)
            } else {
                Label(tip, systemImage: "hand.tap").font(.headline)
            }
            switch draft.stage {
            case .listening:
                if signalDelayed && store.forwardedButtons.canContinueTrial {
                    Button("กดแล้ว แต่แอปไม่รู้จักปุ่ม") { askingToContinue = true }
                        .buttonStyle(.borderedProminent)
                } else {
                    Text(signalDelayed ? "ยังไม่พบปุ่ม ลองกดสั้น ๆ แล้วปล่อย" : "รอสัญญาณครั้งแรก")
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
                Text("ปุ่มนี้จับคู่ไปแล้ว ลองปุ่มอื่นหรือข้ามขั้นนี้").foregroundStyle(.orange)
            case .finished: EmptyView()
            }
            if draft.stage != .listening {
                Button("ลองปุ่มนี้ใหม่") { change { $0.retry() } }
            }
            if !store.forwardedButtons.canContinueTrial || signalDelayed {
                Button("ข้ามปุ่มนี้") { change { $0.advance(skip: true) } }
            }
        } header: {
            Text("ปุ่มที่ \(draft.index + 1) จาก \(draft.prompts.count) · \(model.id)")
        } footer: {
            Text("แอปจะบันทึกเฉพาะปุ่มที่กดยืนยันตรงกันสองครั้ง")
        }
    }

    @ViewBuilder private func review(_ draft: ButtonPairing) -> some View {
        if draft.result == nil {
            Section {
                Label("ยังจับคู่ปุ่มไม่ได้", systemImage: "exclamationmark.triangle")
                Text("แอปยังไม่ได้รับสัญญาณที่ยืนยันได้ ค่าที่เคยบันทึกไว้จะยังอยู่ หากต้องการส่งผลตรวจ ให้ไปที่ปุ่มแฮนด์ › กดปุ่มแล้วไม่มีสัญญาณ")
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
                }
                .disabled(draft.bindings.allSatisfy { $0.action == .none })
            } header: {
                Text("เลือกหน้าที่ของปุ่ม")
            } footer: {
                Text("เมื่อบันทึก แอปจะใช้เฉพาะปุ่มที่จับคู่ในชุดนี้แทนการตั้งค่าปุ่มเดิม เลิกใช้ชุดนี้ได้ในหน้าจับคู่")
            }
        }
    }

    private func continueTesting() {
        guard let attempt, scenePhase == .active else { return }
        let next = DashSurvey(model: model)
        next.begin(continuing: attempt)
        guard next.phase == .testing else { return }
        self.attempt = nil
        survey = next
    }

    private func change(_ update: (inout ButtonPairing) -> Void) {
        if let attempt { store.forwardedButtons.changePairing(attempt, update) }
    }

    private func cancel() {
        if let attempt, attempt == store.forwardedButtons.testID { store.forwardedButtons.finish() }
        attempt = nil
    }
}
