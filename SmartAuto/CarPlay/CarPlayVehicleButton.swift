import UIKit

/// The vehicle button on the CarPlay home screen (CarWithin's "vehicle button"): a square icon the
/// iPhone shows alongside the CarPlay apps. Tapping it sends `requestUI`, which Smart Auto uses to
/// leave the full-screen CarPlay view. The icon is drawn here, so nothing is bundled.
enum CarPlayVehicleButton {
    static let labelKey = "carplay.vehicleButtonLabel"
    static let enabledKey = "carplay.vehicleButton"

    /// On unless turned off.
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static var label: String {
        let stored = UserDefaults.standard.string(forKey: labelKey) ?? ""
        return stored.isEmpty ? "Smart Auto" : stored
    }

    /// A 180×180 square PNG for the CarPlay vehicle button (CarPlayInfo.vehicleButtonSize accepts a
    /// square PNG up to 192 px). Order of preference:
    /// 1. a photo the rider set on their own device (`carplay.vehicleButtonImage` in defaults);
    /// 2. a `vehicle-button.png` bundled in the app — drop your own logo there to set the default;
    /// 3. a neutral drawn motorcycle icon, so there is always a button with no bundled artwork.
    static func iconPNG() -> Data? {
        let side: CGFloat = 180
        if let data = UserDefaults.standard.data(forKey: "carplay.vehicleButtonImage"),
           let image = UIImage(data: data) {
            return square(image, side: side)
        }
        if let url = Bundle.main.url(forResource: "vehicle-button", withExtension: "png"),
           let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
            return square(image, side: side)
        }
        return drawnFallback(side: side)
    }

    /// Fits `image` into a `side`×`side` PNG on black, no distortion.
    private static func square(_ image: UIImage, side: CGFloat) -> Data? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIColor.black.setFill()
            UIBezierPath(rect: CGRect(x: 0, y: 0, width: side, height: side)).fill()
            let scale = min(side / image.size.width, side / image.size.height)
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }.pngData()
    }

    private static func drawnFallback(side: CGFloat) -> Data? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIColor(red: 0.09, green: 0.47, blue: 0.95, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: side * 0.22).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: side * 0.52, weight: .semibold)
            guard let symbol = UIImage(systemName: "motorcycle", withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
            let scale = min(side * 0.62 / symbol.size.width, side * 0.62 / symbol.size.height, 1)
            let drawn = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            symbol.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                   width: drawn.width, height: drawn.height))
        }.pngData()
    }
}
