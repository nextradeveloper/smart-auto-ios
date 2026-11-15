import AVFoundation
import CoreGraphics
import CoreVideo
import MediaPlayer
import QuartzCore
import YouTubeKit

enum DashVideoQuality: String, CaseIterable {
    case fast, sharp

    var label: String {
        switch self {
        case .fast: return "สูงสุด 360p"
        case .sharp: return "สูงสุด 720p"
        }
    }
}

/// Plays a YouTube video for the dash without sharing the phone's screen: AVPlayer plays the stream
/// (sound to the phone's output, the helmet headset), and the dash frame loop takes its pictures
/// from `frames`, so it keeps going with the phone locked like the map does.
///
/// The stream comes straight from YouTube through YouTubeKit (outside YouTube's own player, so not
/// for the App Store). Playback starts with a muxed stream when available, then can switch to
/// separate tracks for up to 720p while playback is already underway.
@MainActor
final class DashVideoPlayer: ObservableObject {
    @Published private(set) var videoID: String?
    @Published private(set) var title = ""
    @Published private(set) var isLoading = false
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var error: String?
    @Published private(set) var quality = DashVideoQuality(rawValue: UserDefaults.standard.string(forKey: "dashVideoQuality") ?? "") ?? .fast

    /// Read by the dash render queue.
    nonisolated let frames = DashVideoFrames()
    private let player = AVPlayer()
    private var loadTask: Task<Void, Never>?
    private var loadTimeoutTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var remoteCommandsReady = false

    init() {
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] time in
            Task { @MainActor in self?.tick(time) }
        }
    }

    func setQuality(_ quality: DashVideoQuality) {
        guard quality != self.quality else { return }
        self.quality = quality
        UserDefaults.standard.set(quality.rawValue, forKey: "dashVideoQuality")
        if let videoID {
            play(videoID: videoID, force: true, resumeAt: position, shouldPlay: isPlaying || isLoading)
        }
    }

    func play(videoID: String, force: Bool = false, resumeAt: Double = 0, shouldPlay: Bool = true) {
        guard force || videoID != self.videoID || player.currentItem == nil else {
            if !isPlaying { resume() }
            return
        }
        loadTask?.cancel()
        loadTimeoutTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        frames.attach(nil)
        self.videoID = videoID
        title = ""
        position = 0
        duration = 0
        error = nil
        isLoading = true
        isPlaying = false
        let quality = self.quality
        log("Loading \(videoID).")
        loadTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self, !Task.isCancelled, self.videoID == videoID, self.isLoading else { return }
            self.loadTask?.cancel()
            self.isLoading = false
            self.error = "เปิดวิดีโอใช้เวลานานเกินไป ตรวจสอบอินเทอร์เน็ตแล้วลองอีกครั้ง"
            self.log("Timed out loading \(videoID).")
        }
        loadTask = Task { [weak self] in
            do {
                let video = YouTube(videoID: videoID, methods: [.local, .remote])
                let streams = try await video.streams.filter(\.isNativelyPlayable)
                let muxed = streams.filter(\.includesVideoAndAudioTrack)
                    .max { ($0.videoResolution ?? 0) < ($1.videoResolution ?? 0) }
                let item: AVPlayerItem
                if let muxed {
                    item = AVPlayerItem(url: muxed.url)
                } else if let sharp = await Self.makeSharpItem(from: streams, betterThan: nil) {
                    item = sharp
                } else {
                    throw URLError(.resourceUnavailable)
                }
                guard let self, !Task.isCancelled, self.videoID == videoID else { return }
                self.loadTimeoutTask?.cancel()
                self.start(item, title: "", resumeAt: resumeAt, shouldPlay: shouldPlay)
                if quality == .sharp, let muxed,
                   let sharper = await Self.makeSharpItem(from: streams, betterThan: muxed.videoResolution ?? 0),
                   !Task.isCancelled, self.videoID == videoID, self.quality == .sharp {
                    let currentTime = self.player.currentTime().seconds
                    self.start(sharper, title: self.title,
                               resumeAt: currentTime.isFinite ? max(0, currentTime) : self.position,
                               shouldPlay: self.isPlaying)
                }
                // Metadata is optional and must not hold up playback.
                let name = ((try? await video.metadata) ?? nil)?.title ?? ""
                guard !Task.isCancelled, self.videoID == videoID else { return }
                self.title = name
                self.updateNowPlaying()
            } catch {
                guard let self, !Task.isCancelled, self.videoID == videoID else { return }
                self.loadTimeoutTask?.cancel()
                self.isLoading = false
                self.error = "เปิดวิดีโอนี้ไม่ได้ ลองวิดีโออื่น"
                self.log("Could not load \(videoID): \(error.localizedDescription)")
            }
        }
    }

    func togglePause() {
        isPlaying ? pause() : resume()
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        guard player.currentItem != nil else { return }
        activateAudio()
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func seek(by seconds: Double) {
        guard player.currentItem != nil else { return }
        let target = max(0, min(position + seconds, duration > 0 ? duration - 1 : position + seconds))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        position = target
        updateNowPlaying()
    }

    func stop() {
        loadTask?.cancel()
        loadTimeoutTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        frames.attach(nil)
        videoID = nil
        title = ""
        isLoading = false
        isPlaying = false
        position = 0
        duration = 0
        DashVoice.videoHoldsAudio = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Loading

    private static func makeSharpItem(from streams: [YouTubeKit.Stream], betterThan resolution: Int?) async -> AVPlayerItem? {
        // 720p at most: the dash is 528 rows, and the picture is scaled on the phone's CPU.
        let videoOnly = streams
            .filter { $0.includesVideoTrack && !$0.includesAudioTrack && ($0.videoResolution ?? 0) <= 720 }
            .max { ($0.videoResolution ?? 0) < ($1.videoResolution ?? 0) }
        let audioOnly = streams
            .filter { $0.includesAudioTrack && !$0.includesVideoTrack && $0.fileExtension == .m4a }
            .max { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) }
        if let videoOnly, let audioOnly,
           resolution.map({ (videoOnly.videoResolution ?? 0) > $0 }) ?? true,
           let item = try? await composed(video: videoOnly.url, audio: audioOnly.url) {
            EventLog.record("YT", "Playing \(videoOnly.videoResolution ?? 0)p video with separate audio.")
            return item
        }
        return nil
    }

    /// One item from a video-only and an audio-only stream.
    private static func composed(video: URL, audio: URL) async throws -> AVPlayerItem {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first
        else { throw URLError(.cannotParseResponse) }
        let videoRange = try await videoTrack.load(.timeRange)
        let audioRange = try await audioTrack.load(.timeRange)
        let length = CMTimeMinimum(videoRange.duration, audioRange.duration)
        let composition = AVMutableComposition()
        guard let videoOut = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioOut = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw URLError(.cannotDecodeContentData) }
        try videoOut.insertTimeRange(CMTimeRange(start: videoRange.start, duration: length), of: videoTrack, at: .zero)
        try audioOut.insertTimeRange(CMTimeRange(start: audioRange.start, duration: length), of: audioTrack, at: .zero)
        videoOut.preferredTransform = try await videoTrack.load(.preferredTransform)
        return AVPlayerItem(asset: composition)
    }

    private func start(_ item: AVPlayerItem, title: String, resumeAt: Double, shouldPlay: Bool) {
        self.title = title
        isLoading = false
        frames.attach(item)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                             queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.updateNowPlaying()
            }
        }
        player.replaceCurrentItem(with: item)
        setUpRemoteCommands()
        if resumeAt > 0 {
            player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
            position = resumeAt
        }
        if shouldPlay { resume() } else { updateNowPlaying() }
        log("Playing \(videoID ?? "") (\(title)).")
    }

    // MARK: Sound, lock screen and headset buttons

    private func activateAudio() {
        DashVoice.videoHoldsAudio = true
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            log("Audio session failed: \(error.localizedDescription)")
        }
    }

    private func setUpRemoteCommands() {
        guard !remoteCommandsReady else { return }
        remoteCommandsReady = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePause() }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.seek(by: 10) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.seek(by: -10) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard videoID != nil else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title.isEmpty ? "YouTube" : title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
    }

    private func tick(_ time: CMTime) {
        guard let item = player.currentItem else { return }
        position = time.seconds.isFinite ? time.seconds : 0
        let total = item.duration.seconds
        if total.isFinite, total > 0, total != duration {
            duration = total
            updateNowPlaying()
        }
        frames.progress = duration > 0 ? position / duration : 0
        frames.playing = isPlaying
    }

    private func log(_ text: String) {
        EventLog.record("YT", text)
    }
}

