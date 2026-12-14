import Foundation

/// A button actually forwarded by the dash over EasyConn. The same physical switch
/// can send different codes on different bikes. Never infer a mapping from the model.
struct ForwardedButton: Identifiable, Equatable, Codable {
    let code: Int
    let type: Int
    var id: String { "\(code).\(type)" }

    init?(code: Int, type: Int) {
        guard (1...65535).contains(code), (2...4).contains(type) else { return nil }
        self.code = code
        self.type = type
    }

    var gesture: HandlebarGesture {
        switch type {
        case 3: .double
        case 4: .long
        default: .short
        }
    }

    var defaultAction: HandlebarAction {
        guard let control = CarPlayControl(dashKey: code, press: type) else { return .none }
        return HandlebarAction.allCases.first { $0.control == control } ?? .none
    }
}

/// A local, transient readout. Bytes are shown separately from classified button events.
struct LiveButtonReading: Equatable {
    enum Input: Equatable {
        case easyConn(Int, Int)
        case named(HandlebarKey)
        case control(UInt16, HandlebarKey.Press)
    }
    private(set) var last: Input?
    private(set) var lastNonzeroByte: UInt8?
    private(set) var lastByte: UInt8?
    private(set) var sampleCount = 0
    private(set) var count = 0
    private(set) var unreadable = false

    var isEasyConn: Bool {
        if case .easyConn = last { return true }
        return false
    }

    static func hex(_ n: Int) -> String { String(format: "0x%02X", n) }

    mutating func receive(_ signal: DashButtonTrial.Signal) {
        switch signal {
        case let .easyConn(code, type):
            lastByte = nil
            lastNonzeroByte = nil
            sampleCount = 0
            last = .easyConn(code, type)
        case let .sender(key): last = .named(key)
        case let .control(code, press): last = .control(code, press)
        case let .raw(value):
            lastByte = value
            sampleCount += 1
            if value != 0 {
                lastNonzeroByte = value
                last = nil
                unreadable = false
            }
            return
        case .invalidEasyConn, .rejected:
            unreadable = true
            return
        case .appStatusAck, .otherAppMessage: return
        }
        unreadable = false
        count += 1
    }
}

/// The settings monitor owns a preview only while the screen is active.
/// A direct Wi-Fi sender must never masquerade as a CarPlay link for a survey.
struct ForwardedButtonSession {
    let connected: Bool
    private(set) var testID: UUID?
    private(set) var buttons: [ForwardedButton] = []
    private(set) var presses = 0
    private(set) var tested = false
    private(set) var surveySignal: ((DashButtonTrial.Signal) -> Void)?
    private(set) var pairing: ButtonPairing?
    // Only the first unanswered prompt is held in memory. No archive or upload here.
    private var firstTrial: DashButtonTrial?
    private var firstStart: TimeInterval = 0
    var canContinueTrial: Bool {
        connected && previewID != nil && firstTrial != nil && pairing?.index == 0 && pairing?.stage == .listening
            && pairing?.source == nil && pairing?.current == firstTrial?.current?.prompt
    }
    private(set) var controlLayout: UInt16?
    private(set) var buttonSourceModel: String?
    private(set) var buttonSourceStatus: DashKeyStatus?
    private(set) var legacyVersion: Int?
    private(set) var previewID: UUID?
    private(set) var live = LiveButtonReading()
    var buttonSourceReady: Bool { buttonSourceModel != nil && buttonSourceStatus == .ready }

    var senderSnapshot: DashButtonTrial.Sender? {
        guard buttonSourceModel != nil || legacyVersion != nil else { return nil }
        return .init(model: buttonSourceModel, layout: controlLayout, legacyVersion: legacyVersion,
                     status: buttonSourceStatus?.rawValue)
    }

    mutating func beginPreview(_ id: UUID) {
        if previewID != id { firstTrial = nil }
        if !connected, id != previewID { clearSource() }
        previewID = id
        live = LiveButtonReading()
    }

    mutating func endPreview(_ id: UUID) {
        guard id == previewID else { return }
        firstTrial = nil
        previewID = nil
        live = LiveButtonReading()
        if !connected { clearSource() }
    }

    mutating func show(_ signal: DashButtonTrial.Signal) {
        guard previewID != nil, surveySignal == nil else { return }
        if canContinueTrial {
            let ms = Int((ProcessInfo.processInfo.systemUptime - firstStart) * 1000)
            firstTrial?.record(signal, at: ms)
        }
        live.receive(signal)
    }

