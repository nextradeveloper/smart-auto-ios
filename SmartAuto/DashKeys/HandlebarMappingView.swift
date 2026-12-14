import SwiftUI

/// Settings › Handlebar buttons › Button actions: what each press does in CarPlay.
struct HandlebarMappingView: View {
    /// Tells the screen that opened this one to read the mapping again.
    var onChange: () -> Void = {}
    @State private var revision = 0

    var body: some View {
        List {
            ForEach(HandlebarKey.Button.forModel(BikeDataStore.shared.profile.model), id: \.self) { button in
                Section {
                    ForEach(HandlebarGesture.allCases) { gesture in
                        Picker(selection: binding(button, gesture)) {
                            ForEach(HandlebarAction.allCases) { action in
                                Label(action.title, systemImage: action.symbol).tag(action)
                            }
                        } label: {
                            Text(gesture.title)
                        }
                        .pickerStyle(.menu)
                    }
                } header: {
                    Text(button.isDirection ? button.displayName : String(localized: "ปุ่ม \(button.displayName)"))
                } footer: {
                    footer(button)
                }
            }

            Section {
                Button("คืนค่าเริ่มต้น") {
                    HandlebarMapping.reset()
                    changed()
                }
                .disabled(HandlebarMapping.isDefault)
            }
        }
        .id(revision)
        .appListStyle()
        .navigationTitle("หน้าที่ของปุ่ม")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func footer(_ button: HandlebarKey.Button) -> some View {
        let notes = [
            button == .set ? String(localized: "SET ค้าง = เมนูตั้งค่าของรถ") : nil,
            HandlebarMapping.usesDouble(button)
                ? String(localized: "ใช้กดสองครั้ง กดครั้งเดียวจะช้าลงเล็กน้อย") : nil,
        ].compactMap { $0 }
        if !notes.isEmpty {
            Text(notes.joined(separator: " "))
        }
    }

    private func binding(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> Binding<HandlebarAction> {
        Binding(
            get: { HandlebarMapping.action(button, gesture) },
            set: { action in
                HandlebarMapping.set(action, for: button, gesture)
                UISelectionFeedbackGenerator().selectionChanged()
                changed()
            }
        )
    }

    private func changed() {
        revision += 1
        onChange()
    }
}
