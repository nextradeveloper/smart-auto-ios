import SwiftUI

/// The pump brands Thai riders fill at.
enum FuelBrand: String, CaseIterable, Identifiable, Codable {
    case ptt, bangchak, shell, caltex, pt, esso, susco, pure, other

    var id: String { rawValue }

    /// The brand's own name, as on its sign.
    var name: String {
        switch self {
        case .ptt: return "PTT"
        case .bangchak: return "บางจาก"
        case .shell: return "Shell"
        case .caltex: return "Caltex"
        case .pt: return "PT"
        case .esso: return "Esso"
        case .susco: return "Susco"
        case .pure: return "PURE"
        case .other: return String(localized: "อื่น ๆ")
        }
    }

    var logoAssetName: String? { self == .other ? nil : "fuel-brand-\(rawValue)" }

    /// The brand in a station name from Maps or typed by the rider, if there is one.
    static func detect(_ station: String) -> FuelBrand? {
        let name = station.lowercased()
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let words = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if name.contains("ptt") || name.contains("ปตท") || name.contains("พีทีที") { return .ptt }
        if name.contains("bangchak") || name.contains("บางจาก") { return .bangchak }
        if name.contains("shell") || name.contains("เชลล์") { return .shell }
        if name.contains("caltex") || name.contains("คาลเท็กซ์") { return .caltex }
        if name.contains("esso") || name.contains("เอสโซ่") { return .esso }
        if name.contains("susco") || name.contains("ซัสโก้") { return .susco }
        if words.contains("pure") || name.contains("เพียว") { return .pure }
        if words.contains("pt") || name.contains("พีที") || name.contains("pt max") { return .pt }
        return nil
    }
}

/// Station logo shared by the picker and the fill-up history.
struct FuelBrandBadge: View {
    let brand: FuelBrand?
    var size: CGFloat = 36

    var body: some View {
        let logo = brand?.logoAssetName
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)

        shape.fill(logo == nil ? Color(white: 0.16) : .white)
            .frame(width: size, height: size)
            .overlay {
                if let logo {
                    Image(logo)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.12)
                } else {
                    Image(systemName: "fuelpump.fill")
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(brand?.name ?? String(localized: "ปั๊มน้ำมัน"))
    }
}

/// The brands in a row to pick from; tapping the chosen one again clears it.
struct FuelBrandPicker: View {
    @Binding var selection: FuelBrand?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(FuelBrand.allCases) { brand in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        selection = selection == brand ? nil : brand
                    } label: {
                        VStack(spacing: 6) {
                            FuelBrandBadge(brand: brand, size: 46)
                                .accessibilityHidden(true)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 46 * 0.26 + 3, style: .continuous)
                                        .stroke(AppTheme.accent, lineWidth: selection == brand ? 2 : 0)
                                        .padding(-3)
                                }
                            Text(brand.name)
                                .font(.caption2)
                                .foregroundStyle(selection == brand ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .frame(minWidth: 56)
                    }
                    .buttonStyle(VehiclePressStyle())
                    .accessibilityAddTraits(selection == brand ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 3)
        }
    }
}
