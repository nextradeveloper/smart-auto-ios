import Foundation

/// The bikes ZONTES Thailand sells, as the handlebar-button installer sees them: which dash each
/// has, and whether zt_keyd has been built and tested for it. Names match the Thai line-up
/// (ThaiMotorCatalog), so the rider's chosen colour can pick the model.
struct DashModel: Identifiable, Hashable {
    /// The Thai line-up's model name.
    let id: String
    let detail: String
    /// A model can enter the compatibility check without being a tested installation.
    /// Only the sender's live verdict permits proceeding to backup on either path.
    enum Setup: Hashable { case tested, trial, reportOnly }
    let setup: Setup
    var canCheck: Bool { setup != .reportOnly }

    /// Local CarPlay bindings are independent of the dashboard software installer.
    var is368GV1: Bool { id == "368G" }
    var canPairButtons: Bool { (is368GV1 || setup != .tested) && HandlebarPad(model: self) != nil }

    static let g368ETC = DashModel(id: "368G ETC (2026)", detail: String(localized: "จอ V2 · จอย OK 5 ทิศทาง"), setup: .reportOnly)

    static let all: [DashModel] = [
        DashModel(id: "368G", detail: String(localized: "จอ V1 · ปุ่ม MOD / SET"), setup: .tested),
        g368ETC,
        DashModel(id: "368E ETC", detail: "", setup: .reportOnly),
        DashModel(id: "368K", detail: "", setup: .reportOnly),
        DashModel(id: "368D", detail: String(localized: "ทดสอบความเข้ากันได้กับจอ · เบต้า"), setup: .trial),
        DashModel(id: "703F", detail: "", setup: .reportOnly),
        DashModel(id: "350E", detail: "", setup: .reportOnly),
        DashModel(id: "350D", detail: "", setup: .reportOnly),
        DashModel(id: "150X", detail: "", setup: .reportOnly),
    ]

    /// The model whose colour the rider picked, by the Thai line-up the colour belongs to.
    static func model(of style: MotorStyle?, in catalog: [MotorCategory]) -> DashModel? {
        guard let style,
              let category = catalog.first(where: { $0.styles.contains { $0.itemCode == style.itemCode } })
        else { return nil }
        return all.first { $0.id == category.name }
    }
}

/// The checksum identifies the Launcher file, including any theme. It never grants install access.
struct DashVariant: Equatable {
    static let checksumCommand = "md5sum /usr/bin/Launcher"
    let model: DashModel
    let checksum: String

    init?(model: DashModel, checksum: String) {
        guard checksum.utf8.count == 32, checksum.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        self.model = model
        self.checksum = checksum.lowercased()
    }

    init?(model: DashModel, output: String) {
        for line in output.split(whereSeparator: { $0.isNewline }) {
            let words = line.split(whereSeparator: { $0.isWhitespace })
            if words.count == 2, words[1] == "/usr/bin/Launcher",
               let variant = Self(model: model, checksum: String(words[0])) {
                self = variant
                return
            }
        }
        return nil
    }

    var reportKey: String { "\(model.reportKey)-fw-\(checksum)" }
}

/// The last definitive result for a particular sender build. A new install always checks again.
enum DashCompatibility: String, Codable {
    case compatible, unsupported

    init?(verdict: String) {
        switch verdict {
        case "OK check": self = .compatible
        case "FAIL unsupported": self = .unsupported
        default: return nil
        }
    }
}
