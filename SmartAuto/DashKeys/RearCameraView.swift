import SwiftUI
import UIKit

/// Settings › Handlebar buttons › Rear camera: see it on the dash for 8 s, say how it looked, and
/// only then install. Looks like the handlebar set-up.
struct RearCameraView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = RearCameraSetup()
    @State private var updating = false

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
            }
            Spacer(minLength: 16)
            VStack(spacing: 4) { buttons }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: model.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.steps)
        .onDisappear { model.close() }
        .onChange(of: model.phase) { phase in
            switch phase {
            case .usable, .installed, .removed:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed, .notYet, .noCamera:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            default:
                break
            }
        }
        .fullScreenCover(isPresented: $updating, onDismiss: { model.startOver() }) {
            HandlebarSetupView(entry: .setup)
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
        case .intro, .asking:
            Image(systemName: "video.fill")
                .font(.system(size: 72, weight: .regular))
                .foregroundStyle(AppTheme.accent)
                .accessibilityHidden(true)
        case .trying, .installing, .removing:
            WorkRing(progress: model.progress, symbol: symbol)
        case .usable, .installed, .removed:
            DoneMark()
        case .notYet, .noCamera, .needsUpdate, .failed:
            ProblemMark()
        }
    }

    private var symbol: String {
        switch model.activeStep {
        case "connect": "wifi"
        case "upload": "arrow.up"
        case "show": "video"
        case "install": "arrow.down.to.line"
        case "remove": "arrow.uturn.backward"
        default: "ellipsis"
        }
    }

    // MARK: Words

    private var title: String {
        switch model.phase {
        case .intro: String(localized: "กล้องหลังตอนเปิดไฟเลี้ยว (BETA)")
        case .trying: String(localized: "ดูที่จอรถ")
        case .asking(.seen): String(localized: "เห็นภาพกล้องหลังไหม")
        case .asking(.speed): String(localized: "ยังเห็นความเร็วอยู่ไหม")
        case .asking(.sides): String(localized: "ของทางซ้ายของรถ อยู่ฝั่งไหนของภาพ")
        case .usable: String(localized: "พร้อมติดตั้ง")
        case .notYet: String(localized: "จอนี้ยังใช้ไม่ได้")
        case .noCamera: String(localized: "ไม่พบกล้องบนจอนี้")
        case .needsUpdate: String(localized: "อัปเดตตัวส่งบนจอก่อน")
        case .installing: String(localized: "กำลังติดตั้ง")
        case .installed: String(localized: "ติดตั้งแล้ว")
        case .removing: String(localized: "กำลังคืนค่าเดิม")
        case .removed: String(localized: "คืนค่าเดิมแล้ว")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch model.phase {
        case .intro:
            RearCamera.isInstalled
                ? String(localized: "ติดตั้งแล้ว")
                : String(localized: "ลองดูภาพบนจอก่อน ยังไม่ติดตั้ง")
        case .trying: String(localized: "ภาพจะขึ้นราว 8 วินาที")
        case .asking: String(localized: "ไม่แน่ใจ กดดูอีกครั้ง")
        case .usable: String(localized: "ภาพจะขึ้นเองเมื่อเปิดไฟเลี้ยว")
        case .notYet, .noCamera: reportMessage
        case .needsUpdate: String(localized: "ตัวส่งเดิมยังไม่บอกไฟเลี้ยว")
        case .installing, .removing: String(localized: "เปิดกุญแจค้างไว้")
        case .installed: String(localized: "ลองเปิดไฟเลี้ยวก่อนออกรถ")
        case .removed: String(localized: "จอกลับเป็นเหมือนเดิม")
        case let .failed(reason): reason
        }
    }

    private var reportMessage: String {
        switch model.report {
        case .idle: String(localized: "ยังไม่ได้ติดตั้งอะไร ส่งผลตรวจให้ทีมเพื่อแก้")
        case .working: String(localized: "กำลังส่งผลตรวจ")
        case .sent: String(localized: "ส่งผลตรวจแล้ว ขอบคุณ")
        case .kept: String(localized: "ไม่มีอินเทอร์เน็ต จะส่งให้เองภายหลัง")
        }
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        switch model.phase {
        case .intro where RearCamera.isInstalled:
            Button("ถอนกล้องหลัง") { model.remove() }
                .buttonStyle(VehicleActionStyle(secondary: true))
        case .intro:
            Button("ลองแสดงภาพ") { model.tryPicture() }
                .buttonStyle(VehicleActionStyle())
            Text("จอดรถ เปิดกุญแจ และต่อ Wi-Fi รถก่อน")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        case .trying, .installing, .removing:
            Color.clear.frame(height: 52)   // keeps the words where they are
        case let .asking(question):
            HStack(spacing: 12) {
                Button(question == .sides ? String(localized: "ซ้าย") : String(localized: "เห็น")) { model.answer(true) }
                    .buttonStyle(VehicleActionStyle())
                Button(question == .sides ? String(localized: "ขวา") : String(localized: "ไม่เห็น")) { model.answer(false) }
                    .buttonStyle(VehicleActionStyle(secondary: true))
            }
            Button("ดูอีกครั้ง") { model.tryPicture() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .usable:
            Button("ติดตั้ง") { model.install() }
                .buttonStyle(VehicleActionStyle())
            Button("ไม่ใช่ตอนนี้") { dismiss() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .notYet, .noCamera:
            switch model.report {
            case .idle, .kept:
                Button("ส่งผลตรวจให้ทีม") { model.sendReport() }
                    .buttonStyle(VehicleActionStyle())
                Button("ดูอีกครั้ง") { model.tryPicture() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .working:
                ProgressView().frame(height: 52)
            case .sent:
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(VehicleActionStyle())
            }
        case .needsUpdate:
            Button("อัปเดตตัวส่งบนจอ") { updating = true }
                .buttonStyle(VehicleActionStyle())
        case .installed, .removed:
            Button("เสร็จสิ้น") { dismiss() }
                .buttonStyle(VehicleActionStyle())
        case .failed:
            Button("ลองอีกครั้ง") { model.tryAgain() }
                .buttonStyle(VehicleActionStyle())
        }
    }
}
