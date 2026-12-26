import CryptoKit
import Foundation
import UIKit

/// CarPlay on the dash itself: rx368, a program of its own (carplay368/ in this repository,
/// AGPL-3.0, ported from evoking6/zontes-carplay). The app brings one build of it and drives
/// carplay368_setup.sh on the dash.
enum DashCarPlay {
    private static let buildKey = "dashCarPlayBuild"

    /// The folder of carplay368/payload that is built into the app (project.yml).
    static let bundledBuild = "8"

    /// The build the app is serving: a newer payload fetched from Supabase if there is one, else the one
    /// built in. The on-dash install, the "outdated" check and the settings all follow this number.
    static var build: String { DashFileSync.cachedVersion("carplay368").map(String.init) ?? bundledBuild }

    /// The build on the dash, nil when there is none.
    static var installedBuild: String? {
        get { UserDefaults.standard.string(forKey: buildKey) }
        set { UserDefaults.standard.set(newValue, forKey: buildKey) }
    }

    static var isInstalled: Bool { installedBuild != nil }
    static var isOutdated: Bool { isInstalled && installedBuild != build }

    static let directory = "/tmp/carplay368"
    static let script = "/tmp/carplay368/carplay368_setup.sh"
    /// What the page asks the dash every second; for `Stage` and `knowsPhone`.
    static let look = "pidof rx368 > /dev/null || echo running no; [ -s /data/carplay368/phone ] && echo phone known; "
        + "cat /tmp/carplay368-run/status"

    /// What the script needs, in the order it is sent. md5.txt has the sums of the unpacked programs.
    static let fileNames = ["rx368.gz", "worker368.gz", "mdnsd368.gz", "S98carplay368", "md5.txt", "carplay368_setup.sh"]

    static func file(_ name: String, in bundle: Bundle = .main) throws -> Data {
        try DashFileSync.data(for: name, component: "carplay368", bundledIn: bundledBuild, bundle: bundle)
    }

    /// All of it but the identity, which is sent last.
    static func files() throws -> [(name: String, data: Data)] {
        var files = try fileNames.map { (name: $0, data: try file($0)) }
        files.append((name: "carplay368.conf", data: settings()))
        files.append((name: "guide368.gz", data: try DashCarPlayGuide.file()))
        return files
    }

    /// What every button does, for rx368's settings file: the rider's own choices, the joystick
    /// by the ways they have taught. The Lock Screen's remote takes names the bike has no button for.
    static func settings(ways: JoystickWays = .saved, defaults: UserDefaults = .standard,
                         remote: Bool = DashRemoteKeys.isEnabled, hasJoystick: Bool = DashRemoteKeys.hasJoystick) -> Data {
        var lines = ["# Smart Auto"]
        let taken = remote ? DashRemoteKeys.names(hasJoystick: hasJoystick) : []
        func add(_ button: HandlebarKey.Button, as name: String) {
            guard !taken.contains(name) else { return }
            for gesture in HandlebarGesture.of(button) {
                // rx368 itself sees whether the bike needs SET twice to go back
                if button == .set, gesture == .double, !HandlebarMapping.isChosen(button, gesture, defaults: defaults) { continue }
                let action = HandlebarMapping.action(button, gesture, defaults: defaults)
                lines.append("key=\(name) \(gesture.rawValue.uppercased()) \(action.rawValue)")
            }
        }
        for button in HandlebarKey.Button.classic { add(button, as: button.rawValue) }
        for way in JoystickWays.asked {
            if let signal = ways.signals[way] { add(way, as: "J\(signal)") }
        }
        if remote { lines += DashRemoteKeys.settings(hasJoystick: hasJoystick) }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// The MFi identity in the app, as rx368 reads it.
    static func identityFiles() throws -> [(name: String, data: Data)] {
        guard let chain = Data(base64Encoded: EmbeddedMFiIdentity.certificateChainBase64, options: .ignoreUnknownCharacters),
              let secret = Data(base64Encoded: EmbeddedMFiIdentity.privateKeyX963Base64) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let key = try P256.Signing.PrivateKey(x963Representation: secret)
        return [("certificate.p7b", chain), ("key.pem", Data((key.pemRepresentation + "\n").utf8))]
    }

    // MARK: What the dash says

    /// The output of a command without Bluetooth addresses, for the report.
    static func withoutAddresses(_ output: String) -> String {
        output.replacingOccurrences(of: "([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", with: "-", options: .regularExpression)
    }

    /// Whether an iPhone is paired with the dash.
    static func knowsPhone(_ status: String) -> Bool { status.contains("phone known") }

    /// How far the dash is on the way to CarPlay, by the state it writes down (rx368's `say`).
    enum Stage: Equatable {
        case openPage            // waits for its Connection page
        case choose              // looks for an iPhone, and can be chosen on one
        case calling             // the iPhone it is paired with
        case pair                // the iPhone asks its owner to pair
        case allow               // the iPhone may ask its owner about CarPlay
        case starting            // the iPhone has come over Wi-Fi
        case showing
        case problem(String)     // rx368's word for it
        case stopped             // rx368 does not run

        init(status: String) {
            guard !status.contains("running no"),
                  let range = status.range(of: "\"stage\":\"[A-Z0-9_]+", options: .regularExpression) else {
                self = .stopped
                return
            }
            switch String(status[range].dropFirst("\"stage\":\"".count)) {
            case "WAIT_PAGE", "INIT": self = .openPage
            case "SEARCH": self = .choose
            case "BLUETOOTH": self = .calling
            case "CONFIRM": self = .pair
            case "IAP2_READY", "AUTHENTICATED", "WAIT_WIFI": self = .allow
            case "CONTROL", "WIFI_IAP2": self = .starting
            case "PICTURE": self = .showing
            case let word: self = .problem(word)
            }
        }
    }

    /// The way to CarPlay as the rider goes it. An iPhone the dash knows is called from the moment
    /// the bike is on, whatever page is open, and is asked nothing again.
    static func steps(at stage: Stage, newPhone: Bool) -> [HandlebarKeysSetup.Step] {
        var way: [(id: String, title: String, stages: [Stage])] = []
        if newPhone {
            way.append(("page", String(localized: "เปิดหน้า Connection บนจอ"), [.openPage]))
            way.append(("choose", String(localized: "เลือก ZONTES บน iPhone"), [.choose, .calling]))
            way.append(("pair", String(localized: "กดจับคู่บน iPhone"), [.pair]))
            way.append(("allow", String(localized: "กดใช้ CarPlay บน iPhone"), [.allow]))
            way.append(("show", String(localized: "CarPlay ขึ้นจอ"), [.starting]))
        } else {
            way.append(("call", String(localized: "เปิดบลูทูธบน iPhone"), [.openPage, .choose, .calling, .pair, .allow]))
            way.append(("show", String(localized: "CarPlay ขึ้นจอ"), [.starting]))
        }
        let now = way.firstIndex { $0.stages.contains(stage) } ?? (stage == .showing ? way.count : 0)
        return way.enumerated().map { place, step in
            let state: HandlebarKeysSetup.StepState = place < now ? .done : place == now ? .running : .waiting
            return HandlebarKeysSetup.Step(id: step.id, title: step.title, state: state)
        }
    }
}

/// The words on the dash's own Connection page until CarPlay is there. They are drawn here, in the
/// rider's language, and rx368 shows them (carplay368/src/rx368/guide368.h).
enum DashCarPlayGuide {
    /// In the order of guide368.h.
    static var messages: [String] {
        [String(localized: "แตะเชื่อมต่อในแอป Smart Auto"),
         String(localized: "กำลังเชื่อมต่อ iPhone"),
         String(localized: "กดจับคู่บน iPhone"),
         String(localized: "กดใช้ CarPlay บน iPhone"),
         String(localized: "ดูวิธีแก้ในแอป Smart Auto"),
         String(localized: "กำลังเปิด CarPlay"),
         String(localized: "ปิดแล้วเปิด iPhone ใหม่หนึ่งครั้ง")]
    }

