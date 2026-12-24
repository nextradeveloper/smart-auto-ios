import Foundation

/// Joining Wi-Fi and getting an address are separate events. A successful hotspot
/// request (including "already associated") proves neither of them.
struct DashWiFiJoin {
    enum Action: Equatable {
        case request(String?)
        case waitingForNetwork
        case waitingForAddress
        case retry(String)
        case stalled
        case ready(String)
        case timedOut
    }

    private let target: String?
    private(set) var matchedSSID: String?
    private var firstMatch: Duration?
    private var lostAt: Duration?
    private var requested: Bool
    private var retriedAt: Duration?

    init(target: String?, requested: Bool = false) {
        self.target = target
        self.requested = requested
    }

    mutating func update(ssid: String?, hasAddress: Bool, elapsed: Duration, pending: Bool) -> Action {
        // Pin a prefix match to this bike, even if another ZT_ network comes into range.
        let onDash = ssid.map { DashWiFi.matches($0, target: matchedSSID ?? target) } ?? false
        if onDash, let ssid {
            if hasAddress { return .ready(ssid) }
            if matchedSSID == nil {
                matchedSSID = ssid
                firstMatch = elapsed
            }
            lostAt = nil
        }

        // Elapsed time includes any suspension in Settings. Allow time for the iOS
        // join sheet, but never wait indefinitely for its completion handler.
        if elapsed >= .seconds(30) { return .timedOut }
        if let matchedSSID, let firstMatch {
            let waiting = elapsed - firstMatch
            if waiting >= .seconds(15) { return .timedOut }
            if !onDash, lostAt == nil { lostAt = elapsed }
            let dropped = lostAt.map { elapsed - $0 >= .milliseconds(500) } ?? false
            // Give a normal DHCP exchange a chance before asking for this exact
            // network again. Never remove a saved network because DHCP was slow.
            if !pending, retriedAt == nil, dropped || (onDash && waiting >= .seconds(3)) {
                retriedAt = elapsed
                return .retry(matchedSSID)
            }
            if onDash, !pending, let retriedAt, elapsed - retriedAt >= .seconds(2) {
                return .stalled
            }
            return onDash ? .waitingForAddress : .waitingForNetwork
        }
        if !requested {
            requested = true
            return .request(target)
        }
        return !pending && elapsed >= .seconds(15) ? .timedOut : .waitingForNetwork
    }
}
