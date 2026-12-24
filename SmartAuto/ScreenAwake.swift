import SwiftUI
import UIKit

/// Keeps the iPhone's screen on for as long as someone needs it: an iPhone that locks itself
/// drops its connection to the dash, in the middle of an installation too.
@MainActor
enum ScreenAwake {
    private static var holders: Set<String> = []

    static func hold(_ holder: String, _ on: Bool = true) {
        if on { holders.insert(holder) } else { holders.remove(holder) }
        UIApplication.shared.isIdleTimerDisabled = !holders.isEmpty
    }
}

extension View {
    /// The screen stays on while this view is shown.
    @MainActor
    func keepsScreenOn(_ holder: String) -> some View {
        onAppear { ScreenAwake.hold(holder) }
            .onDisappear { ScreenAwake.hold(holder, false) }
    }
}
