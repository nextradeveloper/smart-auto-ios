import AVKit
import SwiftUI
import UIKit

/// The bike receives video only. Leave the active audio session and the choice of
/// helmet to iOS, even when another app is playing music or giving directions.
struct DashAudioOutput: View {
    var body: some View {
        HStack(spacing: 12) {
            Text("ต่อหูฟังหรืออินเตอร์คอมกับ iPhone แล้วแตะไอคอนเพื่อเลือก")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            AudioPicker()
                .frame(width: 48, height: 48)
                .accessibilityLabel("เลือกอุปกรณ์เสียง")
        }
    }

    private struct AudioPicker: UIViewRepresentable {
        func makeUIView(context: Context) -> AVRoutePickerView {
            let picker = AVRoutePickerView()
            picker.prioritizesVideoDevices = false
            picker.tintColor = .label
            picker.activeTintColor = .systemBlue
            return picker
        }

        func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
    }
}

/// Settings › Handlebar buttons › CarPlay on the dash: one button installs it and shows a test
/// picture, one question; then the way to the first connection, ticked off as the dash goes it.
/// Looks like the handlebar set-up.
struct DashCarPlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = DashCarPlaySetup()
    @ObservedObject private var network = DashNetwork.shared
    @State private var confirmForget = false
    @State private var confirmRemove = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if !model.isWorking {
                    Button("ปิด") { dismiss() }
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.phase == .connecting { more }
            }
            .frame(height: 44)

            Spacer(minLength: 8)
            hero.frame(height: isOnTheWay ? 110 : 180)

            VStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, isOnTheWay ? 16 : 24)
            .padding(.horizontal, 8)
            .id(title)

            if !steps.isEmpty {
                StepList(steps: steps).padding(.top, 24)
            }
            Spacer(minLength: 16)
            VStack(spacing: 4) { buttons }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: model.phase)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: model.stage)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.steps)
        .keepsScreenOn("dash carplay")
        .onAppear { model.open() }
        .onDisappear { model.close() }
        .onChange(of: model.phase) { phase in
            switch phase {
            case .removed: UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed: UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
            }
        }
        .onChange(of: model.stage) { stage in
            if stage == .showing { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
        .confirmationDialog("เปลี่ยน iPhone?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("ลืม iPhone เครื่องเดิม", role: .destructive) { model.forgetPhone() }
        }
        .confirmationDialog("ถอน CarPlay ออกจากจอ?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("ถอนและคืนค่าเดิม", role: .destructive) { model.remove() }
        }
        .preferredColorScheme(.dark)
    }

    private var more: some View {
        Menu {
            if model.knowsPhone {
                Button { confirmForget = true } label: { Label("เปลี่ยน iPhone", systemImage: "iphone") }
            }
            Button(role: .destructive) { confirmRemove = true } label: {
                Label("ถอน CarPlay ออกจากจอ", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 22))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("เพิ่มเติม")
    }

    /// The dash answers, and is on its way to CarPlay: the steps are what matters.
    private var isOnTheWay: Bool {
        guard model.phase == .connecting else { return false }
        switch model.stage {
        case nil, .problem, .stopped, .showing: return false
        default: return true
        }
    }

    private var steps: [HandlebarKeysSetup.Step] {
        if isOnTheWay, let stage = model.stage { return DashCarPlay.steps(at: stage, newPhone: model.isNewPhone) }
        if case .failed = model.phase { return model.steps }
        return model.isWorking ? model.steps : []
    }

    /// The rider's eyes belong on the dash now.
    private var isShowing: Bool { model.phase == .installing && model.activeStep == "show" }

    // MARK: The picture

    @ViewBuilder
    private var hero: some View {
        switch model.phase {
        case .intro, .asking: picture("car.fill")
        case .installing, .finishing, .forgetting, .removing: WorkRing(progress: model.progress, symbol: symbol)
        case .connecting:
            switch model.stage {
            case .showing: DoneMark()
            case .problem, .stopped: ProblemMark()
            case nil: picture("wifi")
            case .openPage, .starting: picture("car.fill", size: 56)
            default: picture("iphone", size: 56)
            }
        case .removed: DoneMark()
        case .failed: ProblemMark()
        }
    }

    private func picture(_ name: String, size: CGFloat = 72) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(AppTheme.accent)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch model.activeStep {
        case "connect": "wifi"
        case "keys", "upload": "arrow.up"
        case "check": "checkmark.shield"
        case "show": "car"
        case "install": "arrow.down.to.line"
        case "forget": "iphone"
        case "remove": "arrow.uturn.backward"
        default: "ellipsis"
        }
    }

    // MARK: Words

    private var title: String {
        switch model.phase {
        case .intro:
            DashCarPlay.isInstalled ? String(localized: "CarPlay บนจอมีรุ่นใหม่") : String(localized: "CarPlay บนจอรถ (BETA)")
        case .installing: isShowing ? String(localized: "ดูที่จอรถ") : String(localized: "กำลังติดตั้ง")
        case .asking: String(localized: "เห็นภาพทดสอบ และยังเห็นความเร็วไหม")
        case .finishing: String(localized: "กำลังติดตั้ง")
        case .connecting: stageTitle
        case .forgetting: String(localized: "กำลังเปลี่ยน iPhone")
        case .removing: String(localized: "กำลังคืนค่าเดิม")
        case .removed: String(localized: "คืนค่าเดิมแล้ว")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch model.phase {
        case .intro:
            DashCarPlay.isInstalled ? String(localized: "อัปเดตแล้วเชื่อมต่อได้เลย")
                : String(localized: "ภาพทดสอบจะขึ้นจอ 8 วินาทีก่อน แล้วค่อยติดตั้ง")
        case .installing: isShowing ? String(localized: "รอสักครู่ ภาพจะขึ้นกลางจอ") : String(localized: "เปิดกุญแจค้างไว้")
        case .asking: String(localized: "ไม่แน่ใจ กดดูอีกครั้ง")
        case .connecting: stageMessage
        case .finishing, .forgetting, .removing: String(localized: "เปิดกุญแจค้างไว้")
        case .removed: String(localized: "จอกลับเป็นเหมือนเดิม")
        case let .failed(reason): reason
        }
    }

    /// What to do now.
    private var stageTitle: String {
        switch model.stage {
        case nil: String(localized: "กำลังเชื่อมต่อจอ")
        case .openPage: String(localized: "เปิดหน้า Connection บนจอ")
        case .choose: String(localized: "เลือก ZONTES บน iPhone")
        case .calling: String(localized: "กำลังเชื่อมต่อ iPhone")
        case .pair: String(localized: "กดจับคู่บน iPhone")
        case .allow:
            model.isNewPhone ? String(localized: "กดใช้ CarPlay บน iPhone") : String(localized: "กำลังเชื่อมต่อ iPhone")
        case .starting: String(localized: "กำลังเปิด CarPlay")
        case .showing: String(localized: "CarPlay ขึ้นจอแล้ว")
        case let .problem(word) where word.hasSuffix("REFUSED"): String(localized: "iPhone ไม่ตอบรับ")
        case .problem("NO_PICTURE"): String(localized: "iPhone ไม่ส่งภาพ")
        case .problem, .stopped: String(localized: "ยังเชื่อมต่อไม่ได้")
        }
    }

    private var stageMessage: String {
        switch model.stage {
        case nil: network.message.isEmpty ? String(localized: "เปิดกุญแจค้างไว้") : network.message
        case .openPage: String(localized: "จอจะเริ่มเชื่อมต่อเมื่ออยู่หน้านั้น")
        case .choose: String(localized: "ถ้ารอนาน ให้เปิด ตั้งค่า › บลูทูธ บน iPhone ค้างไว้")
        case .calling: String(localized: "ถ้ารอนาน ให้เปิด ตั้งค่า › บลูทูธ บน iPhone ค้างไว้")
        case .pair: String(localized: "ไม่ต้องเทียบรหัส")
        case .allow:
            model.isNewPhone ? String(localized: "ไม่มีคำถามขึ้น ให้เปิด ตั้งค่า › ทั่วไป › CarPlay แล้วเลือก ZONTES") : String(localized: "รอสักครู่")
        case .starting: String(localized: "รอสักครู่")
        case .showing: String(localized: "ครั้งต่อไปต่อให้เองเมื่อเปิดกุญแจ ดูได้ที่หน้า Connection")
        case let .problem(word): advice(for: word)
        case .stopped: String(localized: "ปิดเปิดกุญแจแล้วลองใหม่")
        }
    }

    /// What the rider can do about it; a code for the team when it is nothing of theirs.
    private func advice(for word: String) -> String {
        switch word {
        case "REFUSED": String(localized: "ออกจากหน้า Connection แล้วเปิดใหม่")
        case "PAIRING_REFUSED":
            String(localized: "เปิดหน้า Connection ใหม่ แล้วกดจับคู่บน iPhone ถ้าไม่มีคำถาม ให้ลืม ZONTES ใน ตั้งค่า › บลูทูธ ก่อน")
        case "NO_PICTURE": String(localized: "ปิดแล้วเปิด iPhone ใหม่หนึ่งครั้ง")
        case "MFI_REFUSED": String(localized: "iPhone ไม่รับใบรับรอง MFi ของแอป")
        case "NEED_MFI": String(localized: "ไฟล์ MFi บนจอใช้ไม่ได้ ถอนแล้วติดตั้งใหม่")
        case "NO_KEY_READER": String(localized: "ตัวส่งปุ่มบนจอไม่ทำงาน ปิดเปิดกุญแจแล้วลองใหม่")
        case "HOTSPOT_OFF", "HOTSPOT_PASSWORD": String(localized: "Wi-Fi ของจอยังไม่พร้อม รอสักครู่แล้วลองอีกครั้ง")
        case "BLUETOOTH_BUSY", "BLUETOOTH_PORT", "BLUETOOTH_SILENT":
            String(localized: "บลูทูธบนจอไม่ตอบ ปิดเปิดกุญแจแล้วลองใหม่")
        default: String(localized: "รหัส \(word)")
        }
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        switch model.phase {
        case .intro:
            Button(DashCarPlay.isInstalled ? String(localized: "อัปเดต") : String(localized: "ติดตั้ง")) { model.install() }
                .buttonStyle(VehicleActionStyle())
            if DashCarPlay.isInstalled {
                Button("ถอน CarPlay ออกจากจอ") { confirmRemove = true }
                    .buttonStyle(SetupSecondaryButtonStyle())
            }
            Text("จอดรถและเปิดกุญแจก่อน")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        case .installing, .finishing, .forgetting, .removing:
            Color.clear.frame(height: 52)   // keeps the words where they are
        case .asking:
            HStack(spacing: 12) {
                Button("เห็นทั้งสองอย่าง") { model.answer(seen: true) }
                    .buttonStyle(VehicleActionStyle())
                Button("ไม่เห็น") { model.answer(seen: false) }
                    .buttonStyle(VehicleActionStyle(secondary: true))
            }
            Button("ดูอีกครั้ง") { model.showAgain() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .connecting:
            if model.stage == .choose || model.stage == .problem("PAIRING_REFUSED") || (model.stage == .calling && model.callsInVain) {
                Button("เชื่อมต่อ iPhone") { model.choose() }
                    .buttonStyle(VehicleActionStyle())
            }
            if model.stage == .showing {
                DashAudioOutput()
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(VehicleActionStyle())
            }
            ReportButton(report: model.report) { model.sendReport() }
        case .removed:
            Button("เสร็จสิ้น") { dismiss() }
                .buttonStyle(VehicleActionStyle())
        case .failed:
            Button("ลองอีกครั้ง") { model.tryAgain() }
                .buttonStyle(VehicleActionStyle())
            ReportButton(report: model.report) { model.sendReport() }
        }
    }
}
