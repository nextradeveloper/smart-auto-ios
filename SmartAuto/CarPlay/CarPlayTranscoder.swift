import CoreGraphics
import CoreMedia
import Foundation
import VideoToolbox

/// CarPlay's own H.264 is High profile and sent only when the picture changes; the 368G is fed
/// Baseline 3.1 at a steady rate by the official app. This decodes CarPlay with VideoToolbox and
/// re-encodes the latest picture with SoftwareVideoEncoder (minih264e), the encoder whose output
/// the 368G is known to paint, at 20 fps with a key frame every 2 s.
///
/// iOS may invalidate the hardware decoder in the background; the decoder is then rebuilt and a
/// fresh CarPlay key frame requested, and the dash keeps its last picture meanwhile.
final class CarPlayTranscoder {
    static let frameRate = 20
    static let bitRate = 3_000_000
    private static let keyFrameEverySeconds = 2

    /// One Baseline access unit for the dash, on the encode queue.
    var onAccessUnit: ((Data) -> Void)?
    /// Asks CarPlay for a key frame (decoder rebuilt or backlog dropped).
    var onNeedKeyFrame: ((String) -> Void)?

    // Encode queue only (after init): replaced when the dash asks for another picture size.
    private var encoder: SoftwareVideoEncoder
    private var context: CGContext
    private let log: (String) -> Void
    private let decodeQueue = DispatchQueue(label: "smartauto.carplay.decode", qos: .userInitiated)
    private let encodeQueue = DispatchQueue(label: "smartauto.carplay.encode", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    private let lock = NSLock()
    private var latest: CVPixelBuffer? // guarded by `lock`
    private var fresh = false // guarded by `lock`
    private var keyFrameRequested = true // guarded by `lock`
    private var queued = 0 // guarded by `lock`

    // Decode queue only.
    private var parameters = VideoParameterSets(codec: .h264)
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var waitingForKeyFrame = true
    private var decodeFailures = 0

    // Encode queue only.
    private var frameIndex = 0
    private var lastKeyFrame = 0
    private var encodeFailures = 0

    init?(width: Int, height: Int, log: @escaping (String) -> Void) {
        guard let encoder = SoftwareVideoEncoder(width: width, height: height, bitRate: Self.bitRate, frameRate: Self.frameRate),
              let context = encoder.makeContext() else { return nil }
        self.encoder = encoder
        self.context = context
        self.log = log
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        log("Transcoder ready: CarPlay H.264 → Baseline \(width)x\(height) \(Self.frameRate) fps \(Self.bitRate / 1000) kbps.")
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: encodeQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(1000 / Self.frameRate), leeway: .milliseconds(3))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        decodeQueue.async { [weak self] in self?.invalidateDecoder() }
    }

    /// The dash's video area (16-aligned) differs from the size being encoded: encode at that
    /// size from now on, CarPlay's picture fitted into it. A dash fed another size smears the
    /// picture into stripes, since it decodes at its own width.
    func resize(width: Int, height: Int) {
        encodeQueue.async { [weak self] in
            guard let self, width != self.context.width || height != self.context.height else { return }
            guard let encoder = SoftwareVideoEncoder(width: width, height: height, bitRate: Self.bitRate, frameRate: Self.frameRate),
                  let context = encoder.makeContext() else {
                self.log("Could not encode at the dash's \(width)x\(height); keeping \(self.context.width)x\(self.context.height).")
                return
            }
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            self.log("Dash picture is \(width)x\(height): encoding at that size (was \(self.context.width)x\(self.context.height)).")
            self.encoder = encoder
            self.context = context
            self.lock.lock()
            // Redraw the last CarPlay picture into the new size and start with a key frame.
            self.fresh = self.latest != nil
            self.keyFrameRequested = true
            self.lock.unlock()
        }
    }

    func requestKeyFrame() {
        lock.lock(); keyFrameRequested = true; lock.unlock()
    }

    /// Any queue. Over six access units behind, waits for the next CarPlay key frame instead.
    func append(_ accessUnit: Data, keyframe: Bool) {
        lock.lock()
        if queued >= 6, !keyframe {
            lock.unlock()
            decodeQueue.async { [weak self] in
                guard let self, !self.waitingForKeyFrame else { return }
                self.waitingForKeyFrame = true
                self.onNeedKeyFrame?("transcoder backlog")
            }
            return
        }
        queued += 1
        lock.unlock()
        decodeQueue.async { [weak self] in
            guard let self else { return }
            self.decode(accessUnit, keyframe: keyframe)
            self.lock.lock(); self.queued -= 1; self.lock.unlock()
        }
    }

