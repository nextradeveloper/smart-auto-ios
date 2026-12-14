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
    private(set) var controlLayout: UInt16?
    private(set) var buttonSourceModel: String?
    private(set) var buttonSourceStatus: DashKeyStatus?
    private(set) var legacyVersion: Int?
    // Old senders identify their protocol, not the bike. Observe a matching
    // physical key in this preview before enabling teaching over Wi-Fi.
    private(set) var legacyPreviewModel: DashModel?
    private var previewGate = HandlebarGate()
    private(set) var previewID: UUID?
    private(set) var live = LiveButtonReading()
    var buttonSourceReady: Bool { buttonSourceModel != nil && buttonSourceStatus == .ready }

    var senderSnapshot: DashButtonTrial.Sender? {
        guard buttonSourceModel != nil || legacyVersion != nil else { return nil }
        return .init(model: buttonSourceModel, layout: controlLayout, legacyVersion: legacyVersion,
                     status: buttonSourceStatus?.rawValue)
    }

    mutating func beginPreview(_ id: UUID) {
        if !connected, id != previewID { clearSource() }
        previewID = id
        live = LiveButtonReading()
    }

    mutating func endPreview(_ id: UUID) {
        guard id == previewID else { return }
        previewID = nil
        live = LiveButtonReading()
        if !connected { clearSource() }
    }

    mutating func show(_ signal: DashButtonTrial.Signal) {
        guard previewID != nil, surveySignal == nil else { return }
        pairing?.observe(signal)
        live.receive(signal)
    }

    func directReady(for model: DashModel?) -> Bool {
        guard !connected, previewID != nil, buttonSourceStatus == .ready, let model else { return false }
        if let buttonSourceModel { return model.reportKey == buttonSourceModel }
        return legacyVersion != nil && (model.canCheck || legacyPreviewModel == model)
    }

    func canStartPairing(for model: DashModel) -> Bool {
        // V1 has a separate working Wi-Fi setup. This trial must prove EasyConn itself.
        if model.is368GV1 { return connected && model.canPairButtons }
        return model.canPairButtons && (connected || (directReady(for: model)
            && (buttonSourceModel != nil || legacyPreviewModel == model)))
    }

    func awaitingLegacyKey(for model: DashModel) -> Bool {
        guard !connected, previewID != nil, let legacyVersion,
              (1...DashKeyClient.currentVersion).contains(legacyVersion),
              buttonSourceStatus == .ready, legacyPreviewModel != model else { return false }
        return model == .g368ETC || model.usesModeAndSet
    }

    mutating func previewPage(_ mode: Int, at time: TimeInterval) {
        guard !connected, previewID != nil, legacyVersion != nil else { return }
        previewGate.page(mode, at: time)
    }

    mutating func previewKey(_ key: HandlebarKey, model: DashModel?, at time: TimeInterval) {
        guard !connected, previewID != nil, let model, buttonSourceStatus == .ready,
              controlLayout == nil else { return }
        if let legacyVersion {
            guard (1...DashKeyClient.currentVersion).contains(legacyVersion),
                  previewGate.allows(at: time), !key.button.isDirection else { return }
            if model.canPairButtons && !model.is368GV1 {
                guard legacyPreviewModel == model || awaitingLegacyKey(for: model),
                      HandlebarKey.Button.forModel(model).contains(key.button),
                      key.press == .short else { return }
                legacyPreviewModel = model
            }
        }
        guard directReady(for: model) else { return }
        show(.sender(key))
        captureSender(key)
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
                legacyPreviewModel = nil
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
        legacyPreviewModel = nil
        previewGate = HandlebarGate()
        // A failed background reconnection to the optional sender cannot erase a live EasyConn press.
        if !connected || !live.isEasyConn { live = LiveButtonReading() }
        controlLayout = nil
        buttonSourceModel = nil
        buttonSourceStatus = nil
    }

    func acceptsSender(profile: DashModel?) -> Bool {
        if !connected { return directReady(for: pairing?.model ?? profile) }
        guard let buttonSourceModel else { return legacyVersion != nil && buttonSourceStatus == .ready }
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
        guard canStartPairing(for: model), testID == nil,
              let pairing = ButtonPairing(model: model, legacyOKOnly: !connected && legacyPreviewModel == model)
        else { return }
        live = LiveButtonReading()
        testID = UUID()
        self.pairing = pairing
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
        if legacyVersion != nil, pairing?.model == .g368ETC {
            pairing?.receiveLegacyOK(key)
            return
        }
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
        pairing = nil
        surveyModel = nil
        surveySignal = nil
        testID = nil
    }
}
