import SwiftUI
import UIKit

/// The bottom bar on iOS 26 and later. The system's own bar always lights the chosen tab, also
/// behind the shop's round button, so it is made invisible and this one is drawn in its place.
/// The system's bar still lays the pages out above it. Earlier versions keep the system's bar.
@available(iOS 26, *)
struct GlassTabBar: View {
    struct Item: Identifiable {
        let id: Int
        let icon: Image
        let title: LocalizedStringKey
    }

    static let height: CGFloat = 62

    /// Left to right; nil leaves the place of the shop's round button free.
    let items: [Item?]
    @Binding var selection: Int
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                if let item = items[index] {
                    button(item)
                } else {
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
        }
        .padding(4)
        .frame(height: Self.height)
        .glassEffect(.regular, in: Capsule())
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: selection)
        .padding(.horizontal, 21)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func button(_ item: Item) -> some View {
        let selected = selection == item.id
        return Button { selection = item.id } label: {
            VStack(spacing: 5) {
                item.icon
                Text(item.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? AppTheme.accent : Color.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.black.opacity(0.4))
                        .matchedGeometryEffect(id: "selection", in: highlight)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            item.icon
            Text(item.title)
        }
    }
}

/// Makes the system's tab bar around this view invisible, leaving its place in the layout.
/// `isHidden` turns true once that is done, so there is never a moment without a bar.
struct SystemTabBarHider: UIViewRepresentable {
    /// Only makes SwiftUI look again when the tab changes.
    let selection: Int
    @Binding var isHidden: Bool

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onHide = { if !isHidden { isHidden = true } }
        probe.hideBar()
    }

    final class Probe: UIView {
        var onHide: () -> Void = {}
        /// Kept, because the page this view is on leaves the window when another tab is open.
        private weak var tabs: UITabBarController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            hideBar()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            hideBar()
        }

        func hideBar() {
            if tabs == nil {
                tabs = sequence(first: self as UIResponder, next: { $0.next })
                    .first { $0 is UITabBarController } as? UITabBarController
            }
            guard let tabs else { return }
            if tabs.tabBar.alpha != 0 { tabs.tabBar.alpha = 0 }
            // not while SwiftUI is updating
            DispatchQueue.main.async { [weak self] in self?.onHide() }
        }
    }
}
