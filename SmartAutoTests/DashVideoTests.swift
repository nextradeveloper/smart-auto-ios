import CoreGraphics
import XCTest
@testable import SmartAuto

/// YouTube links and video fitting on the dash.
final class DashVideoTests: XCTestCase {
    func testManualMapChoiceReachesTheDashFrameAndCanBeCleared() {
        let store = DashSceneStore()
        XCTAssertFalse(store.scene().showsMapOverVideo)
        store.set(showsMapOverVideo: true)
        XCTAssertTrue(store.scene().showsMapOverVideo)
        store.set(showsMapOverVideo: false)
        XCTAssertFalse(store.scene().showsMapOverVideo)
    }

    func testWideVideoFillsTheDashHeightCentred() {
        let rect = DashVideoLayout.fit(CGSize(width: 1280, height: 720), in: CGSize(width: 1280, height: 528))
        XCTAssertEqual(rect.height, 528)
        XCTAssertEqual(rect.width, 939)
        XCTAssertEqual(rect.minX, 171)
    }

    func testShortsStandUpright() {
        let rect = DashVideoLayout.fit(CGSize(width: 720, height: 1280), in: CGSize(width: 1280, height: 528))
        XCTAssertEqual(rect.height, 528)
        XCTAssertEqual(rect.width, 297)
    }

    func testVideoIDsFromYouTubeLinks() {
        let id = "dQw4w9WgXcQ"
        for link in ["https://m.youtube.com/watch?v=\(id)&pp=abc", "https://www.youtube.com/watch?v=\(id)",
                     "https://m.youtube.com/shorts/\(id)", "https://youtu.be/\(id)?si=x",
                     "https://m.youtube.com/live/\(id)"] {
            XCTAssertEqual(YouTubeLink.videoID(from: URL(string: link)!), id, link)
        }
        for link in ["https://m.youtube.com/", "https://m.youtube.com/results?search_query=zontes",
                     "https://m.youtube.com/watch?v=short", "https://example.com/watch?v=\(id)",
                     "https://m.youtube.com/@zontes"] {
            XCTAssertNil(YouTubeLink.videoID(from: URL(string: link)!), link)
        }
    }
}