    struct Place {
        let x, y, width, height: Int
        let name, words: (size: CGFloat, centre: CGFloat)
    }

    /// Over the lines under the page's QR code, which tell the rider to scan it with another app: on a
    /// screen of 1280 × 720, and on the 368K's of 1024 × 600. rx368 takes the first that fits its screen.
    static let places = [Place(x: 210, y: 384, width: 860, height: 140, name: (30, 34), words: (48, 92)),
                         Place(x: 82, y: 380, width: 860, height: 86, name: (20, 16), words: (38, 55))]

    static func file() throws -> Data {
        var data = Data()
        for place in places {
            data.append(Data("G368 \(place.x) \(place.y) \(place.width) \(place.height) \(messages.count)\n".utf8))
            for message in messages { data.append(try picture(of: message, at: place)) }
        }
        return try gzip(data)
    }

    /// White on black, one byte a pixel, from the top left.
    static func picture(of message: String, at place: Place) throws -> Data {
        let size = CGSize(width: place.width, height: place.height)
        guard let context = CGContext(data: nil, width: place.width, height: place.height, bitsPerComponent: 8,
                                      bytesPerRow: place.width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        draw("CarPlay", size: place.name.size, gray: 0.65, centre: place.name.centre, in: size)
        draw(message, size: place.words.size, gray: 1, centre: place.words.centre, in: size)
        UIGraphicsPopContext()
        guard let pixels = context.data else { throw CocoaError(.fileWriteUnknown) }
        return Data(bytes: pixels, count: place.width * place.height)
    }

    /// One line in the middle of `size`, smaller if it is too long.
    private static func draw(_ text: String, size points: CGFloat, gray: CGFloat, centre: CGFloat, in size: CGSize) {
        var line = NSAttributedString()
        for points in stride(from: points, through: 20, by: -2) {
            line = NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: points, weight: .semibold), .foregroundColor: UIColor(white: gray, alpha: 1),
            ])
            if line.size().width <= size.width - 24 { break }
        }
        let box = line.size()
        line.draw(at: CGPoint(x: (size.width - box.width) / 2, y: centre - box.height / 2))
    }

    /// As the gzip program writes it, since that is what the dash unpacks it with.
    static func gzip(_ data: Data) throws -> Data {
        var checksum = ~UInt32(0)
        for byte in [UInt8](data) {
            checksum ^= UInt32(byte)
            for _ in 0 ..< 8 { checksum = checksum >> 1 ^ (checksum & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
        var file = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF])
        file.append(try (data as NSData).compressed(using: .zlib) as Data)   // a raw deflate stream
        for number in [checksum ^ UInt32.max, UInt32(data.count)] {
            withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) }
        }
        return file
    }
}
