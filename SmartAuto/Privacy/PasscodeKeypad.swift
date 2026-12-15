import LocalAuthentication
import SwiftUI
import UIKit

/// Title, six dots and the number pad, shared by the lock screen and passcode set-up.
/// Calls `onComplete` once the sixth digit is in; the caller clears `code` afterwards.
struct PasscodePrompt<Footer: View>: View {
    private let title: String
    /// One line under the dots; its space is kept so the layout never jumps.
    private let message: String?
    private let isDisabled: Bool
    private let biometry: LABiometryType?
    private let onBiometry: () -> Void
    @Binding private var code: String
    /// Bump to shake the dots after a wrong code.
    private let shakes: Int
    private let onComplete: (String) -> Void
    private let footer: () -> Footer

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, message: String?, isDisabled: Bool = false,
         biometry: LABiometryType? = nil, onBiometry: @escaping () -> Void = {},
         code: Binding<String>, shakes: Int, onComplete: @escaping (String) -> Void,
         @ViewBuilder footer: @escaping () -> Footer) {
        self.title = title
        self.message = message
        self.isDisabled = isDisabled
        self.biometry = biometry
        self.onBiometry = onBiometry
        _code = code
        self.shakes = shakes
        self.onComplete = onComplete
        self.footer = footer
    }

    var body: some View {
        GeometryReader { proxy in
            let key = min(78, max(58, (proxy.size.height - 250) / 4.9))
            VStack(spacing: 0) {
                Spacer(minLength: 12)
                Image(systemName: "lock.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 48, height: 48)
                    .background(AppTheme.graphite, in: Circle())
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .padding(.top, 14)
                    .accessibilityAddTraits(.isHeader)
                PasscodeDots(count: code.count)
                    .modifier(Shake(progress: CGFloat(shakes)))
                    .animation(reduceMotion ? nil : .linear(duration: 0.42), value: shakes)
                    .padding(.top, 22)
                Text(message ?? " ")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 36)
                    .padding(.top, 12)
                    .padding(.horizontal, 24)
                    .accessibilityHidden(message == nil)
                Spacer(minLength: 12)
                PasscodeKeypad(keySize: key, canDelete: !code.isEmpty, biometry: biometry,
                               onDigit: enter, onDelete: { _ = code.popLast() }, onBiometry: onBiometry)
                    .disabled(isDisabled)
                    .opacity(isDisabled ? 0.35 : 1)
                footer()
                    .frame(minHeight: 44)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func enter(_ digit: Int) {
        guard code.count < Passcode.length else { return }
        code.append(String(digit))
        guard code.count == Passcode.length else { return }
        let entered = code
        // Let the sixth dot fill before the answer replaces the screen or shakes it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { onComplete(entered) }
    }
}

struct PasscodeDots: View {
    let count: Int

    var body: some View {
        HStack(spacing: 20) {
            ForEach(0..<Passcode.length, id: \.self) { index in
                Circle()
                    .fill(index < count ? Color.white : Color.clear)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.6), lineWidth: 1.5))
                    .frame(width: 13, height: 13)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("รหัส"))
        .accessibilityValue(Text(verbatim: "\(count)/\(Passcode.length)"))
    }
}

private struct PasscodeKeypad: View {
    let keySize: CGFloat
    let canDelete: Bool
    let biometry: LABiometryType?
    let onDigit: (Int) -> Void
    let onDelete: () -> Void
    let onBiometry: () -> Void

    private var rows: [[Int]] { [[1, 2, 3], [4, 5, 6], [7, 8, 9]] }
    private var spacing: CGFloat { keySize * 0.3 }

    var body: some View {
        VStack(spacing: spacing * 0.6) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: spacing) {
                    ForEach(row, id: \.self) { digit in key(digit) }
                }
            }
            HStack(spacing: spacing) {
                if let biometry, let name = biometry.displayName {
                    Button(action: onBiometry) {
                        Image(systemName: biometry.symbol)
                            .font(.system(size: keySize * 0.36, weight: .regular))
                            .frame(width: keySize, height: keySize)
                            .contentShape(Circle())
                    }
                    .buttonStyle(KeypadIconStyle())
                    .accessibilityLabel(Text(String(localized: "ปลดล็อกด้วย \(name)")))
                } else {
                    Color.clear.frame(width: keySize, height: keySize)
                }
                key(0)
                Button(action: onDelete) {
                    Image(systemName: "delete.left")
                        .font(.system(size: keySize * 0.3, weight: .regular))
                        .frame(width: keySize, height: keySize)
                        .contentShape(Circle())
                }
                .buttonStyle(KeypadIconStyle())
                .opacity(canDelete ? 1 : 0)
                .disabled(!canDelete)
                .accessibilityLabel(Text("ลบ"))
            }
        }
    }

    private func key(_ digit: Int) -> some View {
        Button { onDigit(digit) } label: {
            Text(verbatim: "\(digit)")
                .font(.system(size: keySize * 0.42, weight: .regular, design: .rounded))
                .frame(width: keySize, height: keySize)
        }
        .buttonStyle(KeypadDigitStyle())
    }
}

private struct KeypadDigitStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(Circle().fill(configuration.isPressed ? Color.white.opacity(0.32) : AppTheme.graphite))
            .contentShape(Circle())
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            }
    }
}

private struct KeypadIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.45 : 0.9))
    }
}

/// Side-to-side shake; `progress` goes up by one per shake.
private struct Shake: GeometryEffect {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 9 * sin(progress * .pi * 6), y: 0))
    }
}

enum PasscodeHaptics {
    static func failure() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}
