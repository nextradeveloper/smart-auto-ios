import ActivityKit
import AppIntents
import Foundation

/// The remote on the Lock Screen for CarPlay on the dash (the one for CarPlay in the app is
/// CarPlayRemoteIntent). App Store Connect refuses an app whose intents have "Siri" in a name (90626).
enum DashRemoteButton: String, CaseIterable, AppEnum {
    case select, previous, next, back, home, voice

    /// rx368's word for what the button does.
    var action: String { self == .voice ? "siri" : rawValue }

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "CarPlay"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .select: "เลือก", .previous: "รายการก่อนหน้า", .next: "รายการถัดไป",
        .back: "ย้อนกลับ", .home: "หน้าหลัก CarPlay", .voice: "สั่งด้วยเสียง"
    ]
}

/// How the last press went.
enum DashRemoteNote: String, Codable, Hashable {
    case ready
    case openPage    // the dash shows another page, and keeps CarPlay's keys off
    case offline
    case outdated    // its zt_keyd takes no presses
}

@available(iOS 18.0, *)
struct DashRemoteAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var note: DashRemoteNote
    }
}

@available(iOS 18.0, *)
struct DashRemoteIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "ควบคุม CarPlay"
    static var isDiscoverable: Bool = false
    @Parameter(title: "ปุ่ม") var button: DashRemoteButton
    /// Set by the app (DashRemote.install), where iOS runs this. It is waited for: the app may
    /// have been asleep, and sleeps again as soon as this returns.
    @MainActor static var send: ((DashRemoteButton) async -> Void)?

    init() {}
    init(_ button: DashRemoteButton) { self.button = button }

    @MainActor func perform() async throws -> some IntentResult {
        await Self.send?(button)
        return .result()
    }
}
