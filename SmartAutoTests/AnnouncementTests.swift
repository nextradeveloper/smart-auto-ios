import XCTest
@testable import SmartAuto

/// The announcement shown when the app opens (supabase/announcements.sql).
final class AnnouncementTests: XCTestCase {
    func testReadsARowAsSupabaseSendsIt() throws {
        let json = """
        [{"id":"a","title":"ข่าว","title_en":null,"body":"เนื้อหา","body_en":"Body","image":"update-1.jpg",
          "link":"https://example.com/a","min_build":170,"max_build":null}]
        """
        let row = try XCTUnwrap(JSONDecoder().decode([Announcement].self, from: Data(json.utf8)).first)
        XCTAssertEqual(row.minBuild, 170)
        XCTAssertNil(row.maxBuild)
        XCTAssertEqual(row.linkURL?.host, "example.com")
        XCTAssertEqual(row.imageURL?.path, "/storage/v1/object/public/announcements/update-1.jpg")
    }

    func testShowsTheFirstForThisBuildNotSeenYet() {
        let old = Announcement(id: "old", title: "x", maxBuild: 173)
        let new = Announcement(id: "new", title: "x", minBuild: 174)
        let all = Announcement(id: "all", title: "x")
        let rows = [old, new, all]
        XCTAssertEqual(Announcement.next(of: rows, build: 173, seen: [])?.id, "old")
        XCTAssertEqual(Announcement.next(of: rows, build: 174, seen: [])?.id, "new")
        XCTAssertEqual(Announcement.next(of: rows, build: 174, seen: ["new"])?.id, "all")
        XCTAssertNil(Announcement.next(of: rows, build: 174, seen: ["new", "all"]))
    }

    func testOtherLanguagesGetEnglishThenThai() {
        XCTAssertEqual(Announcement.text("ไทย", "English", language: "th"), "ไทย")
        XCTAssertEqual(Announcement.text("ไทย", "English", language: "lo"), "English")
        XCTAssertEqual(Announcement.text("ไทย", " ", language: "zh-Hans"), "ไทย")
        XCTAssertNil(Announcement.text(nil, nil, language: "en"))
    }

    func testOnlyHttpsLinksOpen() {
        for link in ["http://example.com", "tel:123", "https://", ""] {
            XCTAssertNil(Announcement(id: "a", title: "x", link: link).linkURL, link)
        }
        XCTAssertNil(Announcement(id: "a", title: "x", image: "../other/x.jpg").imageURL)
    }
}
