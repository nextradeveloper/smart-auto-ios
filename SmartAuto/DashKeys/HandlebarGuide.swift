import SwiftUI

enum HandlebarPad: String, CaseIterable {
    case v1 = "V1"
    case v2 = "V2"
    case joystickFuel = "ok-fuel"
    case x150 = "150X"

    init?(model: DashModel?) {
        guard let model else { return nil }
        switch model.id {
        case "368G", "368D", "368K", "350D", "350E": self = .v1
        case DashModel.g368ETC.id: self = .v2
        case "368E ETC", "703F": self = .joystickFuel
        case "150X": self = .x150
        default: return nil
        }
    }

    var asset: String { "handlebar-" + rawValue.lowercased() }
    var usesJoystick: Bool { self == .v2 || self == .joystickFuel }
    var first: HandlebarKey.Button { usesJoystick ? .ok : .mod }
    var prompts: [DashButtonTrial.Prompt] {
        usesJoystick ? [.ok, .up, .down, .left, .right] : [.mod, .set]
    }
    var imageSize: CGSize {
        self == .v1 ? CGSize(width: 1452, height: 1083) : CGSize(width: 1254, height: 1254)
    }
    var description: String {
        switch self {
        case .v1: String(localized: "ปุ่ม SET อยู่เหนือ MOD ทางขวาของแผงสวิตช์ซ้าย")
        case .v2, .joystickFuel: String(localized: "จอย OK ห้าทิศทางอยู่ด้านขวาล่างของแผงสวิตช์ซ้าย")
        case .x150: String(localized: "สวิตช์กระดกซ้ายบน กด SET ด้านบนหรือ MOD ด้านล่าง")
        }
    }

    /// Source image coordinates. SET on the V2 cruise rocker is unrelated.
    func face(for button: HandlebarKey.Button) -> CGRect? {
        switch (self, button) {
        case (.v1, .set): CGRect(x: 1190, y: 495, width: 198, height: 84)
        case (.v1, .mod): CGRect(x: 1182, y: 742, width: 198, height: 84)
        case (.v2, .ok), (.joystickFuel, .ok): CGRect(x: 793, y: 1021, width: 108, height: 106)
        case _ where usesJoystick && button.isDirection:
            // Highlight the requested edge on the same physical five-way switch.
            // Never move the highlight onto the cruise rocker above it.
            if let pad = face(for: .ok) {
                switch button {
                case .up: pad.divided(atDistance: pad.height * 0.45, from: .minYEdge).slice
                case .down: pad.divided(atDistance: pad.height * 0.45, from: .maxYEdge).slice
                case .left: pad.divided(atDistance: pad.width * 0.45, from: .minXEdge).slice
                case .right: pad.divided(atDistance: pad.width * 0.45, from: .maxXEdge).slice
                default: nil
                }
            } else { nil }
        case (.x150, .set): CGRect(x: 266, y: 128, width: 192, height: 169)
        case (.x150, .mod): CGRect(x: 266, y: 307, width: 192, height: 160)
        default: nil
        }
    }
}

/// The overlay shares the image's fitted bounds, including on narrow and landscape phones.
struct HandlebarIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pad: HandlebarPad
    let lit: HandlebarKey.Button?

    var body: some View {
        Image(pad.asset)
            .resizable()
            .overlay {
                GeometryReader { proxy in
                    if let lit, let face = pad.face(for: lit) {
                        let scale = proxy.size.width / pad.imageSize.width
                        let rim = RoundedRectangle(cornerRadius: face.height * scale * (pad == .v1 ? 0.46 : 0.24))
                        rim.fill(AppTheme.accent.opacity(0.32))
                            .overlay(rim.stroke(AppTheme.accent, lineWidth: 2.5))
                            .shadow(color: AppTheme.accent.opacity(0.85), radius: 5)
                            .frame(width: face.width * scale, height: face.height * scale)
                            .rotationEffect(.degrees(pad == .x150 ? 0 : pad == .v1 ? -3 : -6))
                            .position(x: face.midX * scale, y: face.midY * scale)
                            .id(lit)
                            .transition(.opacity)
                    }
                }
            }
            .aspectRatio(pad.imageSize.width / pad.imageSize.height, contentMode: .fit)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: lit)
            .accessibilityLabel(Text(pad.description))
    }
}

struct HandlebarTip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(AppTheme.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(AppTheme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Only suggest a key press during a test. The other phases explain the next app action.
struct HandlebarGuide: View {
    let pad: HandlebarPad
    let button: HandlebarKey.Button?
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            HandlebarIllustration(pad: pad, lit: button)
            HandlebarTip(text: text)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A preview is separate from the live test. Tapping it advances at the rider's own pace.
struct HandlebarPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    let pad: HandlebarPad
    var paired: PairedButtons?
    var showGuide = false
    var model: DashModel?

    private var example: (button: HandlebarKey.Button?, text: String) {
        if let bindings = paired?.bindings, !bindings.isEmpty {
            let binding = bindings[index % bindings.count]
            return (binding.prompt.highlight, "\(binding.prompt.pairingTitle(for: model)) · \(binding.action.title)")
        }
        if showGuide {
            let prompt = pad.prompts[index % pad.prompts.count]
            return (prompt.highlight, String(localized: "ตัวอย่าง · \(prompt.pairingTitle(for: model))"))
        }
        let second = !index.isMultiple(of: 2)
        let key: HandlebarKey.Button = pad.usesJoystick ? .ok : (second ? .set : .mod)
        let gesture: HandlebarGesture = pad.usesJoystick && second ? .long : .short
        let action = HandlebarMapping.action(key, gesture)
        return (key, "\(ButtonLegend.name(key, gesture)) · \(action.title)")
    }

    var body: some View {
        let item = example
        Button { index += 1 } label: {
            HandlebarGuide(pad: pad, button: item.button, text: item.text)
        }
        .buttonStyle(.plain)
        .accessibilityHint("แตะเพื่อดูตัวอย่างถัดไป")
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_500_000_000) } catch { return }
                index += 1
            }
        }
    }
}

struct LiveSwitch: View {
    let pad: HandlebarPad
    let ready: Bool
    let lastKey: HandlebarKey?
    let presses: Int
    @State private var recent: HandlebarKey?
    @State private var next: HandlebarKey.Button?

    var body: some View {
        let target = next ?? pad.first
        HandlebarGuide(pad: pad, button: ready ? (recent?.button ?? target) : nil,
                       text: tip(for: target))
            .task(id: presses) {
                guard let lastKey, ready else { return }
                recent = lastKey
                do { try await Task.sleep(nanoseconds: 850_000_000) } catch { return }
                next = pad.usesJoystick ? .ok : (lastKey.button == .mod ? .set : .mod)
                recent = nil
            }
            .onChange(of: ready) { if !$0 { recent = nil; next = nil } }
    }

    private func tip(for target: HandlebarKey.Button) -> String {
        if !ready { return String(localized: "รอให้ตัวส่งปุ่มพร้อมก่อน") }
        if let recent { return String(localized: "รับสัญญาณ \(recent.button.rawValue) แล้ว") }
        if target == .ok { return String(localized: "กดตรงกลางจอย OK สั้น ๆ") }
        return String(localized: "กด \(target.rawValue) สั้น ๆ หนึ่งครั้ง")
    }
}
