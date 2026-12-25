import SwiftUI

/// The round button in the middle of the tab bar; it opens the shop.
struct ShopTabButton: View {
    static let diameter: CGFloat = 56
    /// How far it stands above the bar. The bar of iOS 26 is taller, so the button sits deeper in it.
    static var raise: CGFloat {
        if #available(iOS 26, *) { return 6 }
        return 12
    }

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
    }
}

/// The shop, over whichever tab is open. For now it only says what is coming: a theme for each model's dash.
struct ShopView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Image(systemName: "paintpalette")
                    .font(.system(size: 52))
                    .foregroundStyle(AppTheme.accent)
                Text("ธีมจอแต่ละรุ่น")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("เร็ว ๆ นี้")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
            .navigationTitle("ร้านค้า")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { dismiss() }
                }
            }
        }
    }
}
