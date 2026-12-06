import SwiftUI

/// The pump brands Thai riders fill at. Shown as a badge in the brand's colours with its name,
/// not the brand's logo artwork: the logos are other companies' trademarks (App Store 5.2.1).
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
        case .other: return "อื่น ๆ"
        }
    }

    var background: Color {
        switch self {
        case .ptt: return Color(red: 0.11, green: 0.30, blue: 0.62)
        case .bangchak: return Color(red: 0.0, green: 0.58, blue: 0.30)
        case .shell: return Color(red: 1.0, green: 0.82, blue: 0.0)
        case .caltex: return Color(red: 0.86, green: 0.10, blue: 0.16)
        case .pt: return Color(red: 0.0, green: 0.42, blue: 0.25)
        case .esso: return Color.white
        case .susco: return Color(red: 0.0, green: 0.25, blue: 0.55)
        case .pure: return Color(red: 0.96, green: 0.55, blue: 0.10)
        case .other: return Color(white: 0.16)
        }
    }

    var foreground: Color {
        switch self {
        case .shell: return Color(red: 0.85, green: 0.11, blue: 0.13)
        case .esso: return Color(red: 0.86, green: 0.0, blue: 0.14)
        default: return .white
        }
    }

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

/// A brand's badge: its colours and name in a rounded square, the size of a list icon.
struct FuelBrandBadge: View {
    let brand: FuelBrand?
    var size: CGFloat = 36

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill((brand ?? .other).background)
            .overlay {
                if let brand, brand != .other {
                    Text(brand.name)
                        .font(.system(size: size * 0.32, weight: .heavy))
                        .foregroundStyle(brand.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, size * 0.1)
                } else {
                    Image(systemName: "fuelpump.fill")
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .stroke(Color.white.opacity(brand == .esso ? 0 : 0.08), lineWidth: 0.5)
            }
            .frame(width: size, height: size)
            .accessibilityLabel(brand?.name ?? "ปั๊มน้ำมัน")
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
                        .frame(width: 56)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == brand ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 3)
        }
    }
}
