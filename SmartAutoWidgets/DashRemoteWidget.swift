import ActivityKit
import SwiftUI
import WidgetKit

/// The remote for CarPlay on the dash. The three buttons used all the time are the large ones.
struct DashRemoteWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DashRemoteAttributes.self) { context in
            VStack(alignment: .leading, spacing: 6) {
                DashRemoteTitle(note: context.state.note)
                DashRemotePad()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { DashRemotePad() }
            } compactLeading: {
                Image(systemName: "car.fill")
            } compactTrailing: {
                Image(systemName: context.state.note == .ready ? "dpad.fill" : "exclamationmark.triangle.fill")
            } minimal: {
                Image(systemName: "car.fill")
            }
        }
    }
}

private struct DashRemoteTitle: View {
    let note: DashRemoteNote

    var body: some View {
        switch note {
        case .ready: label("CarPlay", "car.fill")
        case .openPage: label("เปิดหน้า Connection บนจอ", "exclamationmark.triangle.fill")
        case .offline: label("ต่อจอรถไม่ได้", "wifi.slash")
        case .outdated: label("เปิดแอปเพื่ออัปเดตจอ", "exclamationmark.triangle.fill")
        }
    }

    private func label(_ text: LocalizedStringKey, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1)
    }
}

private struct DashRemotePad: View {
    private func key(_ button: DashRemoteButton, _ symbol: String, _ label: LocalizedStringKey, height: CGFloat) -> some View {
        Button(intent: DashRemoteIntent(button)) {
            Image(systemName: symbol)
                .font(height > 45 ? .title2.weight(.bold) : .body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.fill.secondary, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityLabel(Text(label))
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                key(.previous, "chevron.up", "รายการก่อนหน้า", height: 54)
                key(.select, "smallcircle.filled.circle", "เลือก", height: 54)
                key(.next, "chevron.down", "รายการถัดไป", height: 54)
            }
            HStack(spacing: 6) {
                key(.back, "chevron.backward", "ย้อนกลับ", height: 38)
                key(.home, "house.fill", "หน้าหลัก CarPlay", height: 38)
                key(.voice, "mic.fill", "Siri", height: 38)
            }
        }
    }
}
