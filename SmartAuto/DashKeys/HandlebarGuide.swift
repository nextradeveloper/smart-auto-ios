import SwiftUI

enum HandlebarPad: String, CaseIterable {
    case v1 = "V1"
    case v2 = "V2"

    init?(model: DashModel?) {
        guard let model else { return nil }
        switch model.id {
        case "368G": self = .v1
        case DashModel.g368ETC.id: self = .v2
        default: return nil
        }
    }

    var asset: String { self == .v1 ? "handlebar-v1" : "handlebar-v2" }
    var first: HandlebarKey.Button { self == .v1 ? .mod : .ok }

    /// Key faces in the two source images. SET on the V2 cruise rocker is unrelated.
    func face(for button: HandlebarKey.Button) -> CGRect? {
        switch (self, button) {
        case (.v1, .set): CGRect(x: 1190, y: 495, width: 198, height: 84)
        case (.v1, .mod): CGRect(x: 1182, y: 742, width: 198, height: 84)
        case (.v2, .ok): CGRect(x: 793, y: 1021, width: 108, height: 106)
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
                        let scale = proxy.size.width / (pad == .v1 ? 1452 : 1254)
                        let rim = RoundedRectangle(cornerRadius: face.height * scale * (pad == .v1 ? 0.46 : 0.24))
                        rim.fill(AppTheme.accent.opacity(0.32))
                            .overlay(rim.stroke(AppTheme.accent, lineWidth: 2.5))
                            .shadow(color: AppTheme.accent.opacity(0.85), radius: 5)
                            .frame(width: face.width * scale, height: face.height * scale)
                            .rotationEffect(.degrees(pad == .v1 ? -3 : -6))
                            .position(x: face.midX * scale, y: face.midY * scale)
                            .id(lit)
                            .transition(.opacity)
                    }
                }
            }
            .aspectRatio(pad == .v1 ? CGFloat(1452) / 1083 : 1, contentMode: .fit)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: lit)
            .accessibilityLabel(pad == .v1 ? "แผงปุ่ม V1 มี SET อยู่เหนือ MOD" : "แผงปุ่ม V2 มีจอย OK ด้านขวาล่าง")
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
    @State private var second = false
    let pad: HandlebarPad

    var body: some View {
        let key: HandlebarKey.Button = pad == .v2 ? .ok : (second ? .set : .mod)
        let gesture: HandlebarGesture = pad == .v2 && second ? .long : .short
        let action = HandlebarMapping.action(key, gesture)
        let label = ButtonLegend.name(key, gesture)
        Button { second.toggle() } label: {
            HandlebarGuide(pad: pad, button: key, text: "\(label) · \(action.title)")
        }
        .buttonStyle(.plain)
        .accessibilityHint("แตะเพื่อดูตัวอย่างถัดไป")
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_500_000_000) } catch { return }
                second.toggle()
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
                next = pad == .v2 ? .ok : (lastKey.button == .mod ? .set : .mod)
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
