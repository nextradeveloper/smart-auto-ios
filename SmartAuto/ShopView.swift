import SwiftUI

/// The round button in the middle of the tab bar, over the shop's own tab.
struct ShopTabButton: View {
    static let diameter: CGFloat = 56
    /// How far it stands above the bar. The bar of iOS 26 is taller, so the button sits deeper in it.
    static var raise: CGFloat {
        if #available(iOS 26, *) { return 6 }
        return 12
    }

    var isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "bag.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(AppTheme.accent, in: Circle())
                // the whole middle of the bar, so a touch beside the circle opens the shop too
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("ร้านค้า")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// What the shop lists: a dash theme for each model whose dash takes our files.
enum ShopCatalog {
    /// Models the reports say are closed, or that sent none, are left out: a theme could not be installed there.
    static func models(in all: [DashModel], own: DashModel?) -> [DashModel] {
        let open = all.filter { $0.status == .works || $0.status == .trial }
        return open.filter { $0.id == own?.id } + open.filter { $0.id != own?.id }
    }

    /// Every word typed has to be in the model's name.
    static func search(_ models: [DashModel], query: String, only id: String?) -> [DashModel] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return models.filter { model in
            (id == nil || model.id == id)
                && words.allSatisfy { "ZONTES \(model.id)".range(of: $0, options: .caseInsensitive) != nil }
        }
    }
}

/// The shop. For now it says what is coming: a dash theme for each model.
struct ShopView: View {
    @EnvironmentObject private var model: ZontesAppModel
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var query = ""
    /// The model chosen in the filter; nil shows all.
    @State private var filter: String?

    private var own: DashModel? {
        DashModel.model(of: model.vehicleStyle, in: model.motorCatalog) ?? DashModel.saved
    }
    private var isBrowsing: Bool { filter == nil && query.allSatisfy(\.isWhitespace) }
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 260 : 150), spacing: 12, alignment: .top)]
    }

    var body: some View {
        let own = self.own
        let models = ShopCatalog.models(in: DashModel.all, own: own)
        let found = ShopCatalog.search(models, query: query, only: filter)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    filters(models)
                    if isBrowsing, let first = models.first {
                        VStack(alignment: .leading, spacing: 10) {
                            AppSectionTitle(title: String(localized: "แนะนำ"))
                            wideCard(first, isOwn: first.id == own?.id)
                        }
                    }
                    if found.isEmpty {
                        nothingFound
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            AppSectionTitle(title: String(localized: "ธีมจอแต่ละรุ่น"))
                            if found.count == 1 {
                                wideCard(found[0], isOwn: found[0].id == own?.id)
                            } else {
                                LazyVGrid(columns: columns, spacing: 12) {
                                    ForEach(found) { card($0) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .navigationTitle("ร้านค้า")
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("ค้นหารุ่นรถ")
            )
            .autocorrectionDisabled()
        }
        .task { try? await model.loadMotorCatalog() }
    }

    private func filters(_ models: [DashModel]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "ทั้งหมด"), id: nil)
                ForEach(models) { chip($0.id, id: $0.id) }
            }
            .padding(.horizontal, 18)
        }
        .padding(.horizontal, -18)   // scrolls to the edges of the screen
    }

    private func chip(_ title: String, id: String?) -> some View {
        let selected = filter == id
        return Button { filter = id } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(selected ? Color.black : Color.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(selected ? AppTheme.accent : AppTheme.graphite, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(VehiclePressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func wideCard(_ item: DashModel, isOwn: Bool) -> some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 6) {
                Text("ธีมจอ \(item.id)")
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if isOwn {
                    Text("สำหรับรถของคุณ")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text("เร็ว ๆ นี้")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(AppTheme.accent.opacity(0.14), in: Capsule())
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            artwork(item, size: 480)
                .frame(maxWidth: stacked ? .infinity : 168)
                .frame(height: 136)
        }
        .padding(16)
        .background(AppTheme.graphite, in: AppTheme.panelShape)
        .accessibilityElement(children: .combine)
    }

    private func card(_ item: DashModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            artwork(item, size: 360)
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                .padding(.bottom, 6)
            Text(item.id)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text("เร็ว ๆ นี้")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(AppTheme.surface, in: AppTheme.panelShape)
        .accessibilityElement(children: .combine)
    }

    /// The rider's own colour on their model, else the first one of the line-up.
    @ViewBuilder
    private func artwork(_ item: DashModel, size: Int) -> some View {
        let styles = model.motorCatalog.first { $0.name == item.id }?.styles ?? []
        if let style = styles.first(where: { $0.itemCode == model.vehicleStyle?.itemCode }) ?? styles.first {
            VehicleArtwork(url: style.imageURL, maxPixelSize: size)
        } else {
            Image(systemName: "motorcycle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }

    private var nothingFound: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.title).accessibilityHidden(true)
            Text("ไม่พบรุ่นที่ค้นหา").font(.subheadline)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .accessibilityElement(children: .combine)
    }
}
