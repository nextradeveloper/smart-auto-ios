import SwiftUI
import UIKit

/// Settings › Handlebar buttons › Rear camera: one button installs it and shows the picture on the
/// dash, one question, done. Looks like the handlebar set-up.
struct RearCameraView: View {
    /// Goes on to the blind-spot warning as soon as the camera is there.
    var wantsBlindSpot = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = RearCameraSetup()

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
        .keepsScreenOn("rear camera")
        .onAppear { model.open(wantsBlindSpot: wantsBlindSpot) }
        .onDisappear { model.close() }
        .fullScreenCover(isPresented: $model.asksShop) { BlindSpotFilmView { model.addBlindSpot() } }
        .sheet(isPresented: Binding(get: { model.buyingFor != nil }, set: { if !$0 { model.buyingFor = nil } })) {
            if let dash = model.buyingFor {
                BlindSpotShopView(dash: dash) { model.addBlindSpot() }
            }
        }
        .onChange(of: model.phase) { phase in
            switch phase {
            case .installed, .removed:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            default:
                break
            }
        }
        .preferredColorScheme(.dark)
    }

    private var showsSteps: Bool {
        if case .failed = model.phase { return true }
        return model.isWorking || model.phase == .turningKey
    }

    /// The rider's eyes belong on the dash now.
    private var isShowing: Bool { ["show", "tabs"].contains(model.activeStep) }

    @ViewBuilder
    private var hero: some View {
        switch model.phase {
        case .intro, .asking:
            Image(systemName: "video.fill")
                .font(.system(size: 72, weight: .regular))
                .foregroundStyle(AppTheme.accent)
                .accessibilityHidden(true)
        case .turningKey:
            Image(systemName: "key.fill")
                .font(.system(size: 72, weight: .regular))
                .foregroundStyle(AppTheme.accent)
                .accessibilityHidden(true)
        case .askingBlindSpot:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 72, weight: .regular))
                .foregroundStyle(AppTheme.accent)
                .accessibilityHidden(true)
        case .installing, .showing, .removing, .addingBlindSpot, .removingBlindSpot:
            WorkRing(progress: model.progress, symbol: symbol)
        case .installed, .removed:
            DoneMark()
        case .failed:
            ProblemMark()
        }
    }

    private var symbol: String {
        switch model.activeStep {
        case "connect": "wifi"
        case "keys", "upload": "arrow.up"
        case "licence": "arrow.down"
        case "show": "video"
        case "tabs": "exclamationmark.triangle.fill"
        case "remove": "arrow.uturn.backward"
        default: "ellipsis"
        }
    }

    // MARK: Words

    private var title: String {
        switch model.phase {
        case .intro: String(localized: "กล้องหลังบนจอ (BETA)")
        case .installing, .addingBlindSpot: isShowing ? String(localized: "ดูที่จอรถ") : String(localized: "กำลังติดตั้ง")
        case .turningKey: String(localized: "ปิดแล้วเปิดกุญแจ")
        case .showing: String(localized: "ดูที่จอรถ")
        case .asking: String(localized: "เห็นภาพกล้องหลังไหม")
        case .askingBlindSpot: String(localized: "เห็นแถบข้างจอไหม")
        case .installed: String(localized: "ติดตั้งแล้ว")
        case .removingBlindSpot: String(localized: "กำลังปิด")
        case .removing: String(localized: "กำลังคืนค่าเดิม")
        case .removed: String(localized: "คืนค่าเดิมแล้ว")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch model.phase {
        case .intro: String(localized: "ภาพขึ้นตอนเปิดไฟเลี้ยวหรือไฟฉุกเฉิน ติดตั้งแล้วจะขึ้นให้ดู 8 วินาที")
        case .addingBlindSpot:
            isShowing ? String(localized: "แถบเหลืองและแดงจะขึ้นซ้ายและขวา") : String(localized: "เปิดกุญแจค้างไว้")
        case .askingBlindSpot: String(localized: "เหลือง มีรถข้าง แดง รถมาเร็ว ช่วยเตือนเท่านั้น มองกระจกทุกครั้ง")
        case .installing, .showing:
            isShowing ? String(localized: "รอสักครู่ ภาพจะขึ้นกลางจอ") : String(localized: "เปิดกุญแจค้างไว้")
        case .turningKey: model.wifiHint.isEmpty ? String(localized: "จอติดใหม่แล้วแอปทำต่อให้เอง") : model.wifiHint
        case .asking: String(localized: "ไม่แน่ใจ กดดูอีกครั้ง")
        case .installed: signal
        case .removing, .removingBlindSpot: String(localized: "เปิดกุญแจค้างไว้")
        case .removed: String(localized: "จอกลับเป็นเหมือนเดิม")
        case let .failed(reason): reason
        }
    }

    private var signal: String {
        switch model.turn {
        case .left: String(localized: "จอได้รับไฟเลี้ยวซ้าย")
        case .right: String(localized: "จอได้รับไฟเลี้ยวขวา")
        case .both: String(localized: "จอได้รับไฟฉุกเฉิน")
        case .off, nil: String(localized: "ลองเปิดไฟเลี้ยวก่อนออกรถ")
        }
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        switch model.phase {
        case .intro:
            Button(RearCamera.isOutdated ? String(localized: "อัปเดต") : String(localized: "ติดตั้ง")) { model.install() }
                .buttonStyle(VehicleActionStyle())
            if RearCamera.isInstalled {
                Button("ถอนกล้องหลัง") { model.remove() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            }
            Text("จอดรถ เปิดกุญแจ และต่อ Wi-Fi รถก่อน")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        case .installing, .showing, .removing, .addingBlindSpot, .removingBlindSpot:
            Color.clear.frame(height: 52)   // keeps the words where they are
        case .turningKey:
            Button("ถอนกล้องหลัง") { model.remove() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .asking:
            HStack(spacing: 12) {
                Button("เห็น") { model.answer(seen: true) }
                    .buttonStyle(VehicleActionStyle())
                Button("ไม่เห็น") { model.answer(seen: false) }
                    .buttonStyle(VehicleActionStyle(secondary: true))
            }
            Button("ดูอีกครั้ง") { model.show() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .askingBlindSpot:
            HStack(spacing: 12) {
                Button("เห็น") { model.answerBlindSpot(seen: true) }
                    .buttonStyle(VehicleActionStyle())
                Button("ไม่เห็น") { model.answerBlindSpot(seen: false) }
                    .buttonStyle(VehicleActionStyle(secondary: true))
            }
            Button("ดูอีกครั้ง") { model.addBlindSpot() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .installed:
            Button("เสร็จสิ้น") { dismiss() }
                .buttonStyle(VehicleActionStyle())
            if model.hasBlindSpot {
                Button("ปิดเตือนมุมอับ") { model.removeBlindSpot() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            } else {
                Button("เปิดเตือนมุมอับ (BETA)") { model.wantBlindSpot() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            }
            Button("แสดงภาพ 8 วินาที") { model.show() }
                .buttonStyle(SetupSecondaryButtonStyle())
            ReportButton(report: model.report) { model.sendReport() }
            Button("ถอนกล้องหลัง") { model.remove() }
                .buttonStyle(SetupSecondaryButtonStyle())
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

/// Sends what the dash said to the team, and says what became of it.
struct ReportButton: View {
    let report: HandlebarKeysSetup.PortCheck
    let send: () -> Void

    var body: some View {
        switch report {
        case .idle:
            Button("ส่งผลตรวจให้ทีม", action: send)
                .buttonStyle(SetupSecondaryButtonStyle())
        case .working:
            ProgressView().frame(height: 44)
        case .sent:
            Text("ส่งผลตรวจแล้ว ขอบคุณ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
        case .kept:
            Text("ไม่มีอินเทอร์เน็ต จะส่งให้เองภายหลัง")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
        }
    }
}
