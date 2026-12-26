import SwiftUI

/// The row in the dash tab's tools that keeps the dash's system files (zt_keyd, the camera set, the
/// on-dash CarPlay) fresh from Supabase, so the rider rarely needs a new app. It checks quietly when
/// the page opens and, on a tap, downloads whatever the bucket has that is newer and this app can use.
/// Tapping only refreshes the files the app carries; the rider still installs them to the dash from the
/// usual pages (ปุ่มแฮนด์ / กล้อง / CarPlay).
@MainActor
final class DashFileSyncUpdater: ObservableObject {
    enum Phase: Equatable {
        case checking
        case upToDate
        case available(Int)
        case updating
        case done(Int)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .checking

    /// A quiet look when the page opens: fetch the manifest (cached after the first time) and see whether
    /// anything newer is waiting. No files are downloaded here.
    func check() async {
        guard let manifest = await DashFileSync.manifest() else {
            phase = .upToDate   // offline or nothing to verify: say nothing is waiting
            return
        }
        let count = DashFileSync.updates(in: manifest).count
        phase = count > 0 ? .available(count) : .upToDate
    }

    /// The rider tapped: download and verify everything newer into the app's cache.
    func update() async {
        phase = .updating
        let done = await DashFileSync.refresh()
        phase = .done(done.count)
    }
}

struct DashFileSyncRow: View {
    @StateObject private var updater = DashFileSyncUpdater()

    var body: some View {
        Button {
            Task { await updater.update() }
        } label: {
            AppLinkRow(title: String(localized: "อัปเดตไฟล์จอ"), symbol: "arrow.down.circle", value: value)
        }
        .disabled(isBusy)
        .task { await updater.check() }
    }

    private var value: String {
        switch updater.phase {
        case .checking: return ""
        case .upToDate: return String(localized: "ล่าสุดแล้ว")
        case .available: return String(localized: "มีรุ่นใหม่")
        case .updating: return String(localized: "กำลังอัปเดต…")
        case let .done(count): return count > 0 ? String(localized: "อัปเดตแล้ว") : String(localized: "ล่าสุดแล้ว")
        case .failed: return String(localized: "ลองอีกครั้ง")
        }
    }

    private var isBusy: Bool {
        switch updater.phase {
        case .checking, .updating: return true
        default: return false
        }
    }
}
