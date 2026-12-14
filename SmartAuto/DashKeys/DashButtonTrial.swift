import Foundation

/// A rider's confirmation and the signals received in that interval are independent.
/// Empty events only mean "pressed but silent" if the rider confirmed that step.
struct DashButtonTrial: Encodable {
    enum Outcome: String, Encodable {
        case running, completed, skipped, unavailable, disconnected, timedOut, interrupted
    }

    enum Prompt: String, Codable {
        case mod, set, ok, up, down, left, right, select, next, back

        var instruction: String {
            switch self {
            case .mod: String(localized: "กด MOD สั้น ๆ หนึ่งครั้ง")
            case .set: String(localized: "กด SET สั้น ๆ หนึ่งครั้ง")
            case .ok: String(localized: "กดตรงกลางจอย OK หนึ่งครั้ง")
            case .up: String(localized: "ดันจอย OK ขึ้นหนึ่งครั้ง")
            case .down: String(localized: "ดันจอย OK ลงหนึ่งครั้ง")
            case .left: String(localized: "ดันจอย OK ไปทางซ้ายหนึ่งครั้ง")
            case .right: String(localized: "ดันจอย OK ไปทางขวาหนึ่งครั้ง")
            case .select: String(localized: "กดปุ่มยืนยันเมนูหนึ่งครั้ง")
            case .next: String(localized: "กดปุ่มเลื่อนเมนูหนึ่งครั้ง")
            case .back: String(localized: "กดปุ่มย้อนกลับหนึ่งครั้ง")
            }
        }

        var highlight: HandlebarKey.Button? {
            switch self {
            case .mod: .mod
            case .set: .set
            case .ok, .up, .down, .left, .right: .ok
            default: nil
            }
        }
    }

    enum Signal {
        case easyConn(Int, Int)
        case sender(HandlebarKey)
    }

    struct Event: Encodable {
        let ms: Int
        let source: String
        var code: Int?
        var type: Int?
        var button: String?
        var press: String?
    }

    struct Step: Encodable {
        let prompt: Prompt
        let startMS: Int
        var endMS: Int?
        var confirmed: Bool?
        var events: [Event] = []
        var dropped = 0
    }

    let prompts: [Prompt]
    private(set) var outcome: Outcome
    private(set) var steps: [Step] = []
    private(set) var durationMS = 0
    var current: Step? { outcome == .running ? steps.last : nil }
    var easyConnCount: Int { steps.reduce(0) { $0 + $1.events.filter { $0.source == "easyConn" }.count } }
    /// A silent press is useful evidence. Skipped, interrupted and incomplete trials are not submissions.
    var permitsCollection: Bool {
        outcome == .completed && !prompts.isEmpty && steps.map(\.prompt) == prompts
            && steps.allSatisfy { $0.confirmed == true && $0.endMS != nil }
    }

    init(model: DashModel, outcome: Outcome) {
        prompts = HandlebarPad(model: model)?.prompts ?? [.select, .next, .back]
        self.outcome = outcome
        if outcome == .running { steps = [Step(prompt: prompts[0], startMS: 0)] }
    }

    mutating func record(_ signal: Signal, at ms: Int) {
        guard let step = current, ms >= step.startMS else { return }
        let index = steps.count - 1
        guard step.events.count < 32 else { steps[index].dropped += 1; return }
        switch signal {
        case let .easyConn(code, type):
            guard (0...65535).contains(code), (0...255).contains(type) else { return }
            steps[index].events.append(Event(ms: ms, source: "easyConn", code: code, type: type))
        case let .sender(key):
            steps[index].events.append(Event(ms: ms, source: "sender", button: key.button.rawValue,
                                             press: key.press.rawValue))
        }
    }

    mutating func advance(confirmed: Bool, at ms: Int) {
        guard let step = current, ms >= step.startMS else { return }
        steps[steps.count - 1].confirmed = confirmed
        steps[steps.count - 1].endMS = ms
        if steps.count == prompts.count {
            finish(.completed, at: ms)
        } else {
            steps.append(Step(prompt: prompts[steps.count], startMS: ms))
        }
    }

    mutating func finish(_ reason: Outcome, at ms: Int) {
        guard let step = current else { return }
        durationMS = max(step.startMS, ms)
        steps[steps.count - 1].endMS = durationMS
        outcome = reason
    }
}
