import PhotosUI
import SwiftUI
import UIKit

/// The blind-spot warning for one dash: the money goes to the account shown, the slip comes back, done.
struct BlindSpotShopView: View {
    let dash: String
    let bought: () -> Void

    private enum Stage: Equatable {
        case loading
        case open(BlindSpotShop.Order)
        case checking(BlindSpotShop.Order)
        case review(BlindSpotShop.Order)
        case closed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var stage: Stage = .loading
    @State private var photo: PhotosPickerItem?
    @State private var problem: String?
    @State private var copied: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) { content }
                    .frame(maxWidth: .infinity)
                    .padding(24)
            }
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .navigationTitle("เตือนมุมอับ (BETA)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { dismiss() }.disabled(isChecking)
                }
            }
        }
        .interactiveDismissDisabled(isChecking)
        .preferredColorScheme(.dark)
        .task { await load() }
        .onChange(of: photo) { item in
            guard let item, case let .open(order) = stage else { return }
            photo = nil
            Task { await check(item, for: order) }
        }
    }

    private var isChecking: Bool {
        if case .checking = stage { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .loading:
            ProgressView().padding(.top, 80)
        case let .open(order):
            account(order)
            if let problem { warning(problem) }
            PhotosPicker(selection: $photo, matching: .images) { Text("เลือกสลิป") }
                .buttonStyle(VehicleActionStyle())
            small
        case let .checking(order):
            account(order)
            HStack(spacing: 10) {
                ProgressView()
                Text("กำลังตรวจสลิป")
            }
            .frame(minHeight: 50)
            small
        case let .review(order):
            Text("ทีมกำลังตรวจการโอน ไม่ต้องโอนซ้ำ").font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            table { row(String(localized: "รหัสคำสั่งซื้อ"), order.code, copy: order.code) }
            Button("ตรวจอีกครั้ง") { Task { await load() } }
                .buttonStyle(VehicleActionStyle())
        case let .closed(reason):
            warning(reason).padding(.top, 60)
            Button("ลองอีกครั้ง") { Task { await load() } }
                .buttonStyle(VehicleActionStyle())
        }
    }

    private func account(_ order: BlindSpotShop.Order) -> some View {
        VStack(spacing: 20) {
            Text(BlindSpotShop.baht(order.amount))
                .font(.system(size: 40, weight: .bold).monospacedDigit())
            table {
                row(String(localized: "ธนาคาร"), BlindSpotShop.bankName(order.bank))
                Divider()
                row(String(localized: "เลขบัญชี"), order.account, copy: order.account)
                Divider()
                row(String(localized: "ชื่อบัญชี"), order.name)
                Divider()
                row(String(localized: "รหัสคำสั่งซื้อ"), order.code, copy: order.code)
            }
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("จ่ายครั้งเดียว ใช้ได้กับจอนี้จอเดียว")
            Text("ช่วยเตือนเท่านั้น มองกระจกทุกครั้ง")
            Text("สลิปจะส่งไปตรวจที่ xNearby")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func table(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 12, content: rows)
            .padding(16)
            .background(AppTheme.surface, in: AppTheme.panelShape)
    }

    private func row(_ title: String, _ value: String, copy: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing).textSelection(.enabled)
            if let copy {
                Button {
                    UIPasteboard.general.string = copy
                    copied = copy
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: {
                    Image(systemName: copied == copy ? "checkmark" : "doc.on.doc").frame(width: 44, height: 32)
                }
                .foregroundStyle(AppTheme.accent)
                .accessibilityLabel(Text("คัดลอก\(title)"))
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: What happens

    private func load() async {
        stage = .loading
        problem = nil
        do {
            guard let order = try await BlindSpotShop.order(for: dash) else { return finish() }
            stage = order.isInReview ? .review(order) : .open(order)
        } catch let refusal as BlindSpotShop.Refusal {
            stage = .closed(refusal.code == "TRY_LATER" ? String(localized: "ร้านไม่ตอบ ลองอีกครั้ง") : BlindSpotShop.message(for: refusal.code))
        } catch {
            stage = .closed(String(localized: "ไม่มีอินเทอร์เน็ต เปิดเน็ตมือถือแล้วลองอีกครั้ง"))
        }
    }

    private func check(_ item: PhotosPickerItem, for order: BlindSpotShop.Order) async {
        stage = .checking(order)
        problem = nil
        do {
            guard let data = try? await item.loadTransferable(type: Data.self), let slip = Self.picture(data) else {
                throw BlindSpotShop.Refusal(code: "NOT_A_PICTURE")
            }
            try await BlindSpotShop.pay(order, slip: slip)
            finish()
        } catch let refusal as BlindSpotShop.Refusal where refusal.code == "IN_REVIEW" {
            stage = .review(order)
        } catch {
            problem = BlindSpotShop.message(for: (error as? BlindSpotShop.Refusal)?.code ?? "TRY_LATER")
            stage = .open(order)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func finish() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
        bought()
    }

    /// As the bank's app saved it when that is a JPEG or PNG of a usual size; else as a JPEG.
    static func picture(_ data: Data) -> Data? {
        let isPlain = data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        if isPlain, data.count <= 5 << 20 { return data }
        guard let image = UIImage(data: data) else { return nil }
        return [0.9, 0.6, 0.3].lazy.compactMap { image.jpegData(compressionQuality: $0) }.first { $0.count <= 5 << 20 }
    }
}
