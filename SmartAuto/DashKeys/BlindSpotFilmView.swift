import AVFoundation
import SwiftUI
import UIKit

/// First page of the blind-spot warning. On sale: straight on, to the dash and the shop. Not on sale (a tick in the
/// shop's admin page): the preview film, over and over.
struct BlindSpotFilmView: View {
    /// On sale, or bought already: go on.
    let proceed: () -> Void

    private enum Stage: Equatable {
        case loading
        case film(URL?)
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stage: Stage = .loading
    @State private var isPlaying = true
    @State private var hasSound = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch stage {
            case .loading:
                ProgressView()
            case let .film(file):
                if let file {
                    LoopingFilm(file: file, isPlaying: isPlaying, hasSound: hasSound)
                        .padding(.bottom, 84)   // the words below, on small phones
                        .ignoresSafeArea(edges: .top)
                        .contentShape(Rectangle())
                        .onTapGesture { isPlaying.toggle() }
                        .accessibilityLabel(Text("วิดีโอตัวอย่างเตือนมุมอับ"))
                        .accessibilityAddTraits(.startsMediaSession)
                }
            case let .failed(reason):
                VStack(spacing: 20) {
                    Text(reason).multilineTextAlignment(.center)
                    Button("ลองอีกครั้ง") { Task { await load() } }.buttonStyle(VehicleActionStyle())
                }
                .padding(24)
            }
            VStack {
                HStack {
                    Button("ปิด") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                    Spacer()
                    if case .film(.some) = stage {
                        Button { hasSound.toggle() } label: {
                            Image(systemName: hasSound ? "speaker.wave.2.fill" : "speaker.slash.fill").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(hasSound ? Text("ปิดเสียง") : Text("เปิดเสียง"))
                    }
                }
                .foregroundStyle(.white)
                Spacer()
                if case .film = stage {
                    Text("เตือนมุมอับ ยังไม่เปิดขาย").font(.headline)
                    Button("ซื้อไว้แล้ว") { go() }.buttonStyle(SetupSecondaryButtonStyle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .preferredColorScheme(.dark)
        .task {
            isPlaying = !reduceMotion
            await load()
        }
    }

    private func load() async {
        stage = .loading
        do {
            let offer = try await BlindSpotShop.offer(for: BlindSpotShop.lastDash)
            if offer.open || offer.licensed { return go() }
            stage = .film(offer.film == nil ? nil : try await BlindSpotShop.film(offer.film ?? ""))
        } catch is CancellationError {
        } catch let refusal as BlindSpotShop.Refusal {
            stage = .failed(refusal.code == "CLOSED" ? BlindSpotShop.message(for: "CLOSED") : String(localized: "ร้านไม่ตอบ ลองอีกครั้ง"))
        } catch {
            stage = .failed(String(localized: "ไม่มีอินเทอร์เน็ต เปิดเน็ตมือถือแล้วลองอีกครั้ง"))
        }
    }

    private func go() {
        dismiss()
        proceed()
    }
}

/// Plays a file without a gap between the end and the beginning. Silent until asked; other apps' music goes on.
private struct LoopingFilm: UIViewRepresentable {
    let file: URL
    let isPlaying: Bool
    let hasSound: Bool

    func makeUIView(context: Context) -> FilmView { FilmView(file: file) }

    func updateUIView(_ view: FilmView, context: Context) {
        view.setSound(hasSound)
        view.setPlaying(isPlaying)
    }

    static func dismantleUIView(_ view: FilmView, coordinator: ()) { view.stop() }

    final class FilmView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }

        private let player = AVQueuePlayer()
        private let looper: AVPlayerLooper
        private var isPlaying = false
        private var changedSession = false
        private var observer: NSObjectProtocol?

        init(file: URL) {
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
            super.init(frame: .zero)
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            useSession(.ambient)
            let layer = layer as? AVPlayerLayer
            layer?.player = player
            layer?.videoGravity = .resizeAspect
            // iOS stops it when the app goes to the background
            observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isPlaying else { return }
                self.player.play()
            }
        }

        required init?(coder: NSCoder) { nil }

        func setPlaying(_ on: Bool) {
            isPlaying = on
            if on { player.play() } else { player.pause() }
        }

        func setSound(_ on: Bool) {
            guard player.isMuted == on else { return }
            useSession(on ? .playback : .ambient)   // asked for: heard with the ring switch off, too
            player.isMuted = !on
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            player.pause()
            looper.disableLooping()
            if changedSession { try? AVAudioSession.sharedInstance().setCategory(.soloAmbient) }
        }

        /// The fallback CarPlay's own session is left alone.
        private func useSession(_ category: AVAudioSession.Category) {
            let session = AVAudioSession.sharedInstance()
            guard changedSession || [.soloAmbient, .ambient].contains(session.category) else { return }
            changedSession = true
            try? session.setCategory(category, options: [.mixWithOthers])
        }
    }
}
