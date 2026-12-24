import CryptoKit
import Foundation

/// The blind-spot warning is sold for one dash at a time. The Edge Function "shop" in our Supabase takes the order,
/// has the slip of the bank transfer checked and gives a licence signed for that dash; zt_blind looks at the
/// licence itself. The program is not in this app: it comes with the licence.
enum BlindSpotShop {
    struct Offer: Decodable, Equatable {
        let title: String
        let price: Double
        let open: Bool
        let licensed: Bool
        /// The preview film's place in the public bucket shop-media, with its version.
        var film: String?
    }

    struct Order: Decodable, Equatable {
        let order: String
        let code: String
        let amount: Double
        let status: String
        let name: String
        let bank: String
        let account: String

        var isInReview: Bool { status == "review" }
    }

    /// What goes to the dash.
    struct Goods: Equatable {
        let licence: Data
        let program: Data
    }

    /// The shop's own word for why not.
    struct Refusal: Error, Equatable {
        let code: String
    }

    private struct Answer: Decodable {
        var error: String?
        var status: String?
        var licensed: Bool?
        var licence: String?
        var url: String?
    }

    // MARK: The dash

    /// The dash's name in its licence, from the number burnt into its flash memory: as licence.zig makes it.
    static func dashName(cid: String) -> String? {
        let cid = cid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cid.utf8.count == 32, cid.allSatisfy({ "0123456789abcdef".contains($0) }), Set(cid).count > 1 else { return nil }
        return SHA256.hash(data: Data("ZT dash\n\(cid)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func dashName(with shell: ClusterShell) throws -> String {
        guard let name = dashName(cid: try shell.sh("cat /sys/block/mmcblk0/device/cid")) else {
            throw SetupError(String(localized: "จอนี้ยังใช้เตือนมุมอับไม่ได้"))
        }
        return name
    }

    /// The dash that this phone put the warning on last.
    static var lastDash: String? {
        get { UserDefaults.standard.string(forKey: "blindSpotDash") }
        set { UserDefaults.standard.set(newValue, forKey: "blindSpotDash") }
    }

    // MARK: The shop

    static func offer(for dash: String?) async throws -> Offer {
        try JSONDecoder().decode(Offer.self, from: try await ask("offer", dash: dash))
    }

    /// The order that waits for this dash's money; nil when it has its licence.
    static func order(for dash: String) async throws -> Order? {
        let answer = try await ask("order", dash: dash)
        if try JSONDecoder().decode(Answer.self, from: answer).licensed == true { return nil }
        return try JSONDecoder().decode(Order.self, from: answer)
    }

    /// Returns when the slip was right and the licence is there.
    static func pay(_ order: Order, slip: Data) async throws {
        let boundary = "slip-\(UUID().uuidString)"
        var request = Self.request
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let answer = try await send(request, body: form(order: order.order, slip: slip, boundary: boundary))
        guard try JSONDecoder().decode(Answer.self, from: answer).status == "paid" else { throw URLError(.badServerResponse) }
    }

    static func form(order: String, slip: Data, boundary: String) -> Data {
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"order\"\r\n\r\n\(order)\r\n".utf8)
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"slip\"; filename=\"slip\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        return body + slip + Data("\r\n--\(boundary)--\r\n".utf8)
    }

    /// The licence and the program: from the shop, or as they were fetched last when it cannot be reached.
    static func goods(for dash: String) async throws -> Goods {
        do {
            let answer = try JSONDecoder().decode(Answer.self, from: try await ask("licence", dash: dash))
            guard let licence = answer.licence, let url = answer.url.flatMap(URL.init(string:)) else { throw URLError(.badServerResponse) }
            var request = URLRequest(url: url, timeoutInterval: 180)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let program = try await send(request, body: nil)
            guard program.starts(with: [0x7F, 0x45, 0x4C, 0x46]) else { throw URLError(.badServerResponse) }   // ELF
            let goods = Goods(licence: Data(licence.utf8), program: program)
            keep(goods, for: dash)
            return goods
        } catch let refusal as Refusal where refusal.code == "NO_LICENCE" {
            forget(dash)
            throw refusal
        } catch {
            if let kept = kept(for: dash) { return kept }
            throw error is Refusal || error is DecodingError ? SetupError(message(for: "TRY_LATER")) : error
        }
    }

    /// True only when the shop itself says that this dash has none.
    static func isTakenBack(for dash: String) async -> Bool {
        (try? await offer(for: dash))?.licensed == false
    }

    /// The preview film as a file on the phone, fetched once for each version.
    static func film(_ place: String) async throws -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("BlindSpotFilm", isDirectory: true)
        let file = folder.appendingPathComponent(filmFileName(place))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard let url = URL(string: "storage/v1/object/public/shop-media/\(place)", relativeTo: SupabaseProject.url)?.absoluteURL else { throw URLError(.badURL) }
        let data = try await send(URLRequest(url: url, timeoutInterval: 120), body: nil)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    static func filmFileName(_ place: String) -> String {
        String(place.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }) + ".mp4"
    }

