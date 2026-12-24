import SwiftUI

/// Settings › Handlebar buttons › Button actions: what each press does in CarPlay on the dash.
struct HandlebarMappingView: View {
    /// Tells the screen that opened this one to read the mapping again.
    var onChange: () -> Void = {}
    @State private var revision = 0
    @ObservedObject private var sync = DashCarPlaySettings.shared

    var body: some View {
        List {
            ForEach(DashModel.savedButtons, id: \.self) { button in
                Section {
                    ForEach(HandlebarGesture.of(button)) { gesture in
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
                    Text(button.isDirection ? button.title : String(localized: "ปุ่ม \(button.rawValue)"))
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
            } footer: {
                if DashCarPlay.isInstalled { Text(sync.text) }
            }
        }
        .id(revision)
        .appListStyle()
        .navigationTitle("หน้าที่ของปุ่ม")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { sync.send() }
        .onDisappear { sync.send() }
    }

    @ViewBuilder
    private func footer(_ button: HandlebarKey.Button) -> some View {
        let notes = [
            button == .set ? String(localized: "SET ค้าง = เมนูตั้งค่าของรถ") : nil,
            HandlebarMapping.isChosen(button, .double) && HandlebarMapping.action(button, .double) != .none
                ? String(localized: "ใช้กดสองครั้ง กดครั้งเดียวจะช้าลงเล็กน้อย") : nil,
            button == .set && !HandlebarMapping.isChosen(.set, .double)
                ? String(localized: "กดสองครั้งใช้กับรถที่ไม่มีปุ่ม OK และ BACK") : nil,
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
