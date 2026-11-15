import CoreLocation
import SwiftUI
import UIKit
import WebKit

/// YouTube on the dash. The dash only takes a video stream, and a web page's video cannot be drawn
/// into our own dash picture, so this page shares the phone's screen (the broadcast extension) while
/// it is open: landscape, the phone kept awake, the map dash paused. Closing it ends the share and
/// brings the map back.
///
/// Video only while the bike stands still: from about 10 km/h the video pauses and a cover hides it,
/// on the phone and so on the dash; it plays again only when the rider taps play after stopping.
struct DashVideoScreen: View {
    @ObservedObject var dashScreen: DashScreenService
    @Environment(\.dismiss) private var dismiss
    @StateObject private var launcher = BroadcastLauncher()
    @StateObject private var web = YouTubeController()
    @StateObject private var motion = StandstillGuard()
    @State private var share = BroadcastStatus.idle
    @State private var mapWasOn = false

    private let statusTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            controls
            ZStack {
                YouTubeWebView(controller: web)
                if motion.isMoving || motion.isBlocked {
                    movingCover
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .background(BroadcastPickerHost(launcher: launcher).frame(width: 1, height: 1))
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear(perform: open)
        .onDisappear(perform: close)
        .onReceive(statusTimer) { _ in
            share = SharedStore.readStatus()
            if motion.isMoving { web.pause() }
        }
        .onChange(of: motion.isMoving) { moving in
            if moving { web.pause() }
        }
    }

    private var isSharing: Bool {
        share.updatedAt.timeIntervalSinceNow > -3 && [.streaming, .waitingForDash, .connecting, .searching].contains(share.state)
    }

    /// A narrow rail beside the page, so it never covers YouTube's own buttons.
    private var controls: some View {
        VStack(spacing: 6) {
            ControlButton(symbol: "xmark", label: "ปิดวิดีโอ") { dismiss() }
            ControlButton(symbol: "chevron.backward", label: "ย้อนกลับ") { web.goBack() }
                .disabled(!web.canGoBack)
                .opacity(web.canGoBack ? 1 : 0.4)
            ControlButton(symbol: "house", label: "หน้าแรก YouTube") { web.goHome() }
            Spacer(minLength: 6)
            Button { if !isSharing { launcher.launch() } } label: {
                VStack(spacing: 4) {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 15, weight: .semibold))
                    Circle()
                        .fill(shareColor)
                        .frame(width: 8, height: 8)
                }
                .frame(width: 44, height: 52)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityLabel(isSharing ? share.state.title : "ส่งขึ้นจอรถ")
        }
        .padding(.vertical, 8)
        .frame(width: 52)
    }

    private var shareColor: Color {
        guard isSharing else { return .gray }
        return share.state == .streaming ? .green : .orange
    }