/// The video's newest picture for the dash render queue. Thread-safe.
final class DashVideoFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var output: AVPlayerItemVideoOutput?
    private var last: CGImage?
    private var progressValue: Double = 0
    private var playingValue = false
    // Frame counts for the log, to see whether pictures keep coming with the phone locked.
    private var newFrames = 0

    var progress: Double {
        get { lock.lock(); defer { lock.unlock() }; return progressValue }
        set { lock.lock(); progressValue = newValue; lock.unlock() }
    }

    var playing: Bool {
        get { lock.lock(); defer { lock.unlock() }; return playingValue }
        set { lock.lock(); playingValue = newValue; lock.unlock() }
    }

    /// Whether a video is loaded, so the dash shows it instead of the map.
    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return output != nil
    }

    func attach(_ item: AVPlayerItem?) {
        let output: AVPlayerItemVideoOutput? = item.map { _ in
            AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
        }
        if let item, let output { item.add(output) }
        lock.lock()
        self.output = output
        last = nil
        progressValue = 0
        lock.unlock()
    }

    /// The newest picture, or the last one while paused or between frames.
    func latest() -> CGImage? {
        lock.lock()
        let output = self.output
        lock.unlock()
        guard let output else { return nil }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
           let image = Self.image(from: buffer) {
            lock.lock()
            last = image
            newFrames += 1
            lock.unlock()
            return image
        }
        lock.lock(); defer { lock.unlock() }
        return last
    }

    /// New pictures since the last call, for the log.
    func takeFrameCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        let count = newFrames
        newFrames = 0
        return count
    }

    private static func image(from buffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        // Copied, so the buffer can go back to the player at once.
        guard let provider = CGDataProvider(data: Data(bytes: base, count: bytesPerRow * height) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Whether the bike is moving, from GPS speed with hysteresis so rolling up to a light does not
/// flicker between video and map: moving from 10 km/h, standing again under 3 km/h.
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

enum DashVideoLayout {
    /// The largest rect with the picture's shape, centred in the screen.
    static func fit(_ picture: CGSize, in screen: CGSize) -> CGRect {
        guard picture.width > 0, picture.height > 0 else { return CGRect(origin: .zero, size: screen) }
        let scale = min(screen.width / picture.width, screen.height / picture.height)
        let size = CGSize(width: (picture.width * scale).rounded(), height: (picture.height * scale).rounded())
        return CGRect(x: ((screen.width - size.width) / 2).rounded(), y: ((screen.height - size.height) / 2).rounded(),
                      width: size.width, height: size.height)
    }
}
