import SwiftUI
import UIKit

/// Account › Send the dash's files. Looks like the other pages that work on the dash.
struct DashFilesView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @StateObject private var job = DashFilesJob()
    @ObservedObject private var network = DashNetwork.shared
    @State private var confirmForget = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(job.isWorking ? "หยุด" : "ปิด") { dismiss() }.foregroundStyle(.secondary)
                Spacer()
            }
            .frame(height: 44)

            if job.phase == .choose {
                Text("รถของคุณรุ่นไหน")
                    .font(.system(size: 28, weight: .bold))
                    .padding(.vertical, 20)
                DashModelList(selected: job.model) { job.choose($0) }
            } else {
                page
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: job.phase)
        .keepsScreenOn("dash files")
        .interactiveDismissDisabled(job.isWorking)
        .onDisappear { job.stop() }
        .onChange(of: job.phase) { phase in
            switch phase {
            case .ready, .sent, .alreadyHave: UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed: UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
            }
        }
        .confirmationDialog("ลบไฟล์ที่อ่านไว้?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("ลบ", role: .destructive) { job.forget() }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var page: some View {
        Spacer(minLength: 8)
        hero.frame(height: 200)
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
        if job.phase == .intro {
            VStack(alignment: .leading, spacing: 18) {
                FactRow(symbol: "paintpalette", title: String(localized: "ธีมและโปรแกรมของจอ"),
                        detail: String(localized: "อ่านอย่างเดียว ไม่เปลี่ยนอะไรบนจอ"))
                FactRow(symbol: "lock", title: String(localized: "ไม่มีข้อมูลส่วนตัว"),
                        detail: String(localized: "ไม่อ่านรหัส Wi-Fi วิดีโอ หรือข้อมูลของคุณ"))
            }
            .frame(maxWidth: 340, alignment: .leading)
            .padding(.top, 24)
        }
        Spacer(minLength: 16)
        VStack(spacing: 4) { buttons }
    }

    @ViewBuilder
    private var hero: some View {
        switch job.phase {
        case .choose, .intro: picture("car.fill")
        case .reading: WorkRing(progress: job.progress, symbol: "arrow.down.doc")
        case .ready: picture("tray.full")
        case .sending: WorkRing(progress: job.progress, symbol: "icloud.and.arrow.up")
        case .sent, .alreadyHave: DoneMark()
        case .closed: picture("lock")
        case .failed: ProblemMark()
        }
    }

    private func picture(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 72, weight: .regular))
            .foregroundStyle(AppTheme.accent)
            .accessibilityHidden(true)
    }

    private var modelName: String { job.model?.id ?? "" }

    private var percent: String { "\(Int(job.progress * 100))%" }

    private var megabytes: String {
        ByteCountFormatter.string(fromByteCount: job.size, countStyle: .file)
    }

    private var title: String {
        switch job.phase {
        case .choose, .intro: String(localized: "ส่งไฟล์จอรถ")
        case .reading: String(localized: "กำลังอ่านไฟล์ \(percent)")
        case .ready: String(localized: "พร้อมส่ง \(megabytes)")
        case .sending: String(localized: "กำลังส่ง \(percent)")
        case .sent: String(localized: "ส่งแล้ว ขอบคุณ")
        case .alreadyHave: String(localized: "มีไฟล์ของจอนี้แล้ว")
        case .closed: String(localized: "จอนี้ยังอ่านไฟล์ไม่ได้")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch job.phase {
        case .choose, .intro:
            String(localized: "ช่วยให้ \(modelName) ใช้งานได้เหมือน 368G")
        case .reading:
            network.message.isEmpty ? String(localized: "เปิดกุญแจและหน้านี้ค้างไว้") : network.message
        case .ready: String(localized: "ต่อ Wi-Fi บ้านก่อนส่ง")
        case .sending: String(localized: "เปิดหน้านี้ค้างไว้ เหลือ \(megabytes)")
        case .sent, .alreadyHave: String(localized: "ไม่ต้องทำอะไรเพิ่ม")
        case .closed: String(localized: "ส่งผลตรวจพอร์ตของจอให้แทนแล้ว")
        case let .failed(reason): reason
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch job.phase {
        case .choose, .reading, .sending:
            Color.clear.frame(height: 52)
        case .intro:
            Button("เริ่มอ่านไฟล์") { job.read() }
                .buttonStyle(VehicleActionStyle())
            Button("เปลี่ยนรุ่นรถ") { job.change() }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .ready:
            Button("ส่ง") { job.send() }
                .buttonStyle(VehicleActionStyle())
            Button("ลบไฟล์ที่อ่านไว้", role: .destructive) { confirmForget = true }
                .buttonStyle(SetupSecondaryButtonStyle())
        case .sent, .alreadyHave, .closed:
            Button("เสร็จสิ้น") { dismiss() }
                .buttonStyle(VehicleActionStyle())
        case .failed:
            Button("ลองอีกครั้ง") { job.tryAgain() }
                .buttonStyle(VehicleActionStyle())
        }
    }
}
