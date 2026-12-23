import Foundation

/// Which way each of the ETC joystick's signals is. zt_keyd 8 tells four apart (`KEY J1`…`J4`)
/// but not which is up: the reports so far do not say, so the button test asks the rider for one
/// way after another and keeps the answers.
struct JoystickWays: Equatable {
    /// The order the rider is asked in.
    static let asked: [HandlebarKey.Button] = [.up, .down, .left, .right]

    /// zt_keyd's signal (1…4) of each way learned.
    private(set) var signals: [HandlebarKey.Button: Int] = [:]

    var isComplete: Bool { Self.asked.allSatisfy { signals[$0] != nil } }

    func way(of signal: Int) -> HandlebarKey.Button? {
        signals.first { $0.value == signal }?.key
    }

    /// Whether `signal` was free and is now `way`'s.
    mutating func learn(_ way: HandlebarKey.Button, signal: Int) -> Bool {
        guard Self.asked.contains(way), (1 ... 4).contains(signal), self.way(of: signal) == nil else { return false }
        signals[way] = signal
        return true
    }

    func key(_ signal: Int, _ press: HandlebarKey.Press) -> HandlebarKey? {
        way(of: signal).map { HandlebarKey(button: $0, press: press) }
    }

    /// `UP=1 DOWN=2`, for the report and to keep.
    var text: String {
        Self.asked.compactMap { way in signals[way].map { "\(way.rawValue)=\($0)" } }.joined(separator: " ")
    }

    init() {}

    init(text: String) {
        for word in text.split(separator: " ") {
            let pair = word.split(separator: "=").map(String.init)
            guard pair.count == 2, let way = HandlebarKey.Button(rawValue: pair[0]), let signal = Int(pair[1]) else { continue }
            _ = learn(way, signal: signal)
        }
    }

    private static let savedKey = "joystickWays"

    static var saved: JoystickWays {
        get { JoystickWays(text: UserDefaults.standard.string(forKey: savedKey) ?? "") }
        set { UserDefaults.standard.set(newValue.text, forKey: savedKey) }
    }
}

/// The button test asking for one way after another. Pure: the caller passes the time.
struct JoystickLesson {
    private(set) var ways = JoystickWays()
    private var index = 0
    private var learnedAt: TimeInterval = -.infinity

    /// The way asked for now; nil once all were.
    var asking: HandlebarKey.Button? { index < JoystickWays.asked.count ? JoystickWays.asked[index] : nil }
    var step: Int { min(index + 1, JoystickWays.asked.count) }

    enum Answer: Equatable {
        case learned
        /// The signal already belongs to another way.
        case taken(HandlebarKey.Button)
        case ignored
    }

    /// One push may say SHORT and then LONG; what follows an answer this soon is still that push.
    static let settleTime: TimeInterval = 1

    mutating func hear(_ signal: Int, at time: TimeInterval) -> Answer {
        guard let way = asking else { return .ignored }
        if let other = ways.way(of: signal) {
            return time - learnedAt < Self.settleTime ? .ignored : .taken(other)
        }
        guard ways.learn(way, signal: signal) else { return .ignored }
        learnedAt = time
        index += 1
        return .learned
    }

    mutating func skip() {
        if asking != nil { index += 1 }
    }
}
