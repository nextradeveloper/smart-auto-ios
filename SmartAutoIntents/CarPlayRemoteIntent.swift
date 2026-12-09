import ActivityKit
import AppIntents
import Foundation

@available(iOS 18.0, *)
struct CarPlayRemoteAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var muted: Bool
    }
    let session: String
}

enum RemoteButton: String, AppEnum {
    case up, down, left, right, select, playPause, pause, mute, answer, hangUp

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "CarPlay"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .up: "ขึ้น", .down: "ลง", .left: "ซ้าย", .right: "ขวา", .select: "ตกลง",
        .playPause: "เล่นหรือพักเพลง", .pause: "พักเพลง", .mute: "เปิดหรือปิดเสียงเพลง",
        .answer: "รับสาย", .hangUp: "วางสาย"
    ]
}

@available(iOS 18.0, *)
struct CarPlayRemoteIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "ควบคุม CarPlay"
    static var isDiscoverable: Bool = false
    @Parameter(title: "ปุ่ม") var button: RemoteButton
    @Parameter(title: "เซสชัน") var session: String
    @MainActor static var send: ((RemoteButton, String) -> Void)?

    init() {}
    init(_ button: RemoteButton, session: String) {
        self.button = button
        self.session = session
    }

    @MainActor func perform() async throws -> some IntentResult {
        Self.send?(button, session)
        return .result()
    }
}
