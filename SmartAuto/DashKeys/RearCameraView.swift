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
    @State private var confirmsRemoval = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if !model.isWorking {
                    Button("ปิด") { dismiss() }
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if hasMenu { menu }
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
            if model.phase == .installed { controls.padding(.top, 24) }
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
        .fullScreenCover(isPresented: $model.asksShop) { BlindSpotFilmView { model.goOnFromShop() } }
        .sheet(isPresented: Binding(get: { model.buyingFor != nil }, set: { if !$0 { model.buyingFor = nil } })) {
            if let dash = model.buyingFor {
                BlindSpotShopView(dash: dash) { model.goOnFromShop() }
            }
        }
        .confirmationDialog("ถอนกล้องหลัง?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("ถอนกล้องหลัง", role: .destructive) { if !model.isWorking { model.remove() } }
        } message: {
            Text("จอกลับเป็นเหมือนเดิม")
        }
        .onChange(of: model.phase) { phase in
            switch phase {
            case .showing:   // the key was turned: the rider's hands are on the bike, not on the phone
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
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

    /// Before the install, for one who came for the blind-spot warning.
    private var isForBlindSpot: Bool { model.phase == .intro && model.wantsBlindSpot }

    // MARK: What is seldom needed

    private var hasMenu: Bool {
        switch model.phase {
        case .intro: RearCamera.isInstalled
        case .installed, .turningKey: true
        default: false
        }
    }

    private var menu: some View {
        Menu {
            if model.phase == .installed {
                Button("ส่งผลตรวจให้ทีม", systemImage: "paperplane") { model.sendReport() }
            }
            Button("ถอนกล้องหลัง", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel(Text("ตัวเลือกเพิ่มเติม"))
    }

    /// What an installed camera can do.
    private var controls: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 0) {
                Toggle(isOn: Binding(get: { model.hasBlindSpot }, set: { $0 ? model.wantBlindSpot() : model.removeBlindSpot() })) {
                    HStack(spacing: 12) {
                        AppRowIcon(symbol: "exclamationmark.triangle.fill")
                        Text("เตือนมุมอับ (BETA)").font(.body.weight(.medium))
                    }
                }
                .tint(AppTheme.accent)
                .frame(minHeight: 50)
                Divider().padding(.leading, 40)
                Button { model.show() } label: {
                    AppLinkRow(title: String(localized: "แสดงภาพ 8 วินาที"), symbol: "play.fill")
                }
                .buttonStyle(VehiclePressStyle())
            }
        }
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
            Image(systemName: isForBlindSpot ? "exclamationmark.triangle.fill" : "video.fill")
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
        case .intro: isForBlindSpot ? String(localized: "เตือนมุมอับ (BETA)") : String(localized: "กล้องหลังบนจอ (BETA)")
        case .installing, .addingBlindSpot: isShowing ? String(localized: "ดูที่จอรถ") : String(localized: "กำลังติดตั้ง")
        case .turningKey: String(localized: "ปิดแล้วเปิดกุญแจ")
        case .showing: String(localized: "ดูที่จอรถ")
        case .asking: model.showedTabs ? String(localized: "เห็นอะไรบนจอบ้าง") : String(localized: "เห็นภาพกล้องหลังไหม")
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
        case .intro:
            isForBlindSpot
                ? String(localized: "ติดตั้งพร้อมกล้องหลัง ปิดแล้วเปิดกุญแจ 1 ครั้ง")
                : String(localized: "ภาพขึ้นตอนเปิดไฟเลี้ยวหรือไฟฉุกเฉิน ปิดแล้วเปิดกุญแจ 1 ครั้งตอนติดตั้ง")
        case .addingBlindSpot:
            isShowing ? String(localized: "แถบเหลืองและแดงจะขึ้นซ้ายและขวา") : String(localized: "เปิดกุญแจค้างไว้")
        case .askingBlindSpot: String(localized: "เหลือง มีรถข้าง แดง รถมาเร็ว ช่วยเตือนเท่านั้น มองกระจกทุกครั้ง")
        case .installing, .showing:
            isShowing ? String(localized: "รอสักครู่ ภาพจะขึ้นกลางจอ") : String(localized: "เปิดกุญแจค้างไว้")
        case .turningKey:
            if !model.wifiHint.isEmpty { model.wifiHint }
            else if model.isDashOff { String(localized: "เปิดกุญแจ แล้วรอจอติด แอปทำต่อให้เอง") }
            else { String(localized: "ปิดกุญแจ รอจอดับ แล้วเปิดใหม่") }
        case .asking:
            model.showedTabs
                ? String(localized: "เหลือง มีรถข้าง แดง รถมาเร็ว ช่วยเตือนเท่านั้น มองกระจกทุกครั้ง")
                : String(localized: "ไม่แน่ใจ กดดูอีกครั้ง")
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
            if model.wantsBlindSpot {
                Button("ติดตั้งแค่กล้องหลัง") { model.installCameraOnly() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            }
            Text(DashWiFi.canJoin ? String(localized: "จอดรถ แล้วเปิดกุญแจ") : String(localized: "จอดรถ เปิดกุญแจ และต่อ Wi-Fi รถก่อน"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        case .installing, .showing, .removing, .addingBlindSpot, .removingBlindSpot, .turningKey:
            Color.clear.frame(height: 52)   // keeps the words where they are
        case .asking where model.showedTabs:
            Button("เห็นทั้งภาพและแถบ") { model.answer(seen: true) }
                .buttonStyle(VehicleActionStyle())
            Button("เห็นแค่ภาพกล้อง") { model.answerCameraOnly() }
                .buttonStyle(VehicleActionStyle(secondary: true))
            Button("ไม่เห็นเลย") { model.answer(seen: false) }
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
            if model.report != .idle { ReportButton(report: model.report) { model.sendReport() } }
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
