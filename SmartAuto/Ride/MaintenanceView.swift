import SwiftUI

/// The next periodic service against the odometer the dash reports through zt_keyd, the work at
/// it, the long-interval jobs, and the owner's record of past visits.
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
            VStack(spacing: 16) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    ServiceHero(status: status, odometer: odometer, live: store.isLive(at: context.date))
                }
                if !installed || live.needsUpdate || odometer == nil { requirement }
                Button {
                    recording = true
                } label: {
                    Label("บันทึกการเข้าศูนย์", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                ServiceTasksPanel(number: status.number)
                IntervalsPanel(statuses: log.intervals(odometer: odometer))
                DeliveryPanel(log: log)
                HistoryPanel(log: log)
                NavigationLink {
                    MaintenanceTableView()
                } label: {
                    HStack {
                        Text("ตารางตามคู่มือ").foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(16)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
                }
                Text(sourceLine)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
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

    /// The schedule is the 368G's; say so when the bike is another model.
    private var sourceLine: String {
        if let category = model.vehicleStyle?.category, !category.isEmpty, !category.uppercased().hasPrefix("368") {
            return String(localized: "อ้างอิงคู่มือ 368G · รุ่น \(category) อาจต่างกัน")
        }
        return String(localized: "อ้างอิงคู่มือ ZONTES 368G")
    }

    @ViewBuilder
    private var requirement: some View {
        if !installed || live.needsUpdate {
            HStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(installed ? "อัปเดตตัวส่งบนจอ" : "ติดตั้งตัวส่งบนจอ")
                        .font(.subheadline.weight(.semibold))
                    Text("เพื่อนับจากเลขไมล์จริง")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                NavigationLink {
                    HandlebarKeysView()
                } label: {
                    Text(installed ? "อัปเดต" : "ติดตั้ง")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }
            .padding(14)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        } else {
            Label("ต่อ Wi-Fi รถเพื่ออ่านเลขไมล์", systemImage: "wifi")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - The next service

private struct ServiceHero: View {
    let status: ServiceStatus
    let odometer: Double?
    let live: Bool

    var body: some View {
        HStack(spacing: 18) {
            ServiceRing(progress: status.progress(odometer: odometer), tint: tint, number: status.number)
            VStack(alignment: .leading, spacing: 4) {
                Text(distanceText)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(status.state == .upcoming ? Color.primary : tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("ที่ \(status.dueKm.formatted()) กม. หรือ \(status.dueMonths) เดือน")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let date = status.dueDate {
                    Text("ครบกำหนด \(date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.subheadline)
                        .foregroundStyle((status.remainingDays ?? 1) <= 0 ? Color.red : Color.secondary)
                }
                if let odometer {
                    HStack(spacing: 6) {
                        Circle().fill(live ? Color.green : Color.secondary).frame(width: 6, height: 6)
                        Text("เลขไมล์ \(Int(odometer).formatted())")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius + 4, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        guard odometer != nil || status.dueDate != nil else { return .secondary }
        return status.state.tint
    }

    private var distanceText: String {
        guard let remaining = status.remainingKm else { return String(localized: "-- กม.") }
        if remaining > 0 { return String(localized: "อีก \(remaining.formatted()) กม.") }
        if remaining == 0 { return String(localized: "ถึงกำหนด") }
        return String(localized: "เลย \((-remaining).formatted()) กม.")
    }
}

extension ServiceStatus.State {
    var tint: Color {
        switch self {
        case .upcoming: return AppTheme.accent
        case .soon: return .orange
        case .due: return .red
        }
    }
}

private struct ServiceRing: View {
    let progress: Double
    let tint: Color
    let number: Int

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: 8)
            Circle()
                .trim(from: 0, to: max(progress, 0.001))
                .stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: -2) {
                Text("ครั้งที่")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("\(number)")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .frame(width: 84, height: 84)
        .accessibilityHidden(true)
    }
}

// MARK: - Work at the service

private struct ServiceTasksPanel: View {
    let number: Int
    @State private var open: Set<MaintenanceAction> = [.replace]

    var body: some View {
        let tasks = MaintenanceSchedule.tasks(forService: number)
        AppPanel {
            VStack(alignment: .leading, spacing: 4) {
                Text("รายการครั้งที่ \(number)")
                    .font(.headline)
                    .padding(.bottom, 6)
                ForEach([MaintenanceAction.replace, .tighten, .inspect], id: \.self) { action in
                    let group = tasks.filter { $0.action == action }
                    if !group.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if open.contains(action) { open.remove(action) } else { open.insert(action) }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                ActionGlyph(action: action, size: 22)
                                Text(action.title).foregroundStyle(.primary)
                                Text("\(group.count)").foregroundStyle(.secondary).monospacedDigit()
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .rotationEffect(.degrees(open.contains(action) ? 90 : 0))
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if open.contains(action) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(group) { task in
                                    Text(task.item.title)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.leading, 32)
                            .padding(.bottom, 8)
                        }
                    }
                }
            }
        }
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

    var body: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                Text("ตามระยะ").font(.headline)
                ForEach(statuses, id: \.interval.id) { status in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(status.interval.title).font(.subheadline)
                            Spacer(minLength: 8)
                            Text(remaining(status))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(tint(status))
                        }
                        ProgressView(value: status.progress)
                            .tint(tint(status))
                    }
                }
            }
        }
    }

    private func tint(_ status: IntervalStatus) -> Color {
        if status.isDue { return .red }
        if status.isSoon { return .orange }
        return status.remainingKm == nil ? .secondary : AppTheme.accent
    }

    private func remaining(_ status: IntervalStatus) -> String {
        guard let km = status.remainingKm else { return String(localized: "ทุก \(status.interval.everyKm.formatted()) กม.") }
        return km > 0 ? String(localized: "อีก \(km.formatted()) กม.") : String(localized: "ถึงกำหนด")
    }
}

// MARK: - Delivery date and history

private struct DeliveryPanel: View {
    @ObservedObject var log: MaintenanceLog

    var body: some View {
        AppPanel {
            VStack(spacing: 12) {
                Toggle("นับตามเวลาด้วย", isOn: known)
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
                Text("ประวัติ").font(.headline)
                if log.records.isEmpty {
                    Text("ยังไม่มีบันทึก")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(log.records.enumerated()), id: \.element.id) { index, record in
                        if index > 0 { Divider() }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("ครั้งที่ \(record.number) · \(record.km.formatted()) กม.")
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                if !record.note.isEmpty {
                                    Text(record.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(record.date.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Menu {
                                Button("ลบ", role: .destructive) { deleting = record }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .frame(width: 28, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("ตัวเลือก")
                        }
                    }
                }
            }
        }
        .confirmationDialog("ลบบันทึกนี้?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { record in
            Button("ลบ", role: .destructive) { log.remove(record) }
        }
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
        _number = State(initialValue: suggested)
        _kmText = State(initialValue: odometer.map { String(Int($0)) } ?? "")
        _done = State(initialValue: likely)
    }

    private var km: Int? { Int(kmText.filter(\.isNumber)) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("ครั้งที่", selection: $number) {
                        ForEach(1 ... max(suggested + 3, number + 1), id: \.self) { n in
                            Text("\(n) · \(MaintenanceSchedule.kilometres(ofService: n).formatted()) กม.").tag(n)
                        }
                    }
                    HStack {
                        Text("เลขไมล์")
                        Spacer(minLength: 8)
                        TextField("กม.", text: $kmText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                    }
                    DatePicker("วันที่", selection: $date, in: ...Date(), displayedComponents: .date)
                }
                Section("ทำเพิ่ม") {
                    ForEach(MaintenanceSchedule.intervals) { interval in
                        Toggle(interval.title, isOn: Binding(get: { done.contains(interval.id) },
                                                             set: { if $0 { done.insert(interval.id) } else { done.remove(interval.id) } }))
                    }
                }
                Section {
                    TextField("หมายเหตุ", text: $note, axis: .vertical)
                }
            }
            .navigationTitle("บันทึกการเข้าศูนย์")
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
                HStack(spacing: 14) {
                    ForEach(MaintenanceAction.allCases, id: \.self) { action in
                        HStack(spacing: 5) {
                            ActionGlyph(action: action, size: 18)
                            Text(action.title).font(.caption)
                        }
                    }
                    Spacer(minLength: 0)
                }
                AppPanel {
                    VStack(spacing: 0) {
                        row(title: Text("กม."), cells: [Text("ก่อน\nขี่")] + MaintenanceSchedule.columns.map { Text("\($0)k") })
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
                        Text("ตามระยะ").font(.headline)
                        ForEach(MaintenanceSchedule.intervals) { interval in
                            HStack(spacing: 10) {
                                ActionGlyph(action: interval.action, size: 20)
                                Text(interval.title).font(.subheadline)
                                Spacer(minLength: 8)
                                Text("ทุก \(interval.everyKm.formatted()) กม.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                Text("เกิน 16k วนซ้ำตั้งแต่ 4k · \(MaintenanceSchedule.source)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle("ตารางตามคู่มือ")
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
}

// MARK: - Summary for the care tab

/// One line in ดูแลรถ: the next service and how far it is.
struct MaintenanceSummaryRow: View {
    @ObservedObject private var store = BikeDataStore.shared
    @ObservedObject private var log = MaintenanceLog.shared

    var body: some View {
        let odometer = store.reading?.odometerKm
        let status = log.status(odometer: odometer)
        let tint = odometer == nil && status.dueDate == nil ? Color.secondary : status.state.tint
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: max(status.progress(odometer: odometer), 0.001))
                    .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(status.number)")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline(status))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(status.state == .upcoming || odometer == nil ? Color.primary : tint)
                Text(odometer == nil ? String(localized: "ติดตั้งตัวส่งบนจอเพื่อนับระยะ")
                                     : String(localized: "ครั้งที่ \(status.number) · \(status.dueKm.formatted()) กม."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func headline(_ status: ServiceStatus) -> String {
        guard let remaining = status.remainingKm else { return String(localized: "ครั้งที่ \(status.number) · \(status.dueKm.formatted()) กม.") }
        if remaining > 0 { return String(localized: "อีก \(remaining.formatted()) กม.") }
        if remaining == 0 { return String(localized: "ถึงกำหนด") }
        return String(localized: "เลย \((-remaining).formatted()) กม.")
    }
}
