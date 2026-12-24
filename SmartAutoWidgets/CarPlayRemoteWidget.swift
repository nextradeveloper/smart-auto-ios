import ActivityKit
import SwiftUI
import WidgetKit

struct CarPlayRemoteWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CarPlayRemoteAttributes.self) { context in
            VStack(alignment: .leading, spacing: 4) {
                Label("CarPlay", systemImage: "car.fill").font(.headline)
                RemotePad(context: context)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { RemotePad(context: context) }
            } compactLeading: {
                Image(systemName: "car.fill")
            } compactTrailing: {
                Image(systemName: "dot.radiowaves.left.and.right")
            } minimal: {
                Image(systemName: "car.fill")
            }
        }
    }
}

private struct RemotePad: View {
    let context: ActivityViewContext<CarPlayRemoteAttributes>

    private func key(_ action: RemoteButton, _ icon: String, _ label: LocalizedStringKey) -> some View {
        Button(intent: CarPlayRemoteIntent(action, session: context.attributes.session)) {
            Image(systemName: icon).frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(Text(label))
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                key(.left, "arrow.left", "ซ้าย")
                key(.up, "arrow.up", "ขึ้น")
                key(.select, "checkmark", "ตกลง")
                key(.down, "arrow.down", "ลง")
                key(.right, "arrow.right", "ขวา")
            }
            HStack(spacing: 4) {
                key(.answer, "phone.fill", "รับสาย").tint(.green)
                key(.hangUp, "phone.down.fill", "วางสาย").tint(.red)
                key(.playPause, "playpause.fill", "เล่นหรือพักเพลง")
                key(.pause, "pause.fill", "พักเพลง")
                key(.mute, context.state.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    context.state.muted ? "เปิดเสียงเพลง" : "ปิดเสียงเพลง")
            }
        }
    }
}
