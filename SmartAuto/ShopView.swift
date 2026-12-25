import SwiftUI

/// The shop's button in the middle of the tab bar, over the shop's own tab: a round one that
/// stands a little above the bar, as long as another tab is open.
///
/// iOS 26 lights the open tab with a capsule of glass. The button then settles into the bar and
/// widens to that capsule, so it is the light itself instead of lying on top of it.
struct ShopTabButton: View {
    var isSelected: Bool
    /// The bar's top edge above the bottom of the screen.
    var barTop: CGFloat
    var action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let diameter: CGFloat = 56
    private static let isGlass: Bool = {
        if #available(iOS 26, *) { return true }
        return false
    }()

    private var isWide: Bool { isSelected && Self.isGlass }

    private var size: CGSize {
        // a little more than the system's own capsule, 54 high and at most 84 wide
        isWide ? CGSize(width: 90, height: 58) : CGSize(width: Self.diameter, height: Self.diameter)
    }

    private var bottom: CGFloat {
        guard Self.isGlass else { return barTop + 12 - Self.diameter }
        return isWide ? barTop - 31 - size.height / 2 : barTop + 6 - Self.diameter   // the bar is 62 high
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: "bag.fill")
                    .font(.system(size: isWide ? 18 : 22, weight: .semibold))
                if isWide {
                    Text("ร้านค้า")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.white)
            .frame(width: size.width, height: size.height)
            .background(AppTheme.accent, in: Capsule())
            .shadow(color: .black.opacity(isSelected ? 0 : 0.35), radius: 8, y: 3)
            // the whole middle of the bar, so a touch beside the circle opens the shop too
            .frame(minWidth: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(VehiclePressStyle())
        .padding(.bottom, bottom)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.8), value: isSelected)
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
