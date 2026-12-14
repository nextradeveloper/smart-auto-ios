import Foundation

extension DashModel {
    var usesModeAndSet: Bool { id == "368D" || id == "368K" }
}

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

    var onlyEasyConnClicks: Bool {
        !bindings.isEmpty && bindings.allSatisfy { binding in
            guard case .easyConn(let button) = binding.input else { return false }
            return button.type == 2 && (binding.prompt == .mod || binding.prompt == .set)
        }
    }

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
    func pairingTitle(for model: DashModel?) -> String {
        self == .mod && model?.usesModeAndSet == true ? "MODE" : pairingTitle
    }

    func instruction(for model: DashModel) -> String {
        self == .mod && model.usesModeAndSet ? String(localized: "กด MODE สั้น ๆ แล้วปล่อย") : instruction
    }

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

    enum Hint: Equatable {
        case menu, wrongModel, unsupported, otherSource, shortPress, wrongButton

        var title: String {
            switch self {
            case .menu: String(localized: "เมนูรถกำลังใช้ปุ่มนี้ กลับไปที่หน้า CarPlay แล้วลองอีกครั้ง")
            case .wrongModel: String(localized: "รุ่นที่จอแจ้งไม่ตรงกับรถที่เลือก ตรวจรุ่นรถก่อนเริ่มใหม่")
            case .unsupported: String(localized: "รับสัญญาณแล้ว แต่ยังใช้สอนปุ่มไม่ได้ ลองกดสั้น ๆ แล้วปล่อย")
            case .otherSource: String(localized: "ปุ่มนี้มาจากการเชื่อมต่ออีกช่องทาง ใช้ปุ่มจากช่องทางเดิมหรือเริ่มสอนใหม่")
            case .shortPress: String(localized: "ปล่อยปุ่ม แล้วกดสั้น ๆ อีกครั้ง")
            case .wrongButton: String(localized: "ปุ่มที่กดไม่ตรงกับภาพ กดปุ่มที่ไฮไลต์หรือเลือกปุ่มที่จะสอนใหม่")
            }
        }
    }

    let model: DashModel
    private(set) var prompts: [DashButtonTrial.Prompt]
    private(set) var index = 0
    private(set) var stage: Stage = .listening
    private(set) var bindings: [PairedButtons.Binding] = []
    private(set) var previewInput: PairedButtonInput?
    private(set) var hint: Hint?
    // V1 can have a working TCP sender already. Never count that as evidence of
    // projection input, even when the press arrives before the EasyConn event.
    private(set) var projectionClicks = 0
    private(set) var senderClicks = 0

    init?(model: DashModel, legacyOKOnly: Bool = false) {
        guard model.canPairButtons, let pad = HandlebarPad(model: model) else { return nil }
        self.model = model
        prompts = legacyOKOnly && model == .g368ETC ? [.ok] : pad.prompts
    }

    var current: DashButtonTrial.Prompt? { index < prompts.count ? prompts[index] : nil }
    var remaining: [DashButtonTrial.Prompt] { Array(prompts.dropFirst(index)) }
    var result: PairedButtons? {
        guard stage == .finished, !bindings.isEmpty else { return nil }
        return PairedButtons(modelID: model.id, bindings: bindings)
    }

    /// A new attempt can use a different source until the first binding is accepted.
    private(set) var source: PairedButtonInput?

    /// Only classified button packets enter receive(). These observations are guidance only.
    mutating func observe(_ signal: DashButtonTrial.Signal) {
        guard stage == .listening else { return }
        if model.is368GV1 {
            switch signal {
            case .easyConn, .invalidEasyConn, .rejected(.easyConn, _): break
            default: return
            }
        }
        switch signal {
        case .rejected(_, .focusBlocked): hint = .menu
        case .rejected(_, .differentModel): hint = .wrongModel
        case .control(_, .long): hint = .shortPress
        case .easyConn(let code, let type) where ForwardedButton(code: code, type: type) == nil:
            hint = .unsupported
        case .invalidEasyConn, .rejected: hint = .unsupported
        default: break
        }
    }

    /// ZTKEYD 1–4 knows the centre click, but has no directional key records.
    /// Restrict only this pairing draft once a real click selects that source.
    /// A five-way EasyConn or model-specific sender still gets all five prompts.
    mutating func receiveLegacyOK(_ key: HandlebarKey) {
        guard model == .g368ETC, current == .ok || stage == .finished, key.button == .ok, key.press == .short,
              source == nil || source == .sender(key) else { return }
        if current == .ok { prompts = [.ok] }
        receive(.sender(key))
    }

    mutating func receive(_ input: PairedButtonInput) {
        if model.is368GV1 {
            switch input {
            case .sender(let key):
                if key.press == .short { senderClicks += 1 }
                return
            case .control: return
            case .easyConn(let button):
                guard button.type == 2 else {
                    if stage == .listening { hint = .shortPress }
                    return
                }
                projectionClicks += 1
            }
        }
        if let source, !source.sharesSource(with: input) {
            if stage == .listening { hint = .otherSource }
            return
        }
        if stage == .finished {
            if !bindings.isEmpty { previewInput = input }
            return
        }
        guard let current else { return }
        // On D/K the projection adapter accepts short navigation clicks only.
        // Named keys have a known identity. Opaque host codes are learned by repetition.
        if model.usesModeAndSet, stage == .listening {
            switch input {
            case .sender(let key) where key.press != .short:
                hint = .shortPress
                return
            case .sender(let key) where key.button != current.highlight:
                hint = .wrongButton
                return
            case .easyConn(let button) where button.type != 2:
                hint = .shortPress
                return
            default: break
            }
        }
        hint = nil
        if source == nil { source = input }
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
        guard current != nil else { return }
        if bindings.isEmpty { source = nil }
        hint = nil
        stage = .listening
    }

    /// A display may forward only some directions. Keep the other prompts available
    /// and never carry an unconfirmed press from one prompt into another.
    mutating func choose(_ prompt: DashButtonTrial.Prompt) {
        guard let position = prompts.firstIndex(of: prompt), position > index else { return }
        let selected = prompts.remove(at: position)
        prompts.insert(selected, at: index)
        retry()
    }

    mutating func reviewBindings() {
        guard !bindings.isEmpty else { return }
        hint = nil
        index = prompts.count
        stage = .finished
    }

    /// Preview the exact saved lookup with controls suppressed until the rider saves.
    var previewBinding: PairedButtons.Binding? {
        guard stage == .finished, let input = previewInput else { return nil }
        return bindings.first { $0.input == input }
    }

    mutating func advance(skip: Bool) {
        guard let prompt = current else { return }
        if !skip {
            guard case .matched(let input) = stage else { return }
            bindings.append(.init(prompt: prompt, input: input, action: prompt.pairingAction))
        }
        index += 1
        hint = nil
        if bindings.isEmpty { source = nil }
        stage = current == nil ? .finished : .listening
    }

    mutating func setAction(_ action: HandlebarAction, at index: Int) {
        guard bindings.indices.contains(index) else { return }
        bindings[index].action = action
    }
}
