import SwiftUI

/// The in-app CarPlay (the iPhone runs it and sends the picture to the dash, CarPlayDash), only a
/// fallback. CarPlay on the dash (DashCarPlay) is the way for everyone it can reach; this is for
/// riders it cannot — a bike whose dash the app cannot run CarPlay on yet — and only on iOS 27.3
/// and earlier, because iOS 27.4 shut the private transport the in-app receiver needs.
///
/// Nothing here starts on its own: CarPlayDash is built only when the fallback screen is open, so
/// it never competes with CarPlay on the dash for the iPhone's one CarPlay session.
enum InAppCarPlayFallback {
    /// iOS 27.4 is where the private transport stopped working.
    static var blockedByOS: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 4, patchVersion: 0))
    }

    /// Show it only where CarPlay on the dash cannot serve this bike, and the OS still allows it.
    static var isOffered: Bool {
        !blockedByOS && !DashModel.savedSupportsDashCarPlay && !DashCarPlay.isInstalled
    }
}

/// Owns the CarPlayDash the fallback UI drives. Reached from the dash tab, only when offered.
struct InAppCarPlayFallbackView: View {
    @StateObject private var carPlay = CarPlayDash()
    var body: some View { CarPlayTabView(carPlay: carPlay) }
}
