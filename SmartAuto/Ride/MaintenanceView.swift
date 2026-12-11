import SwiftUI

/// The next periodic service against the odometer the dash reports through zt_keyd, what the
/// manual asks for at it, the long-interval jobs, and the owner's record of past visits.
struct MaintenanceView: View {
    @EnvironmentObject private var model: ZontesAppModel
    @ObservedObject private var store = BikeDataStore.shared
    @ObservedObject private var log = MaintenanceLog.shared
    @StateObject private var live = BikeDataLive()
    @State private var installed = HandlebarKeys.isInstalled
    @State private var recording = false

    private var odometer: Double? { store.reading?.odometerKm }

    var body: some View {
        let status = log.status(odometer: odometer)
        ScrollView {
            VStack(spacing: 18) {
                ServiceHero(status: status, odometer: odometer, dashServiceKm: store.reading?.serviceKm)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    OdometerSource(store: store, now: context.date)
                }
                if odometer == nil || !installed || live.needsUpdate { requirementCard }
                if let warning = modelWarning { notice(warning, symbol: "exclamationmark.triangle.fill", tint: .orange) }
                Button {
                    recording = true
                } label: {
                    Label("บันทึกว่าเข้าเช็คระยะแล้ว", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                ServiceTasksPanel(number: status.number)
                IntervalsPanel(statuses: log.intervals(odometer: odometer), hasOdometer: odometer != nil)
                beforeRide
                DeliveryPanel(log: log)
                HistoryPanel(log: log)
                NavigationLink {
                    MaintenanceTableView()
                } label: {
                    HStack(spacing: 12) {
                        AppRowIcon(symbol: "tablecells")
                        Text("ตารางบำรุงรักษาทั้งหมด")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(16)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
                }
                footer
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle("เช็คระยะ")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $recording) {
            // Jobs due or due within 1,000 km are most likely done on this visit.
            RecordServiceSheet(log: log, suggested: status.number, odometer: odometer,
                               likely: Set(log.intervals(odometer: odometer).filter { $0.isDue || $0.isSoon }.map(\.interval.id)))
        }
        .onAppear {
            installed = HandlebarKeys.isInstalled
            live.watch(installed)
        }
        .onDisappear { live.watch(false) }
    }

    /// The schedule is the 368G's; other models may differ.
    private var modelWarning: String? {
        guard let category = model.vehicleStyle?.category, !category.isEmpty,
              !category.uppercased().hasPrefix("368") else { return nil }
        return String(localized: "ตารางนี้มาจากคู่มือ ZONTES 368G รายการของรุ่น \(category) อาจต่างไปบ้าง ตรวจกับคู่มือของรุ่นหรือศูนย์บริการ")
    }

    private var requirementCard: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AppRowIcon(symbol: "antenna.radiowaves.left.and.right")
                    Text(requirementTitle).font(.headline)
                }
                Text(requirementText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !installed || live.needsUpdate {
                    NavigationLink {
                        HandlebarKeysView()
                    } label: {
                        Text(installed ? "ไปอัปเดต" : "ติดตั้งตัวส่งข้อมูลบนจอ")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        }
    }

    private var requirementTitle: String {
        if !installed { return String(localized: "ต้องติดตั้งตัวส่งข้อมูลบนจอ") }
        if live.needsUpdate { return String(localized: "อัปเดตตัวส่งข้อมูลบนจอ") }
        return String(localized: "รอเลขไมล์จากจอรถ")
    }

    private var requirementText: String {
        if !installed {
            return String(localized: "การนับระยะถึงเช็คระยะใช้เลขไมล์จริงจากจอรถ ซึ่งอ่านผ่านตัวส่งขนาดเล็กตัวเดียวกับปุ่มแฮนด์ ติดตั้งครั้งเดียวในหน้าปุ่มแฮนด์ (ต่อ Wi-Fi รถและเปิดกุญแจไว้) อ่านอย่างเดียว ไม่แก้ไฟล์ของจอหรือธีม และถอนออกได้ ระหว่างนี้ยังดูรายการตามคู่มือและบันทึกการเข้าศูนย์ได้")
        }
        if live.needsUpdate {
            return String(localized: "ตัวส่งบนจอเป็นรุ่นเก่า อัปเดตครั้งเดียวในหน้าปุ่มแฮนด์เพื่อให้ส่งเลขไมล์และข้อมูลใหม่")
        }
        return String(localized: "ต่อ Wi-Fi ของรถและเปิดกุญแจ แอปจะอ่านเลขไมล์จากจอและจำค่าล่าสุดไว้ ครั้งต่อไปไม่ต้องต่อก็ดูได้")
    }

    private var beforeRide: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 10) {
                AppSectionTitle(title: String(localized: "ตรวจก่อนขับขี่ทุกครั้ง"))
                ForEach(MaintenanceSchedule.beforeRide) { item in
                    HStack(spacing: 10) {
                        ActionGlyph(action: .inspect)
                        Text(item.id == "engine-oil" ? String(localized: "ระดับน้ำมันเครื่อง") : item.title)
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func notice(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ที่มา: \(MaintenanceSchedule.source)")
            Text("เข้าเช็คระยะครั้งแรกที่ 1,000 กม. หรือ 3 เดือน ครั้งที่สองที่ 4,000 กม. หรือ 6 เดือน จากนั้นทุก 4,000 กม. หรือ 6 เดือน แล้วแต่อย่างใดถึงก่อน ถ้าใช้งานหนัก ฝุ่นมาก หรือขี่ในฝนบ่อย ควรเข้าเร็วกว่านี้")
            Text("ระบบส่งกำลังรับประกัน 1 ปี หรือ 6,000 กม. แล้วแต่อย่างใดถึงก่อน ตามเงื่อนไขในคู่มือ")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The next service

private struct ServiceHero: View {
    let status: ServiceStatus
    let odometer: Double?
    let dashServiceKm: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 18) {
                ServiceRing(progress: status.progress(odometer: odometer), tint: tint, number: status.number)
                VStack(alignment: .leading, spacing: 6) {
                    StateBadge(state: status.state, hasOdometer: odometer != nil, tint: tint)
                    Text(distanceText)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("เช็คระยะครั้งที่ \(status.number) ที่ \(status.dueKm.formatted()) กม. หรือ \(status.dueMonths) เดือน")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if status.dueDate != nil || dashServiceKm != nil {
                Divider().overlay(Color.white.opacity(0.08))
                VStack(alignment: .leading, spacing: 8) {
                    if let date = status.dueDate {
                        DetailLine(symbol: "calendar", text: dateText(date))
                    }
                    if let dashServiceKm {
                        DetailLine(symbol: "gauge.with.dots.needle.33percent",
                                   text: String(localized: "จอรถนับถอยหลังเช็คระยะ: อีก \(dashServiceKm.formatted()) กม."))
                    }
                }
            }
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius + 4, style: .continuous)
                .fill(LinearGradient(colors: [tint.opacity(0.22), AppTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius + 4, style: .continuous)
                .stroke(tint.opacity(0.35), lineWidth: 0.75)
        }
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        guard odometer != nil || status.dueDate != nil else { return .secondary }
        switch status.state {
        case .upcoming: return AppTheme.accent
        case .soon: return .orange
        case .due: return .red
        }
    }

    private var distanceText: String {
        guard let remaining = status.remainingKm else { return String(localized: "-- กม.") }
        if remaining > 0 { return String(localized: "อีก \(remaining.formatted()) กม.") }
        if remaining == 0 { return String(localized: "ถึงระยะแล้ว") }
        return String(localized: "เลยมา \((-remaining).formatted()) กม.")
    }

    private func dateText(_ date: Date) -> String {
        let day = date.formatted(date: .abbreviated, time: .omitted)
        guard let days = status.remainingDays else { return day }
        if days > 0 { return String(localized: "ครบกำหนดเวลา \(day) (อีก \(days) วัน)") }
        if days == 0 { return String(localized: "ครบกำหนดเวลาวันนี้") }
        return String(localized: "เลยกำหนดเวลา \(day) มา \(-days) วัน")
    }
}

private struct ServiceRing: View {
    let progress: Double
    let tint: Color
    let number: Int

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: 10)
            Circle()
                .trim(from: 0, to: max(progress, 0.001))
                .stroke(tint, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                Text("#\(number)")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .frame(width: 92, height: 92)
        .accessibilityHidden(true)
    }
}

private struct StateBadge: View {
    let state: ServiceStatus.State
    let hasOdometer: Bool
    let tint: Color

    var body: some View {
        Text(title)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.16), in: Capsule())
    }

    private var title: String {
        guard hasOdometer || state != .upcoming else { return String(localized: "ยังไม่มีเลขไมล์") }
        switch state {
        case .upcoming: return String(localized: "ปกติ")
        case .soon: return String(localized: "ใกล้ถึงกำหนด")
        case .due: return String(localized: "ถึงกำหนดแล้ว")
        }
    }
}

private struct DetailLine: View {
    let symbol: String
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
        .font(.footnote)
    }
}

private struct OdometerSource: View {
    @ObservedObject var store: BikeDataStore
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(store.isLive(at: now) ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        guard let km = store.reading?.odometerKm else { return String(localized: "ยังไม่มีเลขไมล์จากจอรถ") }
        let value = Int(km).formatted()
        if store.isLive(at: now) { return String(localized: "เลขไมล์ \(value) กม. · สดจากจอรถ") }
        if let updated = store.updated {
            let ago = RelativeDateTimeFormatter().localizedString(for: updated, relativeTo: now)
            return String(localized: "เลขไมล์ \(value) กม. · จากจอรถ \(ago)")
        }
        return String(localized: "เลขไมล์ \(value) กม.")
    }
}

// MARK: - Work at the service

private struct ServiceTasksPanel: View {
    let number: Int
    @State private var expanded = false

    var body: some View {
        let tasks = MaintenanceSchedule.tasks(forService: number)
        AppPanel {
            VStack(alignment: .leading, spacing: 12) {
                AppSectionTitle(title: String(localized: "งานในเช็คระยะครั้งที่ \(number)"),
                                detail: String(localized: "\(tasks.count) รายการ"))
                HStack(spacing: 8) {
                    ForEach(MaintenanceAction.allCases, id: \.self) { action in
                        let count = tasks.filter { $0.action == action }.count
                        if count > 0 { CountChip(action: action, count: count) }
                    }
                    Spacer(minLength: 0)
                }
                VStack(spacing: 0) {
                    ForEach(Array(visible(tasks).enumerated()), id: \.element.id) { index, task in
                        if index > 0 { Divider().padding(.leading, 38) }
                        HStack(spacing: 12) {
                            ActionGlyph(action: task.action)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.item.title).font(.subheadline)
                                if let note = task.item.note {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(task.action.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(task.action.tint)
                        }
                        .padding(.vertical, 9)
                    }
                }
                if tasks.count > collapsedCount {
                    Button(expanded ? String(localized: "ย่อ") : String(localized: "ดูทั้งหมด \(tasks.count) รายการ")) {
                        withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private let collapsedCount = 6

    /// Replacements first, as they are what costs and what an owner asks the dealer about.
    private func visible(_ tasks: [ServiceTask]) -> [ServiceTask] {
        let order: [MaintenanceAction] = [.replace, .inspect, .tighten]
        let sorted = tasks.enumerated().sorted { a, b in
            let ra = order.firstIndex(of: a.element.action) ?? 0
            let rb = order.firstIndex(of: b.element.action) ?? 0
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
        return expanded ? sorted : Array(sorted.prefix(collapsedCount))
    }
}

private struct CountChip: View {
    let action: MaintenanceAction
    let count: Int

    var body: some View {
        HStack(spacing: 5) {
            ActionGlyph(action: action, size: 18)
            Text("\(action.title) \(count)")
                .font(.caption.weight(.semibold))
        }
        .padding(.leading, 4)
        .padding(.trailing, 9)
        .padding(.vertical, 4)
        .background(action.tint.opacity(0.12), in: Capsule())
    }
}

/// The manual's I, R and T marks.
struct ActionGlyph: View {
    let action: MaintenanceAction
    var size: CGFloat = 26

    var body: some View {
        Text(action.rawValue)
            .font(.system(size: size * 0.5, weight: .heavy, design: .rounded))
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(action.tint, in: Circle())
            .accessibilityLabel(action.title)
    }
}

extension MaintenanceAction {
    var tint: Color {
        switch self {
        case .inspect: return AppTheme.accent
        case .replace: return .orange
        case .tighten: return Color(red: 0.72, green: 0.6, blue: 1)
        }
    }
}

// MARK: - Long-interval jobs

private struct IntervalsPanel: View {
    let statuses: [IntervalStatus]
    let hasOdometer: Bool

    var body: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                AppSectionTitle(title: String(localized: "งานตามระยะเฉพาะ"))
                ForEach(statuses, id: \.interval.id) { status in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            ActionGlyph(action: status.interval.action, size: 22)
                            Text(status.interval.title).font(.subheadline)
                            Spacer(minLength: 8)
                            Text(remainingText(status))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(tint(status))
                        }
                        ProgressView(value: status.progress)
                            .tint(tint(status))
                        Text(detail(status))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("บันทึกงานเหล่านี้ได้ตอนบันทึกการเข้าเช็คระยะ ถ้ายังไม่เคยบันทึก แอปนับจากเลขไมล์ 0")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tint(_ status: IntervalStatus) -> Color {
        if status.isDue { return .red }
        if status.isSoon { return .orange }
        return hasOdometer ? AppTheme.accent : .secondary
    }

    private func remainingText(_ status: IntervalStatus) -> String {
        guard let remaining = status.remainingKm else { return String(localized: "ทุก \(status.interval.everyKm.formatted()) กม.") }
        if remaining <= 0 { return String(localized: "เลยมา \((-remaining).formatted()) กม.") }
        return String(localized: "อีก \(remaining.formatted()) กม.")
    }

    private func detail(_ status: IntervalStatus) -> String {
        var parts = [String(localized: "\(status.interval.action.title)ทุก \(status.interval.everyKm.formatted()) กม. · ครั้งถัดไป \(status.dueKm.formatted()) กม.")]
        if let last = status.lastKm { parts.append(String(localized: "ทำล่าสุดที่ \(last.formatted()) กม.")) }
        if let note = status.interval.note { parts.append(note) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Delivery date and history

private struct DeliveryPanel: View {
    @ObservedObject var log: MaintenanceLog

    var body: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: known) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("นับเวลาจากวันรับรถ")
                        Text("คู่มือนับทั้งระยะทางและเวลา แล้วแต่อย่างใดถึงก่อน")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let delivered = log.delivered {
                    DatePicker("วันรับรถ", selection: Binding(get: { delivered }, set: { log.delivered = $0 }),
                               in: ...Date(), displayedComponents: .date)
                }
            }
        }
    }

    private var known: Binding<Bool> {
        Binding(get: { log.delivered != nil },
                set: { log.delivered = $0 ? (log.delivered ?? Calendar.current.startOfDay(for: Date())) : nil })
    }
}

private struct HistoryPanel: View {
    @ObservedObject var log: MaintenanceLog
    @State private var deleting: ServiceRecord?

    var body: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 10) {
                AppSectionTitle(title: String(localized: "ประวัติการเข้าเช็คระยะ"),
                                detail: log.records.isEmpty ? nil : String(localized: "\(log.records.count) ครั้ง"))
                if log.records.isEmpty {
                    Text("ยังไม่มีบันทึก ถ้าไม่บันทึก แอปถือว่าเข้าเช็คระยะตามกำหนดมาตลอด")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(log.records.enumerated()), id: \.element.id) { index, record in
                        if index > 0 { Divider() }
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("ครั้งที่ \(record.number) · \(record.km.formatted()) กม.")
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                Text(record.date.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if !record.intervals.isEmpty {
                                    Text(intervalTitles(record))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if !record.note.isEmpty {
                                    Text(record.note)
                                        .font(.caption)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 8)
                            Menu {
                                Button("ลบบันทึกนี้", role: .destructive) { deleting = record }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("ตัวเลือก")
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .confirmationDialog("ลบบันทึกเช็คระยะ?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { record in
            Button("ลบ", role: .destructive) { log.remove(record) }
        }
    }

    private func intervalTitles(_ record: ServiceRecord) -> String {
        MaintenanceSchedule.intervals.filter { record.intervals.contains($0.id) }.map(\.title).joined(separator: ", ")
    }
}

// MARK: - Recording a visit

private struct RecordServiceSheet: View {
    @ObservedObject var log: MaintenanceLog
    let suggested: Int
    let odometer: Double?
    @Environment(\.dismiss) private var dismiss

    @State private var number: Int
    @State private var kmText: String
    @State private var date = Date()
    @State private var done: Set<String>
    @State private var note = ""

    init(log: MaintenanceLog, suggested: Int, odometer: Double?, likely: Set<String>) {
        self.log = log
        self.suggested = suggested
        self.odometer = odometer
        let km = odometer.map { Int($0) }
        _number = State(initialValue: suggested)
        _kmText = State(initialValue: km.map(String.init) ?? "")
        _done = State(initialValue: likely)
    }

    private var km: Int? { Int(kmText.filter(\.isNumber)) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("ครั้งที่", selection: $number) {
                        ForEach(1 ... max(suggested + 3, number + 1), id: \.self) { n in
                            Text("ครั้งที่ \(n) · \(MaintenanceSchedule.kilometres(ofService: n).formatted()) กม.").tag(n)
                        }
                    }
                    HStack {
                        Text("เลขไมล์ตอนเข้า")
                        Spacer(minLength: 8)
                        TextField("กม.", text: $kmText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                    }
                    DatePicker("วันที่", selection: $date, in: ...Date(), displayedComponents: .date)
                } footer: {
                    if odometer != nil { Text("เลขไมล์จากจอรถ แก้ได้ถ้าเข้าศูนย์ไปก่อนหน้านี้") }
                }
                Section("ทำงานตามระยะเฉพาะด้วย") {
                    ForEach(MaintenanceSchedule.intervals) { interval in
                        Toggle(isOn: Binding(get: { done.contains(interval.id) },
                                             set: { if $0 { done.insert(interval.id) } else { done.remove(interval.id) } })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(interval.title)
                                Text("\(interval.action.title)ทุก \(interval.everyKm.formatted()) กม.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("บันทึกเพิ่มเติม") {
                    TextField("เช่น ศูนย์ที่เข้า ค่าใช้จ่าย", text: $note, axis: .vertical)
                }
            }
            .navigationTitle("บันทึกเช็คระยะ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ยกเลิก") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("บันทึก") {
                        guard let km else { return }
                        log.add(ServiceRecord(number: number, km: km, date: date,
                                              intervals: MaintenanceSchedule.intervals.map(\.id).filter(done.contains),
                                              note: note.trimmingCharacters(in: .whitespacesAndNewlines)))
                        dismiss()
                    }
                    .disabled(km == nil)
                }
            }
        }
    }
}

// MARK: - The manual's table

struct MaintenanceTableView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                legend
                AppPanel {
                    VStack(spacing: 0) {
                        row(title: Text("รายการ"), cells: [Text("ก่อน\nขี่")] + MaintenanceSchedule.columns.map { Text("\($0)k") })
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        row(title: Text("เดือน"), cells: [Text("")] + MaintenanceSchedule.columnMonths.map { Text("\($0)") })
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .padding(.bottom, 6)
                        ForEach(Array(MaintenanceSchedule.items.enumerated()), id: \.element.id) { index, item in
                            HStack(spacing: 4) {
                                Text(item.title)
                                    .font(.caption)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                cell(item.beforeRide ? .inspect : nil)
                                ForEach(0 ..< item.plan.count, id: \.self) { cell(item.plan[$0]) }
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 4)
                            .background(index.isMultiple(of: 2) ? Color.white.opacity(0.04) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
                AppPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        AppSectionTitle(title: String(localized: "ตามระยะเฉพาะ"))
                        ForEach(MaintenanceSchedule.intervals) { interval in
                            HStack(alignment: .top, spacing: 10) {
                                ActionGlyph(action: interval.action, size: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(interval.title).font(.subheadline)
                                    Text("\(interval.action.title)ทุก \(interval.everyKm.formatted()) กม." + (interval.note.map { " · \($0)" } ?? ""))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                Text("หลัง 16,000 กม. ตารางวนซ้ำ: 20,000 กม. เหมือน 4,000 กม., 24,000 กม. เหมือน 8,000 กม. และต่อไปเรื่อยๆ\nที่มา: \(MaintenanceSchedule.source)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle("ตารางบำรุงรักษา")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static let cellWidth: CGFloat = 26

    private func row(title: Text, cells: [Text]) -> some View {
        HStack(spacing: 4) {
            title.frame(maxWidth: .infinity, alignment: .leading)
            ForEach(cells.indices, id: \.self) { index in
                cells[index]
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .frame(width: Self.cellWidth)
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func cell(_ action: MaintenanceAction?) -> some View {
        Group {
            if let action {
                ActionGlyph(action: action, size: 20)
            } else {
                Color.clear.frame(width: 20, height: 20)
            }
        }
        .frame(width: Self.cellWidth)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(MaintenanceAction.allCases, id: \.self) { action in
                HStack(spacing: 5) {
                    ActionGlyph(action: action, size: 18)
                    Text(action.title).font(.caption)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Summary for the care tab

/// One line in ดูแลรถ: the next service and how far it is.
struct MaintenanceSummaryRow: View {
    @ObservedObject private var store = BikeDataStore.shared
    @ObservedObject private var log = MaintenanceLog.shared

    var body: some View {
        let odometer = store.reading?.odometerKm
        let status = log.status(odometer: odometer)
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: max(status.progress(odometer: odometer), 0.001))
                    .stroke(tint(status, odometer), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint(status, odometer))
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text("เช็คระยะครั้งที่ \(status.number) · \(status.dueKm.formatted()) กม.")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail(status, odometer))
                    .font(.footnote)
                    .foregroundStyle(odometer == nil ? Color.secondary : tint(status, odometer))
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func tint(_ status: ServiceStatus, _ odometer: Double?) -> Color {
        guard odometer != nil || status.dueDate != nil else { return .secondary }
        switch status.state {
        case .upcoming: return AppTheme.accent
        case .soon: return .orange
        case .due: return .red
        }
    }

    private func detail(_ status: ServiceStatus, _ odometer: Double?) -> String {
        guard let remaining = status.remainingKm else { return String(localized: "ติดตั้งตัวส่งข้อมูลบนจอเพื่อนับจากเลขไมล์") }
        if remaining > 0 { return String(localized: "อีก \(remaining.formatted()) กม.") }
        if remaining == 0 { return String(localized: "ถึงระยะแล้ว") }
        return String(localized: "เลยมา \((-remaining).formatted()) กม.")
    }
}