    private var movingCover: some View {
        ZStack {
            Color.black.opacity(0.94).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: motion.isBlocked ? "location.slash" : "hand.raised.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.orange)
                Text(motion.isBlocked ? "เปิดสิทธิ์ตำแหน่งเพื่อดูวิดีโอ" : "หยุดรถก่อนดูวิดีโอ")
                    .font(.title2.bold())
                Text(motion.isBlocked
                     ? "แอปใช้ตำแหน่งตรวจว่ารถจอดอยู่ วิดีโอจึงเล่นได้เฉพาะตอนรถหยุด"
                     : "วิดีโอหยุดไว้ระหว่างขับ เมื่อรถหยุดแล้วแตะเล่นต่อได้")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if let speed = motion.speedKmh, motion.isMoving {
                    Text("\(speed) km/h")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                if motion.isBlocked {
                    Button("เปิดการตั้งค่า") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(32)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func open() {
        OrientationLock.set(.landscape, rotateTo: .landscapeRight)
        UIApplication.shared.isIdleTimerDisabled = true
        motion.start()
        // One picture at a time goes to the dash: pause the map while the screen is shared.
        dashScreen.heldForVideo = true
        mapWasOn = dashScreen.isRunning
        if mapWasOn { dashScreen.stop(byUser: false, reason: "for video") }
        EventLog.record("VIDEO", "Video screen opened; map dash was \(mapWasOn ? "on" : "off").")
        // The system asks the rider to confirm screen sharing; give the page a moment to turn first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if !isSharing { launcher.launch() }
        }
    }

    private func close() {
        web.pause()
        motion.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        OrientationLock.set(.portrait, rotateTo: .portrait)
        SharedStore.requestBroadcastStop()
        let restartMap = mapWasOn
        let dashScreen = dashScreen
        EventLog.record("VIDEO", "Video screen closed; map dash \(restartMap ? "comes back" : "stays off").")
        Task { @MainActor in
            // Let the share hang up first: the dash takes one picture source at a time.
            for _ in 0 ..< 8 {
                let state = SharedStore.readStatus()
                if state.updatedAt.timeIntervalSinceNow < -2 || state.state == .stopped { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            dashScreen.heldForVideo = false
            if restartMap { dashScreen.start() }
        }
    }
}

private struct ControlButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .background(.black.opacity(0.6), in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .frame(width: 44, height: 44)
        .accessibilityLabel(label)
    }
}

// MARK: - Standing still

/// Whether the bike is moving, from GPS speed with some hysteresis so a slow roll at a light does
/// not flicker: moving from 10 km/h, standing again under 3 km/h.
@MainActor
final class StandstillGuard: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var isMoving = false
    @Published private(set) var speedKmh: Int?
    /// No location permission: we cannot tell, so video stays covered.
    @Published private(set) var isBlocked = false
    private let manager = CLLocationManager()

    func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        update(manager.authorizationStatus)
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    private func update(_ status: CLAuthorizationStatus) {
        isBlocked = status == .denied || status == .restricted
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.update(status) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let speed = location.speed
        let accuracy = location.horizontalAccuracy
        Task { @MainActor in
            self.isMoving = StandstillRule.moving(after: speed, accuracy: accuracy, wasMoving: self.isMoving)
            self.speedKmh = speed >= 0 ? Int((speed * 3.6).rounded()) : nil
        }
    }
}

enum StandstillRule {
    static let movingFrom = 10.0 / 3.6
    static let standingUnder = 3.0 / 3.6

    /// The next moving state from a GPS speed in m/s (negative = unknown) and its accuracy in m.
    static func moving(after speed: Double, accuracy: Double, wasMoving: Bool) -> Bool {
        guard speed >= 0, accuracy >= 0, accuracy <= 65 else { return wasMoving }
        if speed >= movingFrom { return true }
        if speed < standingUnder { return false }
        return wasMoving
    }
}

// MARK: - YouTube page

@MainActor
final class YouTubeController: ObservableObject {
    static let home = URL(string: "https://m.youtube.com")!
    @Published fileprivate(set) var canGoBack = false
    fileprivate weak var webView: WKWebView?

    func goBack() { webView?.goBack() }

    func goHome() { webView?.load(URLRequest(url: Self.home)) }

    /// Pauses every video on the page, including one that started by itself (autoplay next).
    func pause() {
        webView?.evaluateJavaScript("document.querySelectorAll('video').forEach(function (v) { v.pause(); });")
    }
}

private struct YouTubeWebView: UIViewRepresentable {
    let controller: YouTubeController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // Picture in picture would keep playing outside this page, past the moving check.
        configuration.allowsPictureInPictureMediaPlayback = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.backgroundColor = .black
        view.isOpaque = false
        context.coordinator.observe(view)
        controller.webView = view
        view.load(URLRequest(url: YouTubeController.home))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.evaluateJavaScript("document.querySelectorAll('video').forEach(function (v) { v.pause(); });")
        coordinator.observation = nil
    }

    final class Coordinator: NSObject {
        let controller: YouTubeController
        var observation: NSKeyValueObservation?

        init(controller: YouTubeController) { self.controller = controller }

        func observe(_ view: WKWebView) {
            observation = view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                let canGoBack = view.canGoBack
                Task { @MainActor in self?.controller.canGoBack = canGoBack }
            }
        }
    }
}
