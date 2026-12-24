import XCTest
@testable import SmartAuto

final class BlindSpotShopTests: XCTestCase {
    /// The same name as licence.zig on the dash and the shop's tools/sign.mjs make of the same number.
    func testDashName() {
        let name = "43f8a3d0163428ac6f812e7ddf09040d381eea88340a5ef9de962e3c8f47313d"
        XCTAssertEqual(BlindSpotShop.dashName(cid: "1501004a4e4a3452110123456789ab00\n"), name)
        XCTAssertNotEqual(BlindSpotShop.dashName(cid: "1501004a4e4a3452110123456789ab01"), name)
        for wrong in ["", "1501004a", "1501004A4E4A3452110123456789AB00", String(repeating: "0", count: 32), "cat: can't open"] {
            XCTAssertNil(BlindSpotShop.dashName(cid: wrong), wrong)
        }
    }

    func testReadsTheShopsAnswers() throws {
        let answer = Data(#"{"order":"5e0d","code":"AB23CD45","amount":299,"status":"waiting","expires":"2026-12-26T00:00:00Z","name":"นางสาว สมหญิง ใจดี","bank":"030","account":"020123456789"}"#.utf8)
        let order = try JSONDecoder().decode(BlindSpotShop.Order.self, from: answer)
        XCTAssertEqual(order.account, "020123456789")
        XCTAssertFalse(order.isInReview)
        XCTAssertNil(BlindSpotShop.refusal(in: answer))
        XCTAssertEqual(BlindSpotShop.refusal(in: Data(#"{"error":"DUPLICATE_SLIP"}"#.utf8)), "DUPLICATE_SLIP")
        XCTAssertNil(BlindSpotShop.refusal(in: Data([0x7F, 0x45, 0x4C, 0x46])))
    }

    func testReadsWhetherItIsOnSale() throws {
        let closed = try JSONDecoder().decode(BlindSpotShop.Offer.self, from: Data(#"{"title":"x","price":299,"open":false,"licensed":false,"film":"blindspot.mp4?v=1798156800"}"#.utf8))
        XCTAssertFalse(closed.open)
        XCTAssertEqual(closed.film.map(BlindSpotShop.filmFileName), "blindspot-mp4-v-1798156800.mp4")
        let open = try JSONDecoder().decode(BlindSpotShop.Offer.self, from: Data(#"{"title":"x","price":299.5,"open":true,"licensed":false,"film":null}"#.utf8))
        XCTAssertTrue(open.open)
        XCTAssertNil(open.film)
    }

    func testSlipForm() {
        let form = BlindSpotShop.form(order: "5e0d", slip: Data([0xFF, 0xD8, 0xFF, 0x00]), boundary: "b")
        var want = Data("--b\r\nContent-Disposition: form-data; name=\"order\"\r\n\r\n5e0d\r\n--b\r\nContent-Disposition: form-data; name=\"slip\"; filename=\"slip\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        want += Data([0xFF, 0xD8, 0xFF, 0x00]) + Data("\r\n--b--\r\n".utf8)
        XCTAssertEqual(form, want)
    }

    func testKeepsWhatWasBoughtForEachDash() {
        let dash = "test-\(UUID().uuidString)", goods = BlindSpotShop.Goods(licence: Data("a".utf8), program: Data("b".utf8))
        XCTAssertNil(BlindSpotShop.kept(for: dash))
        BlindSpotShop.keep(goods, for: dash)
        XCTAssertEqual(BlindSpotShop.kept(for: dash), goods)
        XCTAssertNil(BlindSpotShop.kept(for: dash + "x"))
        BlindSpotShop.forget(dash)
        XCTAssertNil(BlindSpotShop.kept(for: dash))
    }

    func testSlipPicture() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        XCTAssertEqual(BlindSpotShopView.picture(jpeg), jpeg)   // as the bank's app made it
        XCTAssertNil(BlindSpotShopView.picture(Data("no picture".utf8)))
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { $0.fill(CGRect(x: 0, y: 0, width: 9, height: 9)) }
        let png = try XCTUnwrap(drawn.pngData())
        XCTAssertEqual(BlindSpotShopView.picture(png), png)
    }

    /// The signed address of the program has a query, and the server may send its answer in chunks.
    func testMobileDataReadsWholeAnswers() throws {
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://x.example/a/b?token=c%2Bd")))
        let message = try XCTUnwrap(MobileData.message(for: request, body: Data()))
        XCTAssertTrue(String(decoding: message, as: UTF8.self).hasPrefix("GET /a/b?token=c%2Bd HTTP/1.1\r\n"))
        let head = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
        XCTAssertEqual(MobileData.parse(Data("\(head)4\r\nab\r\n\r\nA;x=1\r\n0123456789\r\n0\r\n\r\n".utf8))?.body, Data("ab\r\n0123456789".utf8))
        for cut in ["", "4\r\nab", "4\r\nabcd\r\n", "4\r\nabcd\r\n0"] { XCTAssertNil(MobileData.parse(Data((head + cut).utf8)), cut) }
        XCTAssertNil(MobileData.parse(Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nabcd".utf8)))
        XCTAssertEqual(MobileData.parse(Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabcd".utf8))?.body, Data("abcd".utf8))
    }

    func testEveryRefusalHasItsWords() {
        let lines = ["DUPLICATE_SLIP", "RECEIVER_NAME_MISMATCH", "AMOUNT_MISMATCH", "SLIP_TOO_OLD", "QR_NOT_FOUND", "TOO_MANY", "CLOSED", "EXPIRED", "WAIT", "TRY_LATER"]
            .map(BlindSpotShop.message(for:))
        XCTAssertEqual(Set(lines).count, lines.count)
    }
}
