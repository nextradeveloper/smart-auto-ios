import Foundation

/// One source per vehicle prevents a single press delivered over both links firing twice.
enum PairedButtonInput: Equatable, Codable {
    case easyConn(ForwardedButton)
    case sender(HandlebarKey)
    case control(layout: UInt16, code: UInt16)

    var layout: UInt16? {
        if case .control(let layout, _) = self { return layout }
        return nil
    }

    func sharesSource(with other: Self) -> Bool {
        switch (self, other) {
        case (.easyConn, .easyConn), (.sender, .sender): return true
        case (.control, .control): return layout == other.layout
        default: return false
        }
    }
}

struct PairedButtons: Equatable, Codable {
    struct Binding: Equatable, Codable {
        let prompt: DashButtonTrial.Prompt
        let input: PairedButtonInput
        var action: HandlebarAction
    }

    let modelID: String
    var bindings: [Binding]

    var controlLayout: UInt16? { bindings.first?.input.layout }

    func control(for input: PairedButtonInput) -> CarPlayControl? {
        bindings.first { $0.input == input }?.action.control
    }
}

extension HandlebarKey.Button {
    var displayName: String {
        DashButtonTrial.Prompt(rawValue: rawValue.lowercased())?.pairingTitle ?? rawValue
    }
}

extension DashButtonTrial.Prompt {
    var pairingAction: HandlebarAction {
        switch self {
        case .select, .set, .ok: return .select
        case .up: return .previous
        case .down, .next, .mod: return .next
        case .left, .back: return .back
        case .right: return .home
        }
    }

    var pairingTitle: String {
        switch self {
        case .mod: return "MOD"
        case .set: return "SET"
        case .ok: return "OK"
        case .up: return String(localized: "จอยขึ้น")
        case .down: return String(localized: "จอยลง")
        case .left: return String(localized: "จอยซ้าย")
        case .right: return String(localized: "จอยขวา")
        case .select: return String(localized: "ปุ่มยืนยัน")
        case .next: return String(localized: "ปุ่มเลื่อน")
        case .back: return String(localized: "ปุ่มย้อนกลับ")
        }
    }
}

/// A second press is only accepted after the rider explicitly arms the confirmation.
/// Holding a switch, repeated packets and advancing a silent guide cannot create a binding.
struct ButtonPairing {
    enum Stage: Equatable {
        case listening, first(PairedButtonInput), confirming(PairedButtonInput), matched(PairedButtonInput)
        case different, duplicate, finished
    }

    let model: DashModel
    let prompts: [DashButtonTrial.Prompt]
    private(set) var index = 0
    private(set) var stage: Stage = .listening
    private(set) var bindings: [PairedButtons.Binding] = []

    init?(model: DashModel) {
        guard model.canPairButtons, let pad = HandlebarPad(model: model) else { return nil }
        self.model = model
        prompts = pad.prompts
    }

    var current: DashButtonTrial.Prompt? { index < prompts.count ? prompts[index] : nil }
    var result: PairedButtons? {
        guard stage == .finished, !bindings.isEmpty else { return nil }
        return PairedButtons(modelID: model.id, bindings: bindings)
    }

    /// Once the first signal is seen, keep one source until the attempt ends.
    private(set) var source: PairedButtonInput?

    mutating func receive(_ input: PairedButtonInput) {
        if let source, !source.sharesSource(with: input) { return }
        if source == nil, current != nil { source = input }
        switch stage {
        case .listening:
            stage = bindings.contains { $0.input == input } ? .duplicate : .first(input)
        case .confirming(let first):
            stage = first == input ? .matched(input) : .different
        default: break
        }
    }

    mutating func confirmAgain() {
        if case .first(let input) = stage { stage = .confirming(input) }
    }

    mutating func retry() {
        if current != nil { stage = .listening }
    }

    mutating func advance(skip: Bool) {
        guard let prompt = current else { return }
        if !skip {
            guard case .matched(let input) = stage else { return }
            bindings.append(.init(prompt: prompt, input: input, action: prompt.pairingAction))
        }
        index += 1
        stage = current == nil ? .finished : .listening
    }

    mutating func setAction(_ action: HandlebarAction, at index: Int) {
        guard bindings.indices.contains(index) else { return }
        bindings[index].action = action
    }
}
