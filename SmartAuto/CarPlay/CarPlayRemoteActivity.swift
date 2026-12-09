import ActivityKit
import UIKit

@MainActor
@available(iOS 18.0, *)
final class CarPlayRemoteActivity {
    static let shared = CarPlayRemoteActivity()
    private var current: Activity<CarPlayRemoteAttributes>?
    private var session: String?
    private var muted = false

    private init() {
        for old in Activity<CarPlayRemoteAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func connected(_ id: String?, muted: Bool) {
        if session != id {
            if let previous = current {
                Task { await previous.end(nil, dismissalPolicy: .immediate) }
            }
            current = nil
            session = id
        }
        let changed = self.muted != muted
        self.muted = muted
        if changed, let current {
            let content = ActivityContent(state: CarPlayRemoteAttributes.ContentState(muted: muted), staleDate: nil)
            Task { await current.update(content) }
        }
        startIfNeeded()
    }

    func startIfNeeded() {
        guard let session, current == nil, UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            current = try Activity.request(attributes: CarPlayRemoteAttributes(session: session),
                content: ActivityContent(state: .init(muted: muted), staleDate: nil), pushType: nil)
        } catch {
            EventLog.record("CARPLAY", "Live Activity: " + error.localizedDescription)
        }
    }
}
