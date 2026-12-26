import SwiftUI

/// The dash tab's switch for the remote on the Lock Screen.
@available(iOS 18.0, *)
struct DashRemoteRow: View {
    @ObservedObject private var remote = DashRemote.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { remote.isOn || remote.isWorking },
                set: { on in if on { Task { await remote.turnOn() } } else { remote.turnOff() } }
            )) {
                HStack(spacing: 8) {
                    Text("รีโมทบนหน้าล็อก").font(.body.weight(.medium))
                    if remote.isWorking { ProgressView().controlSize(.small) }
                }
            }
            .disabled(remote.isWorking)
            if !note.isEmpty {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var note: String {
        if !remote.problem.isEmpty { return remote.problem }
        guard remote.isOn else { return "" }
        return DashRemote.isAllowed ? String(localized: "เปิดแอปหนึ่งครั้งหลังเปิดกุญแจ")
            : String(localized: "เปิด \"กิจกรรมสด\" ให้แอปในการตั้งค่า iPhone")
    }
}
