import SwiftUI

enum AppTheme {
    static let background = Color.black
    static let surface = Color(red: 0.115, green: 0.12, blue: 0.13)
    static let graphite = Color(red: 0.145, green: 0.15, blue: 0.165)
    static let vehicleBackdrop = LinearGradient(
        stops: [.init(color: Color(red: 0.092, green: 0.098, blue: 0.11), location: 0),
                .init(color: Color(white: 0.055), location: 0.45),
                .init(color: background, location: 1)],
        startPoint: .top, endPoint: .bottom
    )
    static let accent = Color.cyan
    static let cornerRadius: CGFloat = 16
    static let panelShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    static let controlShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
}

struct AppPanel<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .background(AppTheme.surface, in: AppTheme.panelShape)
    }
}

struct AppSectionTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline.weight(.semibold))
            Spacer(minLength: 8)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct AppRowIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(.white.opacity(0.82))
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Shared treatment for the app's settings and information lists.
    func appListStyle() -> some View {
        self
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 48)
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
    }
}

/// Static placeholders avoid continuous animation and respect Reduce Motion by default.
struct SkeletonBlock: View {
    var body: some View {
        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
            .fill(AppTheme.surface)
            .accessibilityHidden(true)
    }
}

struct VehiclePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Main actions on pairing, setup and vehicle pages.
struct VehicleActionStyle: ButtonStyle {
    var secondary = false
    var stop = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let fill = secondary ? AppTheme.graphite : (stop ? Color.red : AppTheme.accent)
        return configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(secondary || stop ? Color.white : Color.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(fill, in: AppTheme.controlShape)
            .contentShape(AppTheme.controlShape)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// A navigation row with an optional reading. Keep long translations and large values visible.
struct AppLinkRow: View {
    let title: String
    let symbol: String
    var value = ""

    var body: some View {
        HStack(spacing: 12) {
            AppRowIcon(symbol: symbol)
            if value.isEmpty {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(title).fixedSize()
                        Spacer(minLength: 0)
                        reading.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                        reading
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .font(.body.weight(.medium))
        .foregroundStyle(Color.primary)
        .padding(.vertical, 6)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var reading: some View {
        Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
    }
}

struct AppReadingRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let value: String

    var body: some View {
        let stack = textSize.isAccessibilitySize
        let layout = stack
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            if !stack { Spacer(minLength: 0) }
            Text(value)
                .font(.body.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(stack ? .leading : .trailing)
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }
}
