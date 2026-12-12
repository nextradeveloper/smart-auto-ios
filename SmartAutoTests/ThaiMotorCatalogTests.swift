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

    func test368DUsesTheSharedCatalogForEveryFinishAndLayer() throws {
        let models = ThaiMotorCatalog.bundledCategories()
        let model = try XCTUnwrap(models.first { $0.name == "368D" })
        XCTAssertEqual(Set(model.styles.map(\.itemCode)).count, 7)
        XCTAssertEqual(model.styles.filter { $0.name.hasPrefix("ETC") }.count, 3)
        let roles = ["index", "small", "name", "top-view", "car-light", "cornering-lamp",
                     "pressure-front-alert", "pressure-rear-alert", "app-component"]
        for style in model.styles {
            let images = try XCTUnwrap(style.images)
            XCTAssertEqual(DashModel.model(of: style, in: models)?.id, "368D")
            XCTAssertEqual(images["index"], style.imageURL)
            XCTAssertEqual(images["small"], style.thumbnailURL)
            for role in roles {
                let url = try XCTUnwrap(images[role], "\(style.itemCode)/\(role)")
                XCTAssertEqual(url.scheme, "https")
                XCTAssertEqual(url.host, ThaiMotorCatalog.remoteURL.host)
                XCTAssertEqual(url.path, "/storage/v1/object/public/motor-images/368D/\(style.itemCode)/\(role).png")
            }
        }
    }
}
