import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Settings › Handlebar buttons › CarPlay on the dash: check the dash, see a test picture, choose
/// the owner's MFi files, find the iPhone, and only then install. Looks like the handlebar set-up.
struct DashCarPlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = DashCarPlaySetup()
    @State private var settingKeysUp = false
    @State private var choosingFiles = false
    @State private var confirmRemove = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if !model.isWorking {
                    Button("ปิด") { dismiss() }
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(height: 44)

            Spacer(minLength: 8)
            hero.frame(height: 180)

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
            .padding(.top, 24)
            .padding(.horizontal, 8)
            .id(model.phase)

            if showsSteps {
                StepList(steps: model.steps).padding(.top, 24)
            } else if case let .choosing(phones) = model.phase {
                phoneList(phones).padding(.top, 20)
            } else if model.phase == .intro, !DashCarPlay.isInstalled {
                identityRow.padding(.top, 24)
            }
            Spacer(minLength: 16)
            VStack(spacing: 4) { buttons }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: model.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.steps)
        .onAppear { model.watch() }
        .onDisappear { model.close() }
        .onChange(of: model.phase) { phase in
            switch phase {
            case .choosing, .installed, .removed:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed, .notYet:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            default:
                break
            }
        }
        .fullScreenCover(isPresented: $settingKeysUp, onDismiss: { model.startOver() }) {
            HandlebarSetupView(entry: .setup)
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { model.chooseIdentity(urls) }
        }
        .confirmationDialog("ถอน CarPlay ออกจากจอ?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("ถอนและคืนค่าเดิม", role: .destructive) { model.remove() }
        }
        .preferredColorScheme(.dark)
    }

    private var showsSteps: Bool {
        if case .failed = model.phase { return true }
        return model.isWorking
    }

    @ViewBuilder
    private var hero: some View {
        switch model.phase {
        case .intro where DashCarPlay.isInstalled, .installed:
            if model.stage == .showing { DoneMark() } else { picture("car.fill") }
        case .intro, .asking: picture("car.fill")
        case .needsIdentity: picture("key.fill")
        case .findPhone, .choosing: picture("iphone")
        case .checking, .scanning, .installing, .removing:
            WorkRing(progress: model.progress, symbol: symbol)
        case .removed: DoneMark()
        case .notYet, .needsKeys, .failed: ProblemMark()
        }
    }

    private func picture(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 72, weight: .regular))
            .foregroundStyle(AppTheme.accent)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch model.activeStep {
        case "connect": "wifi"
        case "upload": "arrow.up"
        case "check": "checkmark.shield"
        case "show": "car"
        case "scan": "magnifyingglass"
        case "install": "arrow.down.to.line"
        case "remove": "arrow.uturn.backward"
        default: "ellipsis"
        }
    }

    // MARK: Words

    private var title: String {
        switch model.phase {
        case .intro where DashCarPlay.isOutdated: String(localized: "CarPlay บนจอมีรุ่นใหม่")
        case .intro where DashCarPlay.isInstalled, .installed: stageTitle
        case .intro: String(localized: "CarPlay บนจอรถ (BETA)")
        case .checking: String(localized: "ดูที่จอรถ")
        case .asking(.seen): String(localized: "เห็นภาพทดสอบไหม")
        case .asking(.speed): String(localized: "ยังเห็นความเร็วอยู่ไหม")
        case .needsIdentity: String(localized: "ต้องมีไฟล์ MFi ของคุณ")
        case .findPhone: String(localized: "ค้นหา iPhone เครื่องนี้")
        case .scanning: String(localized: "กำลังค้นหา")
        case .choosing: String(localized: "เลือก iPhone")
        case .installing: String(localized: "กำลังติดตั้ง")
        case .removing: String(localized: "กำลังคืนค่าเดิม")
        case .removed: String(localized: "คืนค่าเดิมแล้ว")
        case .notYet: String(localized: "จอนี้ยังใช้ไม่ได้")
        case .needsKeys: String(localized: "ติดตั้งตัวส่งปุ่มก่อน")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch model.phase {
        case .intro where DashCarPlay.isOutdated && model.report == .idle:
            String(localized: "ตรวจจอและดูภาพทดสอบก่อน ยังไม่ติดตั้ง")
        case .intro where DashCarPlay.isInstalled, .installed: stageMessage
        case .intro: String(localized: "ตรวจจอและดูภาพทดสอบก่อน ยังไม่ติดตั้ง")
        case .checking: String(localized: "ภาพจะขึ้นราว 8 วินาที")
        case .asking: String(localized: "ไม่แน่ใจ กดดูอีกครั้ง")
        case .needsIdentity: identityNote
        case .findPhone: String(localized: "กดค้นหา แล้วเปิดหน้า ตั้งค่า › บลูทูธ ค้างไว้ 1 นาที")
        case .scanning: String(localized: "เปิดหน้า ตั้งค่า › บลูทูธ ตอนนี้ แล้วค่อยกลับมา")
        case .choosing: String(localized: "ชื่อเดียวกับใน ตั้งค่า › ทั่วไป › เกี่ยวกับ")
        case .installing, .removing: String(localized: "เปิดกุญแจค้างไว้")
        case .removed: String(localized: "จอกลับเป็นเหมือนเดิม")
        case let .notYet(problem): reportMessage(problem)
        case .needsKeys: String(localized: "CarPlay บนจอใช้ปุ่มแฮนด์จากตัวส่งปุ่ม")
        case let .failed(reason): reason
        }
    }

    private var stageTitle: String {
        switch model.stage {
        case nil: String(localized: "ติดตั้งแล้ว")
        case .openPage: String(localized: "เปิดหน้า Connection บนจอ")
        case .connecting: String(localized: "กำลังเชื่อมต่อ iPhone")
        case .confirm: String(localized: "กดจับคู่บน iPhone")
        case .showing: String(localized: "CarPlay ขึ้นจอแล้ว")
        case let .problem(code) where code.hasSuffix("REFUSED"): String(localized: "iPhone ไม่ตอบรับ")
        case .problem, .stopped: String(localized: "ยังเชื่อมต่อไม่ได้")
        }
    }

    private var stageMessage: String {
        guard model.report == .idle else { return sendingMessage }
        return switch model.stage {
        case nil: String(localized: "ต่อ Wi-Fi ของรถเพื่อดูสถานะ")
        case .openPage: String(localized: "จอจะเริ่มเชื่อมต่อเมื่ออยู่หน้านั้น")
        case .connecting, .confirm: String(localized: "กดอนุญาตเมื่อ iPhone ถาม")
        case .showing: String(localized: "ซ่อนเองเมื่อออกจากหน้า Connection")
        case let .problem(code): advice(for: code)
        case .stopped: String(localized: "ปิดเปิดกุญแจแล้วลองใหม่")
        }
    }

    /// What the rider can do about it; a code for the team when it is nothing of theirs.
    private func advice(for code: String) -> String {
        switch code {
        case "NO_ANSWER": String(localized: "เปิดบลูทูธบน iPhone แล้วรอสักครู่")
        case "NO_WIFI": String(localized: "เปิด Wi-Fi บน iPhone แล้วรอสักครู่")
        case "REFUSED": String(localized: "ออกจากหน้า Connection แล้วเปิดใหม่")
        case "PAIRING_REFUSED": String(localized: "ลืม ZONTES ในบลูทูธของ iPhone แล้วเปิดหน้า Connection ใหม่")
        case "MFI_REFUSED": String(localized: "iPhone ไม่รับไฟล์ MFi นี้")
        case "NEED_MFI": String(localized: "ไฟล์ MFi บนจอใช้ไม่ได้ ถอนแล้วติดตั้งใหม่")
        case "NEED_PHONE": String(localized: "กดเปลี่ยน iPhone แล้วเลือกเครื่องนี้")
        case "NO_KEY_READER": String(localized: "ตัวส่งปุ่มบนจอไม่ทำงาน ปิดเปิดกุญแจแล้วลองใหม่")
        case "HOTSPOT_OFF", "HOTSPOT_PASSWORD": String(localized: "Wi-Fi ของจอยังไม่พร้อม รอสักครู่แล้วลองอีกครั้ง")
        case "BLUETOOTH_BUSY", "BLUETOOTH_PORT", "BLUETOOTH_SILENT":
            String(localized: "บลูทูธบนจอไม่ตอบ ปิดเปิดกุญแจแล้วลองใหม่")
        default: String(localized: "รหัส \(code)")
        }
    }

    private func reportMessage(_ problem: DashCarPlaySetup.Problem) -> String {
        guard model.report == .idle else { return sendingMessage }
        return switch problem {
        case .bluetooth: String(localized: "บลูทูธบนจอไม่ตอบ ยังไม่ได้ติดตั้งอะไร")
        case .screen, .notSeen: String(localized: "ภาพทดสอบไม่ขึ้น ยังไม่ได้ติดตั้งอะไร")
        case .coversSpeed: String(localized: "ภาพบังความเร็ว ยังไม่ได้ติดตั้งอะไร")
        }
    }

    private var sendingMessage: String {
        switch model.report {
        case .idle, .working: String(localized: "กำลังส่งผลตรวจ")
        case .sent: String(localized: "ส่งผลตรวจแล้ว ขอบคุณ")
        case .kept: String(localized: "ไม่มีอินเทอร์เน็ต จะส่งให้เองภายหลัง")
        }
    }

    private var identityNote: String {
        model.identity != nil ? String(localized: "พร้อมใช้งาน")
            : model.refusedIdentity ? String(localized: "ใช้ไม่ได้ ต้องเป็น certificate.p7b กับ private.x963 ที่คู่กัน")
            : String(localized: "ไม่มีไฟล์นี้ iPhone จะไม่เปิด CarPlay")
    }

    // MARK: Rows

    /// Said on the first page already: without these files all the rest is in vain.
    private var identityRow: some View {
        row(String(localized: "ไฟล์ MFi ของคุณ"), Text(identityNote).font(.footnote),
            symbol: model.identity == nil ? "chevron.right" : "checkmark") { choosingFiles = true }
    }

    private func phoneList(_ phones: [DashCarPlay.Phone]) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(phones) { phone in
                    row(phone.name.isEmpty ? String(localized: "ไม่มีชื่อ") : phone.name,
                        Text(phone.id.suffix(5)).font(.footnote.monospaced())) { model.install(for: phone) }
                }
            }
        }
        .frame(maxHeight: 280)
    }

    private func row(_ title: String, _ detail: Text, symbol: String = "chevron.right",
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                    detail
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 60)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        switch model.phase {
        case .intro where DashCarPlay.isInstalled, .installed:
            if DashCarPlay.isOutdated {
                Button("อัปเดต") { model.check() }
                    .buttonStyle(VehicleActionStyle())
            } else {
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(VehicleActionStyle())
            }
            if model.stage != nil, model.report == .idle || model.report == .kept {
                Button("ส่งผลตรวจให้ทีม") { model.sendStatus() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            }
            Button("เปลี่ยน iPhone") { model.changePhone() }
                .buttonStyle(SetupSecondaryButtonStyle())
            Button("ถอน CarPlay ออกจากจอ") { confirmRemove = true }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .intro:
            Button("ตรวจจอ") { model.check() }
                .buttonStyle(VehicleActionStyle())
            Text("จอดรถ ต่อ Wi-Fi รถ และเปิดหน้า Connection บนจอก่อน")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
        case .checking, .scanning, .installing, .removing:
            Color.clear.frame(height: 52)   // keeps the words where they are
        case let .asking(question):
            HStack(spacing: 12) {
                Button("เห็น") { model.answer(question, true) }
                    .buttonStyle(VehicleActionStyle())
                Button("ไม่เห็น") { model.answer(question, false) }
                    .buttonStyle(VehicleActionStyle(secondary: true))
            }
            Button("ดูอีกครั้ง") { model.showAgain() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .needsIdentity:
            Button("เลือกไฟล์") { choosingFiles = true }
                .buttonStyle(VehicleActionStyle())
            Button("ไม่ใช่ตอนนี้") { dismiss() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .findPhone:
            Button("ค้นหา") { model.findPhone() }
                .buttonStyle(VehicleActionStyle())
            Button("ไม่ใช่ตอนนี้") { dismiss() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .choosing:
            Button("ค้นหาอีกครั้ง") { model.findPhone() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .removed:
            Button("เสร็จสิ้น") { dismiss() }
                .buttonStyle(VehicleActionStyle())
        case .notYet:
            switch model.report {
            case .idle, .kept:
                Button("ส่งผลตรวจให้ทีม") { model.sendReport() }
                    .buttonStyle(VehicleActionStyle())
                Button("ตรวจอีกครั้ง") { model.check() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .working:
                ProgressView().frame(height: 52)
            case .sent:
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(VehicleActionStyle())
            }
        case .needsKeys:
            Button("ติดตั้งตัวส่งปุ่ม") { settingKeysUp = true }
                .buttonStyle(VehicleActionStyle())
        case .failed:
            Button("ลองอีกครั้ง") { model.tryAgain() }
                .buttonStyle(VehicleActionStyle())
        }
    }
}
