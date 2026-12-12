import UIKit
import XCTest
@testable import SmartAuto

/// The Thai line-up list published to Supabase and carried in the app.
final class ThaiMotorCatalogTests: XCTestCase {
    func testReadsTheListAndResolvesPictures() throws {
        let json = """
        {"version":1,"updated":"2026-12-11",
         "imageBase":"https://example.supabase.co/storage/v1/object/public/motor-images/",
         "models":[
          {"id":"368G","name":"368G","series":"368G","styles":[
            {"itemCode":"7645476-000101","name":"Extra Black","nameTH":"ดำ","sourceIndexFile":"1721899090355-3133.png",
             "images":{"index":"368G/7645476-000101/index.png","small":"368G/7645476-000101/small.png",
                       "top-view":"368G/7645476-000101/top-view.png"}},
            {"itemCode":"broken","name":"No index","images":{"small":"x.png"}}]},
          {"id":"empty","name":"Empty","series":"X","styles":[]}]}
        """
        let categories = try ThaiMotorCatalog.categories(from: Data(json.utf8))
        XCTAssertEqual(categories.map(\.name), ["368G"])
        let style = try XCTUnwrap(categories.first?.styles.first)
        XCTAssertEqual(categories.first?.styles.count, 1)
        XCTAssertEqual(style.category, "368G")
        XCTAssertEqual(style.imageURL.absoluteString,
                       "https://example.supabase.co/storage/v1/object/public/motor-images/368G/7645476-000101/index.png")
        XCTAssertEqual(style.thumbnailURL?.lastPathComponent, "small.png")
        XCTAssertEqual(style.images?["top-view"]?.lastPathComponent, "top-view.png")
        XCTAssertEqual(style.artworkFile, "1721899090355-3133.png")
    }

    func testStylesSavedByEarlierVersionsStillLoad() throws {
        let saved = """
        {"itemCode":"7645476-000101","name":"368G Black","category":"368G",
         "imageURL":"https://www.sharpon.com/Tayoimg/GX/Box/MotorPic/1721899090355-3133.png"}
        """
        let style = try JSONDecoder().decode(MotorStyle.self, from: Data(saved.utf8))
        XCTAssertNil(style.images)
        XCTAssertEqual(style.artworkFile, "1721899090355-3133.png")
    }

    func testAppCarriesTheList() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: ThaiMotorCatalog.bundledName, withExtension: "json"))
        let categories = try ThaiMotorCatalog.categories(from: Data(contentsOf: url))
        XCTAssertFalse(categories.isEmpty)
        for style in categories.flatMap(\.styles) {
            XCTAssertEqual(style.imageURL.host, "hhoccgagqcqzxxajncqw.supabase.co", style.itemCode)
            XCTAssertNotNil(style.sourceFile, style.itemCode)
        }
    }

    func test368DHasLocalArtworkAndMatchingOverlaysForEveryFinish() throws {
        let models = ThaiMotorCatalog.bundledCategories()
        let model = try XCTUnwrap(models.first { $0.name == "368D" })
        XCTAssertEqual(model.styles.count, 7)
        XCTAssertEqual(Set(model.styles.map(\.imageURL)).count, 7)
        XCTAssertEqual(model.styles.filter { $0.name.hasPrefix("ETC") }.count, 3)
        for style in model.styles {
            XCTAssertEqual(DashModel.model(of: style, in: models)?.id, "368D")
            func size(_ key: String) throws -> CGSize {
                let url = try XCTUnwrap(style.images?[key], "\(style.itemCode)/\(key)")
                let file = try XCTUnwrap(ThaiMotorCatalog.localImage(for: url), url.absoluteString)
                XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, style.itemCode)
                let image = try VehicleArtworkStore.decode(Data(contentsOf: file), maxPixelSize: 900)
                return image.size
            }
            let main = try size("index")
            XCTAssertEqual(try size("car-light"), main)
            XCTAssertEqual(try size("cornering-lamp"), main)
            let top = try size("top-view")
            XCTAssertEqual(try size("pressure-front-alert"), top)
            XCTAssertEqual(try size("pressure-rear-alert"), top)
        }
    }

    func testOldOrPartialPublishedCatalogKeeps368DWithoutDuplicates() throws {
        let bundled = ThaiMotorCatalog.bundledCategories()
        let model = try XCTUnwrap(bundled.first { $0.name == "368D" })
        let old = bundled.filter { $0.name != model.name }
        XCTAssertEqual(ThaiMotorCatalog.includingOfflineStyles(in: old), bundled)
        let first = try XCTUnwrap(model.styles.first)
        let partial = [MotorCategory(name: model.name, styles: [first])]
        let merged = ThaiMotorCatalog.includingOfflineStyles(in: partial)
        XCTAssertEqual(merged, [model])
        XCTAssertEqual(ThaiMotorCatalog.includingOfflineStyles(in: merged), merged)
        XCTAssertNil(ThaiMotorCatalog.localImage(for: URL(string: "https://example.org/368D/\(first.id)/index.png")!))
    }
}