    func directReady(for model: DashModel?) -> Bool {
        guard !connected, previewID != nil, buttonSourceStatus == .ready, let model else { return false }
        if let buttonSourceModel { return model.reportKey == buttonSourceModel }
        return legacyVersion != nil && model.canCheck
    }

    func canStartPairing(for model: DashModel) -> Bool {
        // The legacy greeting carries no model. Read it for display only outside CarPlay.
        model.canPairButtons && (connected || (buttonSourceModel != nil && directReady(for: model)))
    }

    private var surveyModel: DashModel?

    mutating func senderStatus(_ message: DashKeyMessage) {
        switch message {
        case .hello(let version):
            clearSource()
            legacyVersion = version
        case .buttons(_, let model):
            clearSource()
            buttonSourceModel = model
        case .controls(let model, let layout):
            clearSource()
            buttonSourceModel = model
            controlLayout = layout
        case .status(let status):
            if status != .ready {
                interruptSenderPairing()
                if !connected || !live.isEasyConn { live = LiveButtonReading() }
            }
            if buttonSourceModel != nil || legacyVersion != nil { buttonSourceStatus = status }
        default: break
        }
    }

    private mutating func interruptSenderPairing() {
        if !connected && pairing != nil { finish(); return }
        guard let source = pairing?.source else { return }
        if case .easyConn = source { return }
        finish()
    }

    mutating func clearSource() {
        interruptSenderPairing()
        legacyVersion = nil
        // A failed background reconnection to the optional sender cannot erase a live EasyConn press.
        if !connected || !live.isEasyConn { live = LiveButtonReading() }
        controlLayout = nil
        buttonSourceModel = nil
        buttonSourceStatus = nil
    }

    func acceptsSender(profile: DashModel?) -> Bool {
        if !connected { return directReady(for: pairing?.model ?? profile) }
        guard let buttonSourceModel else { return true } // validated legacy sender
        let selected = pairing?.model ?? surveyModel ?? profile
        return buttonSourceReady && selected?.reportKey == buttonSourceModel
    }

    init(connected: Bool = false) { self.connected = connected }

    mutating func begin(model: DashModel? = nil, id: UUID = UUID(), surveySignal: ((DashButtonTrial.Signal) -> Void)? = nil) {
        guard connected, testID == nil else { return }
        testID = id
        live = LiveButtonReading()
        surveyModel = model
        self.surveySignal = surveySignal
        buttons = []
        presses = 0
        tested = true
    }

    mutating func startPairing(for model: DashModel) {
        guard canStartPairing(for: model), testID == nil, let pairing = ButtonPairing(model: model) else { return }
        live = LiveButtonReading()
        testID = UUID()
        self.pairing = pairing
        if connected, previewID != nil, pairing.prompts.count > 1 {
            firstStart = ProcessInfo.processInfo.systemUptime
            firstTrial = DashButtonTrial(model: model, outcome: .running, sender: senderSnapshot)
        }
    }

    /// Only called when the rider confirms the first physical press and opts into the remaining checks.
    mutating func continueTrial(_ id: UUID, model: DashModel) -> (trial: DashButtonTrial, start: TimeInterval)? {
        guard id == testID, canContinueTrial, pairing?.model == model,
              var firstTrial else { return nil }
        let start = firstStart
        let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        guard (0...60_000).contains(ms) else { return nil }
        firstTrial.advance(confirmed: true, at: ms, sender: senderSnapshot)
        finish()
        return (firstTrial, start)
    }

    mutating func changePairing(_ id: UUID, _ update: (inout ButtonPairing) -> Void) {
        guard testID == id, var draft = pairing else { return }
        update(&draft)
        pairing = draft
    }

    mutating func captureControl(code: UInt16) {
        guard code != 0, let controlLayout, controlLayout != 0, pairing != nil,
              acceptsSender(profile: nil) else { return }
        pairing?.receive(.control(layout: controlLayout, code: code))
    }

    mutating func captureSender(_ key: HandlebarKey) {
        pairing?.receive(.sender(key))
    }

    mutating func capture(_ button: ForwardedButton) {
        guard testID != nil else { return }
        if pairing != nil {
            pairing?.receive(.easyConn(button))
            return
        }
        presses += 1
        buttons.removeAll { $0 == button }
        buttons.insert(button, at: 0)
        if buttons.count > 32 { buttons.removeLast() }
    }

    mutating func finish() {
        firstTrial = nil
        firstStart = 0
        pairing = nil
        surveyModel = nil
        surveySignal = nil
        testID = nil
    }
}
