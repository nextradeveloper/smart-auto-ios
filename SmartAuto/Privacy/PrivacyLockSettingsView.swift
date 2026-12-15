import SwiftUI

/// Account → passcode lock: set it, choose what it locks, Face ID, change or turn it off.
struct PrivacyLockSettingsView: View {
    @ObservedObject private var lock = PrivacyLock.shared
    @State private var setup: PasscodeSetupView.Purpose?
    @State private var confirmsTurnOff = false

    var body: some View {
        List {
            if lock.hasPasscode {
                Section("ล็อก") {
                    ForEach(PrivacyArea.allCases) { area in
                        Toggle(area.title, isOn: Binding(get: { lock.areas.contains(area) },
                                                         set: { lock.setArea(area, locked: $0) }))
                    }
                }
                if let name = lock.biometry.displayName {
                    Section {
                        Toggle(String(localized: "ปลดล็อกด้วย \(name)"),
                               isOn: Binding(get: { lock.usesBiometrics && !lock.biometryChanged },
                                             set: { on in Task { await lock.setBiometrics(on) } }))
                    }
                }
                Section {
                    Button("เปลี่ยนรหัส") { setup = .change }
                    Button("ปิดรหัส", role: .destructive) { confirmsTurnOff = true }
                }
            } else {
                Section {
                    Button("ตั้งรหัส") { setup = .create }
                } footer: {
                    Text("ล็อกกล้องรถและทริป")
                }
            }
        }
        .appListStyle()
        .tint(AppTheme.accent)
        .navigationTitle("ล็อกด้วยรหัส")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $setup) { purpose in
            PasscodeSetupView(purpose: purpose)
        }
        .confirmationDialog("ปิดรหัส?", isPresented: $confirmsTurnOff, titleVisibility: .visible) {
            Button("ปิดรหัส", role: .destructive) { lock.removePasscode() }
            Button("ยกเลิก", role: .cancel) {}
        } message: {
            Text("กล้องรถและทริปจะเปิดดูได้โดยไม่ต้องใส่รหัส")
        }
        .privacyLocked(nil)
    }
}

/// New passcode, typed twice.
struct PasscodeSetupView: View {
    enum Purpose: String, Identifiable {
        case create, change
        var id: String { rawValue }
    }

    let purpose: Purpose
    @Environment(\.dismiss) private var dismiss
    @State private var first: String?
    @State private var code = ""
    @State private var message: String?
    @State private var shakes = 0
    @State private var saveFailure: String?

    var body: some View {
        NavigationStack {
            PasscodePrompt(title: title, message: message, code: $code, shakes: shakes, onComplete: enter) {
                EmptyView()
            }
            .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
            .navigationTitle(purpose == .create ? String(localized: "ตั้งรหัส") : String(localized: "เปลี่ยนรหัส"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ยกเลิก") { dismiss() }
                }
            }
            .alert("บันทึกรหัสไม่ได้", isPresented: Binding(get: { saveFailure != nil },
                                                          set: { if !$0 { saveFailure = nil } })) {
                Button("ตกลง", role: .cancel) { saveFailure = nil }
            } message: {
                Text(saveFailure ?? "")
            }
        }
        .preferredColorScheme(.dark)
        .tint(AppTheme.accent)
    }

    private var title: String {
        if first != nil { return String(localized: "ใส่รหัสอีกครั้ง") }
        return purpose == .create ? String(localized: "ตั้งรหัส 6 หลัก") : String(localized: "ใส่รหัสใหม่")
    }

    private func enter(_ entered: String) {
        code = ""
        guard let first else {
            if Passcode.isWeak(entered) {
                fail(String(localized: "รหัสนี้เดาง่าย ลองรหัสอื่น"))
            } else {
                message = nil
                first = entered
            }
            return
        }
        guard entered == first else {
            self.first = nil
            fail(String(localized: "รหัสไม่ตรงกัน ตั้งใหม่อีกครั้ง"))
            return
        }
        do {
            try PrivacyLock.shared.setPasscode(entered)
            PasscodeHaptics.success()
            dismiss()
        } catch {
            self.first = nil
            saveFailure = error.localizedDescription
        }
    }

    private func fail(_ text: String) {
        message = text
        PasscodeHaptics.failure()
        shakes += 1
    }
}