    // MARK: Decode

    private func decode(_ accessUnit: Data, keyframe: Bool) {
        guard let units = try? AnnexB.units(in: accessUnit) else { return }
        var picture: [Data] = []
        var changed = false
        for unit in units {
            if VideoCodec.h264.parameterSet(unit) != nil { changed = parameters.absorb(unit) || changed }
            else { picture.append(unit) }
        }
        if changed || format == nil { rebuildFormat() }
        if waitingForKeyFrame {
            guard keyframe else { return }
            waitingForKeyFrame = false
        }
        guard !picture.isEmpty, let format else { return }
        if session == nil, !makeSession(format) { return }
        guard let session, let sample = Self.sample(picture, format: format) else { return }
        var flags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: &flags) {
            [weak self] status, _, image, _, _ in
            guard let self else { return }
            if status == noErr, let image {
                self.lock.lock(); self.latest = image; self.fresh = true; self.lock.unlock()
            }
        }
        if status != noErr { decodeFailed(status) } else { decodeFailures = 0 }
    }

    private func decodeFailed(_ status: OSStatus) {
        decodeFailures += 1
        if decodeFailures == 1 || decodeFailures % 50 == 0 {
            log("CarPlay decode failed (\(status), \(decodeFailures) in a row); rebuilding the decoder.")
        }
        invalidateDecoder()
        waitingForKeyFrame = true
        onNeedKeyFrame?("decoder rebuilt")
    }

    private func rebuildFormat() {
        guard let sps = parameters.sps, let pps = parameters.pps else { return }
        invalidateDecoder()
        var created: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes in
                let pointers = [spsBytes.bindMemory(to: UInt8.self).baseAddress!, ppsBytes.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &created)
            }
        }
        guard status == noErr, let created else {
            log("CarPlay SPS/PPS rejected (\(status)).")
            return
        }
        format = created
        let size = CMVideoFormatDescriptionGetDimensions(created)
        log("CarPlay stream \(size.width)x\(size.height) (profile \(sps.count > 1 ? sps.byte(1) : 0)).")
    }

    private func makeSession(_ format: CMVideoFormatDescription) -> Bool {
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
            decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &created)
        guard status == noErr, let created else {
            decodeFailed(status)
            return false
        }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = created
        return true
    }

    private func invalidateDecoder() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
    }

    private static func sample(_ units: [Data], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        guard let payload = try? AnnexB.lengthPrefixed(units) else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                blockLength: payload.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: payload.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = payload.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: payload.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        var size = payload.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                sampleSizeArray: &size, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    // MARK: Encode

    private func tick() {
        lock.lock()
        let image = fresh ? latest : nil
        fresh = false
        var keyFrame = keyFrameRequested
        keyFrameRequested = false
        let hasPicture = latest != nil
        lock.unlock()
        guard hasPicture else { return }
        if let image { draw(image) }
        if frameIndex - lastKeyFrame >= Self.frameRate * Self.keyFrameEverySeconds { keyFrame = true }
        guard let accessUnit = encoder.encode(context, keyFrame: keyFrame) else {
            encodeFailures += 1
            if encodeFailures == 1 || encodeFailures % 100 == 0 { log("Encoding failed (\(encodeFailures) so far).") }
            requestKeyFrame()
            return
        }
        if keyFrame { lastKeyFrame = frameIndex }
        frameIndex += 1
        onAccessUnit?(accessUnit)
    }

    /// CarPlay's picture fitted into the dash picture (same size when CarPlay was asked for it).
    private func draw(_ buffer: CVPixelBuffer) {
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image else { return }
        let width = CGFloat(context.width), height = CGFloat(context.height)
        let scale = min(width / CGFloat(image.width), height / CGFloat(image.height))
        let fitted = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        if fitted.width < width || fitted.height < height {
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: (width - fitted.width) / 2, y: (height - fitted.height) / 2,
                                       width: fitted.width, height: fitted.height))
    }
}
