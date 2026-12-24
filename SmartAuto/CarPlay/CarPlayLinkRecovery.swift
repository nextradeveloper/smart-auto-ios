import Foundation

/// EasyConn and the iPhone's CarPlay session can disconnect independently. Only a
/// new source keyframe proves that the previous session survived a dash reconnect.
struct CarPlayLinkRecovery {
    enum Action: Equatable {
        case none, requestKeyFrame, restartReceiver(address: String)
    }

    private enum State {
        case initial, linked, disconnected
        case refreshing(keyFrames: Int, deadline: TimeInterval)
    }
    private var state: State = .initial

    /// Only pause once, even if discovering the dash takes many attempts.
    mutating func linkLost() -> Bool {
        switch state {
        case .initial, .disconnected:
            return false
        case .linked, .refreshing:
            state = .disconnected
            return true
        }
    }

    /// Called on link-up and each status tick while connected. Read the Wi-Fi
    /// address only during recovery, and wait for DHCP if it isn't available yet.
    mutating func linked(hasEventChannel: Bool, receiverAddress: String, wifiAddress: () -> String?,
                         keyFrames: Int, now: TimeInterval) -> Action {
        switch state {
        case .initial:
            state = .linked
            return .none
        case .linked:
            return .none
        case .disconnected:
            guard let address = wifiAddress() else { return .none }
            guard hasEventChannel, address == receiverAddress else {
                state = .linked
                return .restartReceiver(address: address)
            }
            // Give forceKeyFrame and its one-second retries a chance on a short drop.
            state = .refreshing(keyFrames: keyFrames, deadline: now + 3)
            return .requestKeyFrame
        case let .refreshing(previous, deadline):
            if hasEventChannel, keyFrames != previous {
                state = .linked
                return .none
            }
            guard !hasEventChannel || now >= deadline, let address = wifiAddress() else { return .none }
            state = .linked
            return .restartReceiver(address: address)
        }
    }
}
