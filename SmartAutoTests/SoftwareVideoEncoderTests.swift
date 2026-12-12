import CoreGraphics
import XCTest
@testable import SmartAuto

/// The software encoder must produce what the 368G plays: Baseline level 3.1 with MediaCodec's
/// NAL headers, SPS and PPS in front of every key frame.
final class SoftwareVideoEncoderTests: XCTestCase {
    func testKeyFrameIsBaseline31WithParameterSets() throws {
        let encoder = try XCTUnwrap(SoftwareVideoEncoder(width: 1280, height: 528, bitRate: 1_500_000, frameRate: 10))
        let context = try XCTUnwrap(encoder.makeContext())
        context.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 100, y: 100, width: 400, height: 200))

        let key = try XCTUnwrap(encoder.encode(context, keyFrame: true))
        XCTAssertEqual(H264NAL.headers(inAnnexB: key), [0x67, 0x68, 0x65])
        let sps = try XCTUnwrap(H264NAL.units(inAnnexB: key).first)
        XCTAssertEqual(Array(sps.prefix(4)), [0x67, 66, 0x00, 31]) // Baseline, no constraints, level 3.1

        context.fill(CGRect(x: 600, y: 100, width: 100, height: 100))
        let next = try XCTUnwrap(encoder.encode(context, keyFrame: false))
        XCTAssertEqual(H264NAL.headers(inAnnexB: next).map { $0 & 0x1F }, [1])
        XCTAssertLessThan(next.count, key.count)
    }

    func testTranscoderKeepsInitialKeyFrameRequestWhileWaitingForVideo() async throws {
        let encoder = try XCTUnwrap(SoftwareVideoEncoder(width: 800, height: 368, bitRate: 1_500_000, frameRate: 20))
        let context = try XCTUnwrap(encoder.makeContext())
        context.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 368))
        let input = try XCTUnwrap(encoder.encode(context, keyFrame: true))

        let transcoder = try XCTUnwrap(CarPlayTranscoder(width: 800, height: 368) { message in
            if message.hasPrefix("Encoding failed") { XCTFail(message) }
        })
        let firstFrame = expectation(description: "First picture starts with an IDR")
        var sawPicture = false
        transcoder.onAccessUnit = { output in
            guard !sawPicture else { return }
            sawPicture = true
            XCTAssertEqual(H264NAL.headers(inAnnexB: output), [0x67, 0x68, 0x65])
            firstFrame.fulfill()
        }
        transcoder.start()
        defer { transcoder.stop() }
        try await Task.sleep(nanoseconds: 250_000_000)
        transcoder.append(input, keyframe: true)
        await fulfillment(of: [firstFrame], timeout: 3)
    }

    func testDashReconnectWaitsForNewCarPlayKeyFrame() throws {
        let encoder = try XCTUnwrap(SoftwareVideoEncoder(width: 800, height: 368, bitRate: 1_500_000, frameRate: 20))
        let context = try XCTUnwrap(encoder.makeContext())
        let old = try XCTUnwrap(encoder.encode(context, keyFrame: true))
        let delta = try XCTUnwrap(encoder.encode(context, keyFrame: false))
        context.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 368))
        let fresh = try XCTUnwrap(encoder.encode(context, keyFrame: true))

        let transcoder = try XCTUnwrap(CarPlayTranscoder(width: 800, height: 368) { _ in })
        let keyFrame = DispatchSemaphore(value: 0)
        transcoder.onAccessUnit = { output in
            if H264NAL.headers(inAnnexB: output).contains(0x65) { keyFrame.signal() }
        }
        transcoder.start()
        defer { transcoder.stop() }
        transcoder.append(old, keyframe: true)
        XCTAssertEqual(keyFrame.wait(timeout: .now() + 3), .success)

        transcoder.setDashConnected(false)
        transcoder.append(old, keyframe: true) // still arriving as the bike powers down
        transcoder.setDashConnected(true)
        transcoder.append(delta, keyframe: false)
        transcoder.requestKeyFrame() // the dash asks for an IDR before the phone replies
        XCTAssertEqual(keyFrame.wait(timeout: .now() + 0.3), .timedOut)

        transcoder.append(fresh, keyframe: true)
        XCTAssertEqual(keyFrame.wait(timeout: .now() + 3), .success)
    }

    /// A 150X's 800x368 area made CarPlay 1280x588, which minih264e refused: the dash is encoded
    /// at its own area instead.
    func testCarPlaySizesEncodeTheDashAreaInMultiplesOf16() throws {
        let small = CarPlayPictureSize.plan(dashArea: [800, 368], fallbackWidth: 1280, fallbackHeight: 528)
        XCTAssertEqual(small.carPlay.width, 1280)
        XCTAssertEqual(small.carPlay.height, 588)
        XCTAssertEqual(small.dash.width, 800)
        XCTAssertEqual(small.dash.height, 368)
        XCTAssertNotNil(SoftwareVideoEncoder(width: small.dash.width, height: small.dash.height, bitRate: 1_000_000, frameRate: 20))

        let wide = CarPlayPictureSize.plan(dashArea: [1280, 528], fallbackWidth: 1280, fallbackHeight: 528)
        XCTAssertEqual([wide.carPlay.width, wide.carPlay.height, wide.dash.width, wide.dash.height], [1280, 528, 1280, 528])

        let odd = CarPlayPictureSize.plan(dashArea: [810, 370], fallbackWidth: 1280, fallbackHeight: 528)
        XCTAssertEqual([odd.dash.width, odd.dash.height], [800, 368])

        let none = CarPlayPictureSize.plan(dashArea: nil, fallbackWidth: 1280, fallbackHeight: 528)
        XCTAssertEqual([none.carPlay.width, none.carPlay.height, none.dash.width, none.dash.height], [1280, 528, 1280, 528])
    }

    func testUnitsSplitsThreeAndFourByteStartCodes() {
        let stream = Data([0, 0, 0, 1, 0x67, 0xAA, 0, 0, 1, 0x68, 0xBB, 0, 0, 0, 1, 0x65, 0xCC, 0xDD])
        XCTAssertEqual(H264NAL.units(inAnnexB: stream), [Data([0x67, 0xAA]), Data([0x68, 0xBB]), Data([0x65, 0xCC, 0xDD])])
    }
}
