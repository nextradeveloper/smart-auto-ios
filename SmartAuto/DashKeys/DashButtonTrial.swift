import Foundation

/// A rider's confirmation and the signals received in that interval are independent.
/// Confirmation describes the rider. Counts describe only what reached this app.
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
            case .ok: .ok
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            default: nil
            }
        }
    }

    enum Source: String, Encodable { case easyConn, sender, control, raw }
    enum Rejection: String {
        case malformed, noGreeting, notReady, wrongProtocol, unsupportedButton
        case differentModel, unsupportedGesture, focusBlocked
    }

    /// No arbitrary strings, unparsed bodies, phone or vehicle identifiers cross this boundary.
    enum Signal {
        case easyConn(Int, Int)
        case sender(HandlebarKey)
        case control(UInt16, HandlebarKey.Press)
        case raw(UInt8)
        case invalidEasyConn(EasyConnButtonPacket.Failure)
        case rejected(Source, Rejection)
        case appStatusAck, otherAppMessage
    }

    struct Event: Encodable {
        let ms: Int
        let source: String
        var code: Int?
        var type: Int?
        var button: String?
        var press: String?
    }

    struct Issue: Encodable {
        let source: Source
        let reason: String
        let firstMS: Int
        var lastMS: Int
        var count: Int
    }

    struct Sample: Encodable {
        let ms: Int
        let value: UInt8
    }

    struct Sender: Encodable, Equatable {
        var model: String?
        var layout: UInt16?
        var legacyVersion: Int?
        var status: String?
    }

    struct Step: Encodable {
        let prompt: Prompt
        let startMS: Int
        var endMS: Int?
        var confirmed: Bool?
        var events: [Event] = []
        var dropped = 0

        // The legacy RAW stream is a byte changing state, never a second press.
        var samples: [Sample] = []
        var sampleCount = 0
        var issues: [Issue] = []
        var appStatusAcks = 0
        var otherAppMessages = 0
        var senderAtStart: Sender?
        var senderAtEnd: Sender?

        fileprivate mutating func note(_ source: Source, _ reason: String, at ms: Int) {
            if let i = issues.firstIndex(where: { $0.source == source && $0.reason == reason }) {
                issues[i].count += 1
                issues[i].lastMS = ms
            } else {
                issues.append(Issue(source: source, reason: reason, firstMS: ms, lastMS: ms, count: 1))
            }
        }

        fileprivate mutating func append(_ event: Event) {
            if events.count < 32 { events.append(event) }
            else { dropped += 1 }
        }
    }

    let evidenceVersion = 1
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

    init(model: DashModel, outcome: Outcome, sender: Sender? = nil) {
        prompts = HandlebarPad(model: model)?.prompts ?? [.select, .next, .back]
        self.outcome = outcome
        if outcome == .running { steps = [Step(prompt: prompts[0], startMS: 0, senderAtStart: sender)] }
    }

    mutating func record(_ signal: Signal, at ms: Int) {
        guard let step = current, ms >= step.startMS else { return }
        let index = steps.count - 1
        switch signal {
        case .appStatusAck: steps[index].appStatusAcks += 1
        case .otherAppMessage: steps[index].otherAppMessages += 1
        case .invalidEasyConn(let failure):
            steps[index].note(.easyConn, failure.rawValue, at: ms)
        case .rejected(let source, let reason):
            steps[index].note(source, reason.rawValue, at: ms)
        case .raw(let value):
            steps[index].sampleCount += 1
            if step.samples.count < 32 {
                steps[index].samples.append(Sample(ms: ms, value: value))
            }
        case let .easyConn(code, type):
            guard (1...65535).contains(code), (0...255).contains(type) else { return }
            if ForwardedButton(code: code, type: type) == nil {
                steps[index].note(.easyConn, Rejection.unsupportedGesture.rawValue, at: ms)
            }
            steps[index].append(Event(ms: ms, source: "easyConn", code: code, type: type))
        case let .control(code, press):
            guard code > 0 else { return }
            if press != .short { steps[index].note(.control, Rejection.unsupportedGesture.rawValue, at: ms) }
            steps[index].append(Event(ms: ms, source: "control", code: Int(code), press: press.rawValue))
        case let .sender(key):
            steps[index].append(Event(ms: ms, source: "sender", button: key.button.rawValue,
                                      press: key.press.rawValue))
        }
    }

    mutating func advance(confirmed: Bool, at ms: Int, sender: Sender? = nil) {
        guard let step = current, ms >= step.startMS else { return }
        steps[steps.count - 1].confirmed = confirmed
        steps[steps.count - 1].senderAtEnd = sender
        steps[steps.count - 1].endMS = ms
        if steps.count == prompts.count {
            finish(.completed, at: ms)
        } else {
            steps.append(Step(prompt: prompts[steps.count], startMS: ms, senderAtStart: sender))
        }
    }

    mutating func finish(_ reason: Outcome, at ms: Int) {
        guard let step = current else { return }
        durationMS = max(step.startMS, ms)
        steps[steps.count - 1].endMS = durationMS
        outcome = reason
    }
}
