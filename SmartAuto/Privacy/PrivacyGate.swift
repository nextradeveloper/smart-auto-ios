import SwiftUI

extension View {
    /// Shows the passcode screen instead of this view while `area` is locked, and hides the view
    /// from the app switcher. `nil` guards the lock's own settings.
    func privacyLocked(_ area: PrivacyArea?) -> some View {
        modifier(PrivacyGate(area: area))
    }
}

private struct PrivacyGate: ViewModifier {
    let area: PrivacyArea?
    @ObservedObject private var lock = PrivacyLock.shared
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder
    func body(content: Content) -> some View {
        if lock.isLocked(area) {
            PrivacyLockScreen(area: area)
        } else {
            content.overlay {
                if lock.isProtected(area), scenePhase != .active {
                    PrivacyShield()
                }
            }
        }
    }
}

/// Covers protected content while iOS takes the app-switcher picture.
private struct PrivacyShield: View {
    var body: some View {
        ZStack {
            AppTheme.background
            Image(systemName: "lock.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct PrivacyLockScreen: View {
    let area: PrivacyArea?
    @ObservedObject private var lock = PrivacyLock.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var code = ""
    @State private var message: String?
    @State private var shakes = 0
    @State private var asksReset = false
    @State private var resetFailure: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let wait = lock.waitRemaining(at: timeline.date)
            let biometry = lock.biometryForUnlock(at: timeline.date)
            PasscodePrompt(title: String(localized: "ใส่รหัส"),
                           message: wait.map(Self.waitText) ?? message ?? changedBiometryText,
                           isDisabled: wait != nil,
                           biometry: biometry,
                           onBiometry: { Task { await lock.unlockWithBiometrics() } },
                           code: $code, shakes: shakes, onComplete: submit) {
                Button("ลืมรหัส?") { asksReset = true }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .navigationTitle(area?.title ?? String(localized: "ล็อกด้วยรหัส"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: offerBiometrics)
        .onChange(of: scenePhase) { phase in
            if phase == .active { offerBiometrics() }
        }
        .confirmationDialog("ลืมรหัส?", isPresented: $asksReset, titleVisibility: .visible) {
            Button("ลบทริปและล้างรหัส", role: .destructive, action: reset)
            Button("ยกเลิก", role: .cancel) {}
        } message: {
            Text("ล้างรหัสได้ แต่ทริปทั้งหมดในเครื่องจะถูกลบ")
        }
        .alert("ล้างรหัสไม่ได้", isPresented: Binding(get: { resetFailure != nil },
                                                      set: { if !$0 { resetFailure = nil } })) {
            Button("ตกลง", role: .cancel) { resetFailure = nil }
        } message: {
            Text(resetFailure ?? "")
        }
    }

    private var changedBiometryText: String? {
        guard lock.biometryChanged, let name = lock.biometry.displayName else { return nil }
        return String(localized: "ใส่รหัสเพื่อเปิด \(name) อีกครั้ง")
    }

    /// Face ID straight away, once per lock: cancelling it leaves the keypad.
    private func offerBiometrics() {
        guard scenePhase == .active, lock.biometryOfferedForLock != lock.lockNumber,
              lock.biometryForUnlock(at: Date()) != nil else { return }
        lock.biometryOfferedForLock = lock.lockNumber
        Task { await lock.unlockWithBiometrics() }
    }

    private func submit(_ entered: String) {
        code = ""
        switch lock.unlock(with: entered) {
        case .unlocked:
            message = nil
        case let .wrong(attemptsLeft):
            message = attemptsLeft <= 2
                ? String(localized: "รหัสไม่ถูกต้อง · เหลือ \(attemptsLeft) ครั้ง")
                : String(localized: "รหัสไม่ถูกต้อง")
            fail()
        case .wait:
            message = nil
            fail()
        }
    }

    private func fail() {
        PasscodeHaptics.failure()
        shakes += 1
    }

    private func reset() {
        do { try lock.resetDeletingTrips() } catch { resetFailure = error.localizedDescription }
    }

    private static func waitText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        let clock = String(format: "%d:%02d", total / 60, total % 60)
        return String(localized: "ลองอีกครั้งใน \(clock)")
    }
}
