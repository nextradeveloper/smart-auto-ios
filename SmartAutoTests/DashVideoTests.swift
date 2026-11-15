import CoreGraphics
import XCTest
@testable import SmartAuto

/// YouTube on the dash: the video only while standing still, fitted to the dash, from any YouTube link.
final class DashVideoTests: XCTestCase {
    private func kmh(_ value: Double) -> Double { value / 3.6 }

    func testMapComesBackFromTenKilometresAnHour() {
        XCTAssertFalse(StandstillRule.moving(after: kmh(9), accuracy: 10, wasMoving: false))
        XCTAssertTrue(StandstillRule.moving(after: kmh(10), accuracy: 10, wasMoving: false))
        XCTAssertTrue(StandstillRule.moving(after: kmh(60), accuracy: 10, wasMoving: false))
    }

    func testSlowRollingKeepsTheMapUntilStopped() {
        XCTAssertTrue(StandstillRule.moving(after: kmh(5), accuracy: 10, wasMoving: true))
        XCTAssertFalse(StandstillRule.moving(after: kmh(2), accuracy: 10, wasMoving: true))
    }

    func testUnknownOrPoorFixesChangeNothing() {
        XCTAssertTrue(StandstillRule.moving(after: -1, accuracy: 10, wasMoving: true))
        XCTAssertTrue(StandstillRule.moving(after: 0, accuracy: 200, wasMoving: true))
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
