import SwiftUI
import UIKit
import WebKit

/// YouTube for the dash: browse and search on YouTube's own mobile site; picking a video plays it
/// through `DashVideoPlayer` into the dash picture (not on the page), so it keeps playing with the
/// phone locked. During navigation the dash draws the next maneuver over the video.
struct DashYouTubeView: View {
    @ObservedObject var dashScreen: DashScreenService
    @ObservedObject private var player: DashVideoPlayer
    @Environment(\.dismiss) private var dismiss
    @StateObject private var page = YouTubePage()

    init(dashScreen: DashScreenService) {
        self.dashScreen = dashScreen
        player = dashScreen.video
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if player.videoID != nil {
                    nowPlaying
                    Divider()
                }
                YouTubeWebView(page: page)
            }
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle("YouTube บนจอรถ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ปิด") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { page.goBack() } label: { Image(systemName: "chevron.backward") }
                        .disabled(!page.canGoBack)
                        .accessibilityLabel("ย้อนกลับ")
                    Button { page.goHome() } label: { Image(systemName: "house") }
                        .accessibilityLabel("หน้าแรก YouTube")
                }
            }
            .onAppear {
                dashScreen.previewEnabled = true
                page.onVideo = { id in play(id) }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var nowPlaying: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                Color(white: 0.07)
                if dashScreen.isRunning, let preview = dashScreen.preview {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                } else {
                    ProgressView()
                }
            }
            .aspectRatio(1280.0 / 528.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityLabel("ภาพบนจอรถ")

            Text(player.isLoading ? "กำลังเปิดวิดีโอ…" : (player.title.isEmpty ? "YouTube" : player.title))
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)

            DashVideoDisplayButton(dashScreen: dashScreen)

            Picker("ความชัดวิดีโอ", selection: Binding(
                get: { player.quality },
                set: { player.setQuality($0) }
            )) {
                ForEach(DashVideoQuality.allCases, id: \.self) { quality in
                    Text(quality.label).tag(quality)
                }
            }
            .pickerStyle(.menu)

            if let error = player.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if player.duration > 0 {
                ProgressView(value: min(player.position, player.duration), total: player.duration)
                    .tint(AppTheme.accent)
                HStack {
                    Text(Self.clock(player.position))
                    Spacer()
                    Text(Self.clock(player.duration))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 28) {
                Spacer()
                Button { player.seek(by: -10) } label: { Image(systemName: "gobackward.10") }
                    .accessibilityLabel("ย้อน 10 วินาที")
                Button { player.togglePause() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46))
                }
                .accessibilityLabel(player.isPlaying ? "หยุดชั่วคราว" : "เล่น")
                Button { player.seek(by: 10) } label: { Image(systemName: "goforward.10") }
                    .accessibilityLabel("ข้าม 10 วินาที")
                Spacer()
            }
            .font(.title2)
            .disabled(player.isLoading)
            .overlay(alignment: .trailing) {
                Button(role: .destructive) { player.stop() } label: {
                    Image(systemName: "stop.circle")
                        .font(.title2)
                }
                .accessibilityLabel("หยุดวิดีโอและกลับไปที่แผนที่")
            }

            Text("เปิดการนำทางเพื่อดูคำบอกทางบนวิดีโอ ล็อกจอโทรศัพท์ได้")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }

    private func play(_ id: String) {
        if !dashScreen.isRunning { dashScreen.start() }
        if player.videoID == nil { dashScreen.showMapOverVideo(false) }
        player.play(videoID: id)
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

struct DashVideoDisplayButton: View {
    @ObservedObject var dashScreen: DashScreenService
    @ObservedObject private var player: DashVideoPlayer

    init(dashScreen: DashScreenService) {
        self.dashScreen = dashScreen
        player = dashScreen.video
    }

    var body: some View {
        if dashScreen.isRunning, player.videoID != nil {
            let mapShown = dashScreen.showsMapOverVideo
            Button { dashScreen.showMapOverVideo(!mapShown) } label: {
                Label(mapShown ? "แสดงวิดีโอบนจอรถ" : "แสดงแผนที่บนจอรถ",
                      systemImage: mapShown ? "play.rectangle" : "map")
            }
            .buttonStyle(.bordered)
            .padding(.bottom, 8)
            .accessibilityHint("สลับภาพบนจอรถโดยเล่นวิดีโอต่อ")
        }
    }
}

/// Video IDs from YouTube links: watch pages, Shorts and youtu.be.
enum YouTubeLink {
    static func videoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        var candidate: String?
        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            candidate = parts.first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if parts.first == "watch" {
                candidate = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "v" }?.value
            } else if parts.count >= 2, ["shorts", "live", "embed"].contains(parts[0]) {
                candidate = parts[1]
            }
        }
        guard let id = candidate, id.count == 11,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return id
    }
}

@MainActor
final class YouTubePage: ObservableObject {
    static let home = URL(string: "https://m.youtube.com")!
    @Published fileprivate(set) var canGoBack = false
    var onVideo: ((String) -> Void)?
    fileprivate weak var webView: WKWebView?
    private var lastPicked: (id: String, at: Date)?

    func goBack() { webView?.goBack() }
    func goHome() { webView?.load(URLRequest(url: Self.home)) }

    /// The page moved to a video: play it ourselves and step the page back to the list.
    fileprivate func opened(_ url: URL) {
        guard let id = YouTubeLink.videoID(from: url) else { return }
        webView?.evaluateJavaScript("document.querySelectorAll('video').forEach(function (v) { v.muted = true; v.pause(); });")
        if let last = lastPicked, last.id == id, Date().timeIntervalSince(last.at) < 3 { return }
        lastPicked = (id, Date())
        onVideo?(id)
        if webView?.canGoBack == true { webView?.goBack() } else { goHome() }
    }
}

private struct YouTubeWebView: UIViewRepresentable {
    let page: YouTubePage

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // The page never plays by itself: videos play through the dash player instead.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsPictureInPictureMediaPlayback = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.backgroundColor = .black
        view.isOpaque = false
        context.coordinator.observe(view)
        page.webView = view
        view.load(URLRequest(url: YouTubePage.home))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.observations = []
    }

    final class Coordinator: NSObject {
        let page: YouTubePage
        var observations: [NSKeyValueObservation] = []

        init(page: YouTubePage) { self.page = page }

        /// YouTube's site changes page without loading (history.pushState), so watch the URL.
        func observe(_ view: WKWebView) {
            observations = [
                view.observe(\.url, options: [.new]) { [weak self] view, _ in
                    guard let url = view.url else { return }
                    Task { @MainActor in self?.page.opened(url) }
                },
                view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                    let canGoBack = view.canGoBack
                    Task { @MainActor in self?.page.canGoBack = canGoBack }
                },
            ]
        }
    }
}
