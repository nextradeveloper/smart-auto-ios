import SwiftUI

/// The rider's left handlebar switch as a picture of the real one, by model.
enum HandlebarPhoto: String, CaseIterable {
    /// SET above MOD beside the switch block.
    case v1 = "handlebar-v1"
    /// The ETC switch: 5-way joystick with OK (fog-light key).
    case v2 = "handlebar-v2"
    /// The ETC switch with a FUEL key.
    case okFuel = "handlebar-ok-fuel"
    /// A SET / MOD rocker.
    case x150 = "handlebar-150x"

    /// The model's switch; a model added later (DashConfig) gets the one of its kind.
    init?(model: DashModel?) {
        guard let model else { return nil }
        switch model.id {
        case "368G", "368D", "368K", "350D", "350E": self = .v1
        case "368G ETC (2026)": self = .v2
        case "368E ETC", "703F": self = .okFuel
        case "150X": self = .x150
        default: self = model.pad == .joystick ? .v2 : .v1
        }
    }

    /// The picture's size in pixels as drawn; the faces below are in these pixels.
    private var drawn: CGSize {
        self == .v1 ? CGSize(width: 1452, height: 1083) : CGSize(width: 1254, height: 1254)
    }

    var aspect: CGFloat { drawn.width / drawn.height }

    /// Where the button is, as fractions of the picture; nil when this switch has none of it.
    /// (The SET on the ETC switch's cruise rocker is not the dash's SET.)
    func face(of button: HandlebarKey.Button) -> CGRect? {
        let rect: CGRect
        switch (self, button) {
        case (.v1, .set): rect = CGRect(x: 1190, y: 495, width: 198, height: 84)
        case (.v1, .mod): rect = CGRect(x: 1182, y: 742, width: 198, height: 84)
        case (.v2, .ok), (.okFuel, .ok): rect = CGRect(x: 793, y: 1021, width: 108, height: 106)
        case (.x150, .set): rect = CGRect(x: 266, y: 128, width: 192, height: 169)
        case (.x150, .mod): rect = CGRect(x: 266, y: 307, width: 192, height: 160)
        default: return nil
        }
        return CGRect(x: rect.minX / drawn.width, y: rect.minY / drawn.height,
                      width: rect.width / drawn.width, height: rect.height / drawn.height)
    }

    /// The buttons' slant in the picture.
    fileprivate var tilt: Double {
        switch self {
        case .v1: -3
        case .x150: 0
        case .v2, .okFuel: -6
        }
    }

    /// Corner radius over the button's height.
    fileprivate var roundness: CGFloat { self == .v1 ? 0.46 : 0.24 }
}

/// The picture with the pressed button lit; it fits the height it is given.
struct HandlebarPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let photo: HandlebarPhoto
    var lit: HandlebarKey.Button?

    var body: some View {
        Image(photo.rawValue)
            .resizable()
            .aspectRatio(photo.aspect, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    if let lit, let face = photo.face(of: lit) {
                        let width = face.width * proxy.size.width
                        let height = face.height * proxy.size.height
                        let rim = RoundedRectangle(cornerRadius: height * photo.roundness, style: .continuous)
                        rim.fill(AppTheme.accent.opacity(0.32))
                            .overlay(rim.stroke(AppTheme.accent, lineWidth: 2.5))
                            .shadow(color: AppTheme.accent.opacity(0.85), radius: 5)
                            .frame(width: width, height: height)
                            .rotationEffect(.degrees(photo.tilt))
                            .position(x: face.midX * proxy.size.width, y: face.midY * proxy.size.height)
                            .transition(.opacity)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: lit)
            .accessibilityHidden(true)
    }
}