    private static var request: URLRequest {
        SupabaseProject.request("functions/v1/shop", method: "POST")
    }

    private static func ask(_ action: String, dash: String?) async throws -> Data {
        var request = Self.request
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let words = ["action": action, "product": "blindspot", "dash": dash ?? "", "model": DashModel.saved?.id ?? ""]
        return try await send(request, body: try JSONSerialization.data(withJSONObject: words))
    }

    /// Over mobile data when the phone is on the bike's Wi-Fi, which has no internet.
    private static func send(_ request: URLRequest, body: Data?) async throws -> Data {
        let status: Int
        let answer: Data
        if await DashReports.hasInternet() {
            var request = request
            request.httpBody = body
            let (data, response) = try await URLSession.shared.data(for: request)
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            answer = data
        } else {
            (status, answer) = try await MobileData.send(request, body: body ?? Data())
        }
        if let code = refusal(in: answer) { throw Refusal(code: code) }
        guard (200 ... 299).contains(status) else { throw Refusal(code: "TRY_LATER") }
        return answer
    }

    static func refusal(in answer: Data) -> String? {
        answer.first == UInt8(ascii: "{") ? (try? JSONDecoder().decode(Answer.self, from: answer))?.error : nil
    }

    // MARK: Kept on the phone

    /// Not in Documents: nothing for the rider to see. In the phone's backup, so a new phone has it too.
    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("BlindSpot", isDirectory: true)
    }

    static func keep(_ goods: Goods, for dash: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? goods.program.write(to: folder.appendingPathComponent("zt_blind"), options: .atomic)
        try? goods.licence.write(to: folder.appendingPathComponent("\(dash).lic"), options: .atomic)
    }

    static func kept(for dash: String) -> Goods? {
        guard let licence = try? Data(contentsOf: folder.appendingPathComponent("\(dash).lic")),
              let program = try? Data(contentsOf: folder.appendingPathComponent("zt_blind")) else { return nil }
        return Goods(licence: licence, program: program)
    }

    static func forget(_ dash: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(dash).lic"))
    }

    // MARK: Words

    static func message(for code: String) -> String {
        switch code {
        case "DUPLICATE_SLIP": String(localized: "สลิปนี้ใช้ไปแล้ว")
        case "RECEIVER_NAME_MISMATCH", "RECEIVER_BANK_MISMATCH", "RECEIVER_ACCOUNT_MISMATCH": String(localized: "บัญชีปลายทางในสลิปไม่ตรง")
        case "AMOUNT_MISMATCH": String(localized: "ยอดในสลิปไม่ตรง")
        case "SLIP_TOO_OLD", "SLIP_EXPIRED": String(localized: "สลิปนี้โอนก่อนสั่งซื้อ")
        case "QR_NOT_FOUND", "SLIP_DATA_INCOMPLETE", "NOT_A_PICTURE", "TOO_LARGE": String(localized: "อ่านสลิปนี้ไม่ได้ ใช้รูปจากแอปธนาคาร ไม่ต้องครอป")
        case "TOO_MANY": String(localized: "ลองหลายครั้งเกินไป พรุ่งนี้ลองใหม่")
        case "CLOSED": String(localized: "ยังไม่เปิดขาย")
        case "EXPIRED", "CANCELLED", "NO_ORDER": String(localized: "คำสั่งซื้อนี้ปิดแล้ว เปิดหน้านี้ใหม่")
        case "WAIT": String(localized: "กำลังตรวจอยู่ รอสักครู่แล้วลองอีกครั้ง")
        default: String(localized: "ระบบตรวจสลิปไม่ตอบ เก็บสลิปไว้ แล้วลองใหม่")
        }
    }

    /// The bank codes of the Bank of Thailand that the slip service knows.
    static func bankName(_ code: String) -> String {
        switch code {
        case "002": String(localized: "ธนาคารกรุงเทพ")
        case "004": String(localized: "ธนาคารกสิกรไทย")
        case "006": String(localized: "ธนาคารกรุงไทย")
        case "011": String(localized: "ธนาคารทหารไทยธนชาต")
        case "014": String(localized: "ธนาคารไทยพาณิชย์")
        case "022": String(localized: "ธนาคารซีไอเอ็มบีไทย")
        case "024": String(localized: "ธนาคารยูโอบี")
        case "025": String(localized: "ธนาคารกรุงศรีอยุธยา")
        case "030": String(localized: "ธนาคารออมสิน")
        case "034": String(localized: "ธ.ก.ส.")
        case "067": String(localized: "ธนาคารทิสโก้")
        case "069": String(localized: "ธนาคารเกียรตินาคินภัทร")
        default: code
        }
    }

    static func baht(_ amount: Double) -> String {
        amount.formatted(.currency(code: "THB").precision(.fractionLength(2)))
    }
}
