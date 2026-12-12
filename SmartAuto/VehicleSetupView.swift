import SwiftUI
import UIKit

/// Whether the first-run set-up has been shown for a bike (by PKE code).
enum VehicleSetup {
    private static func key(_ pke: String) -> String { "vehicleSetupDone.\(pke)" }

    static func isDone(pke: String) -> Bool { UserDefaults.standard.bool(forKey: key(pke)) }
    static func markDone(pke: String) { UserDefaults.standard.set(true, forKey: key(pke)) }
}

/// First run, after the bike is bound (QR code or account): which model, which colour, in the
/// manner of iOS's own set-up. The choice drives the dashboard picture and the handlebar-button
/// installer; it can be changed later from the picture.
struct VehicleSetupView: View {
    @EnvironmentObject private var model: ZontesAppModel
    let finish: () -> Void

    private enum Page: Hashable { case model, colour, done }

    @State private var page: Page = .model
    @State private var categories: [MotorCategory] = ThaiMotorCatalog.bundledCategories()
    @State private var category: MotorCategory?
    @State private var style: MotorStyle?
    @State private var lightsOn = false
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if page == .colour {
                    Button {
                        page = .model
                    } label: {
                        Label("รุ่น", systemImage: "chevron.backward")
                    }
                }
                Spacer()
                if page != .done {
                    Button("ข้ามไปก่อน") { finish() }
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 44)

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
            .padding(.top, 12)
            .id(page)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))

            content
                .padding(.top, 20)
                .frame(maxHeight: .infinity)

            buttons
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: page)
        .preferredColorScheme(.dark)
        .task {
            // the published list, when it has news; the copy in the app until then
            try? await model.loadMotorCatalog()
            if !model.motorCatalog.isEmpty { categories = model.motorCatalog }
        }
    }

    private var title: String {
        switch page {
        case .model: String(localized: "รถของคุณรุ่นไหน")
        case .colour: String(localized: "สีอะไร")
        case .done: String(localized: "พร้อมแล้ว")
        }
    }

    private var message: String {
        switch page {
        case .model: String(localized: "รุ่นที่ ZONTES จำหน่ายในไทย")
        case .colour: String(localized: "ZONTES \(category?.name ?? "")")
        case .done: String(localized: "เปลี่ยนรุ่นหรือสีได้ทุกเมื่อ โดยแตะที่ภาพรถ")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .model:
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 240 : 130), spacing: 12)], spacing: 12) {
                    ForEach(categories) { item in
                        Button { pick(item) } label: { modelCard(item) }
                            .buttonStyle(VehiclePressStyle())
                    }
                }
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        case .colour:
            if let style {
                VStack(spacing: 18) {
                    VehicleArtwork(url: style.imageURL, maxPixelSize: 900)
                        .frame(maxWidth: .infinity, maxHeight: 320)
                        .id(style.id)
                        .transition(.opacity)
                    Text(style.name)
                        .font(.headline)
                        .id("name-" + style.id)
                        .transition(.opacity)
                    colourChips
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: style.id)
            }
        case .done:
            if let style {
                VehicleArtwork(url: style.imageURL, maxPixelSize: 900)
                    .overlay { VehicleLights(style: style, isOn: lightsOn, maxPixelSize: 900) }
                    .frame(maxWidth: .infinity, maxHeight: 340)
                    .task {
                        // the bike greets its rider: lamps on a moment after the page shows
                        try? await Task.sleep(nanoseconds: reduceMotion ? 0 : 450_000_000)
                        lightsOn = true
                    }
            }
        }
    }

    private var colourChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(category?.styles ?? []) { item in
                    Button {
                        style = item
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        VehicleArtwork(url: item.imageURL, maxPixelSize: 240)
                            .frame(width: 76, height: 66)
                            .padding(6)
                            .background(AppTheme.graphite, in: AppTheme.controlShape)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(item.id == style?.id ? AppTheme.accent : .clear, lineWidth: 2)
                            )
                    }
                    .buttonStyle(VehiclePressStyle())
                    .accessibilityLabel(item.name)
                    .accessibilityAddTraits(item.id == style?.id ? .isSelected : [])
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private func modelCard(_ item: MotorCategory) -> some View {
        VStack(spacing: 8) {
            if let picture = item.styles.first?.imageURL {
                VehicleArtwork(url: picture, maxPixelSize: 360)
                    .frame(height: 104)
            }
            Text(item.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(AppTheme.graphite, in: AppTheme.panelShape)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .stroke(item.id == category?.id ? AppTheme.accent : .clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var buttons: some View {
        switch page {
        case .model:
            EmptyView()
        case .colour:
            Button("ดำเนินการต่อ") { save() }
                .buttonStyle(VehicleActionStyle())
                .disabled(style == nil)
        case .done:
            Button("เริ่มใช้งาน") { finish() }
                .buttonStyle(VehicleActionStyle())
        }
    }

    private func pick(_ item: MotorCategory) {
        UISelectionFeedbackGenerator().selectionChanged()
        category = item
        style = item.styles.first { $0.id == model.selectedStyle?.id } ?? item.styles.first
        page = .colour
    }

    private func save() {
        guard let style, let category else { return }
        model.selectStyle(style)
        if let dash = DashModel.all.first(where: { $0.id == category.name }) { BikeDataStore.shared.chooseModel(dash) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        page = .done
    }
}
