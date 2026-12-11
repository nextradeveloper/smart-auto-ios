import Foundation

/// The bikes ZONTES Thailand sells, as the handlebar-button installer sees them: which dash each
/// has, and whether zt_keyd has been built and tested for it. Names match the Thai line-up
/// (ThaiMotorCatalog), so the rider's chosen colour can pick the model.
struct DashModel: Identifiable, Hashable {
    /// The Thai line-up's model name.
    let id: String
    let detail: String
    /// zt_keyd reads this dash: tested on its stock dashboard program. It still checks the
    /// program's code before reading anything, so a dash that differs is left alone.
    let supported: Bool

    static let all: [DashModel] = [
        DashModel(id: "368G", detail: String(localized: "จอ V1 · ปุ่ม MOD / SET"), supported: true),
        DashModel(id: "368G ETC (2026)", detail: String(localized: "รุ่นปี 2026"), supported: false),
        DashModel(id: "368E ETC", detail: "", supported: false),
        DashModel(id: "368K", detail: "", supported: false),
        DashModel(id: "368D", detail: "", supported: false),
        DashModel(id: "703F", detail: "", supported: false),
        DashModel(id: "350E", detail: "", supported: false),
        DashModel(id: "350D", detail: "", supported: false),
        DashModel(id: "150X", detail: "", supported: false),
    ]

    private static let savedKey = "dashModel"

    /// The model the rider said they ride, in the first-run set-up or the installer.
    static var saved: DashModel? {
        get { UserDefaults.standard.string(forKey: savedKey).flatMap { id in all.first { $0.id == id } } }
        set { UserDefaults.standard.set(newValue?.id, forKey: savedKey) }
    }

    /// The model whose colour the rider picked, by the Thai line-up the colour belongs to.
    static func model(of style: MotorStyle?, in catalog: [MotorCategory]) -> DashModel? {
        guard let style,
              let category = catalog.first(where: { $0.styles.contains { $0.itemCode == style.itemCode } })
        else { return nil }
        return all.first { $0.id == category.name }
    }
}
