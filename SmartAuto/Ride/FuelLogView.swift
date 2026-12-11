import CoreLocation
import SwiftUI

/// Fill-ups, newest first, with km per litre, baht per km and spend as charts on top.
struct FuelLogView: View {
    /// Recorded rides, for km per litre where a fill has no odometer reading.
    var trips: [TripSummary] = []
    @ObservedObject private var log = FuelLog.shared
    @State private var editing: FuelFill?
    @State private var adding = false

    var body: some View {
        let stats = log.statsIncludingTrips(trips)
        List {
            if log.fills.isEmpty {
                Section {
                    RideEmptyState(symbol: "fuelpump", message: String(localized: "บันทึกทุกครั้งที่เติม ใส่เลขไมล์ตอนเติมเต็มถัง แอปจะคำนวณ กม./ลิตร ให้"))
                }
            } else {
                Section {
                    FuelInsightsView(stats: stats, months: FuelMonth.recent(log.fills))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(log.fills) { fill in
                        Button { editing = fill } label: { FuelRow(fill: fill, kmPerLiter: stats.kmPerLiter[fill.id]) }
                            .buttonStyle(VehiclePressStyle())
                    }
                    .onDelete { offsets in log.delete(Set(offsets.map { log.fills[$0].id })) }
                }
            }
        }
        .appListStyle()
        .navigationTitle("เติมน้ำมัน")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("บันทึกการเติม")
            }
        }
        .sheet(isPresented: $adding) { FuelEntryView(fill: nil) }
        .sheet(item: $editing) { fill in FuelEntryView(fill: fill) }
    }
}

private struct FuelRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let fill: FuelFill
    let kmPerLiter: Double?

    var body: some View {
        let layout = textSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            FuelBrandBadge(brand: fill.shownBrand)
            VStack(alignment: .leading, spacing: 3) {
                Text(fill.station.isEmpty ? (fill.shownBrand.map { "\($0.name) · \(fill.fuelName)" } ?? String(localized: "แก๊สโซฮอล์ \(fill.fuelName)")) : fill.station)
                    .font(.body.weight(.medium))
                    .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                Text(RideFormat.day(fill.date) + (fill.full ? "" : String(localized: " · ไม่เต็มถัง")))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if textSize < .xxLarge { Spacer(minLength: 8) }
            VStack(alignment: textSize >= .xxLarge ? .leading : .trailing, spacing: 3) {
                Text(RideFormat.baht(fill.total))
                    .font(.body.weight(.semibold).monospacedDigit())
                Text(String(format: NSLocalizedString("%.2f ลิตร", comment: ""), fill.liters) + (kmPerLiter.map { String(format: NSLocalizedString(" · %.1f กม./ลิตร", comment: ""), $0) } ?? ""))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// One fill-up: litres and baht from the pump, the dash's odometer, full or not. The station fills
/// itself in when we are at one.
struct FuelEntryView: View {
    let fill: FuelFill?
    @ObservedObject private var log = FuelLog.shared
    @Environment(\.dismiss) private var dismiss
    @State private var liters = ""
    @State private var total = ""
    @State private var odometer = ""
    /// The odometer was filled in from the dash.
    @State private var fromDash = false
    @State private var full = true
    @State private var fuel = FuelFill.fuels[0]
    @State private var station = ""
    @State private var brand: FuelBrand?
    @State private var date = Date()
    @FocusState private var focused: Field?

    private enum Field { case liters, total, odometer, station }

    init(fill: FuelFill?) {
        self.fill = fill
    }

    private var litersValue: Double? { Self.number(liters) }
    private var totalValue: Double? { Self.number(total) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    numberField(String(localized: "ลิตร"), text: $liters, field: .liters)
                    numberField(String(localized: "บาท"), text: $total, field: .total)
                } footer: {
                    if let litersValue, let totalValue, litersValue > 0 {
                        Text(String(format: NSLocalizedString("ลิตรละ %.2f บาท", comment: ""), totalValue / litersValue))
                    }
                }
                Section {
                    Picker("น้ำมัน", selection: $fuel) {
                        ForEach(FuelFill.fuels, id: \.self) { fuel in
                            Text(FuelFill.displayName(for: fuel)).tag(fuel)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("เติมเต็มถัง", isOn: $full)
                }
                Section {
                    numberField(String(localized: "เลขไมล์ (กม.)"), text: $odometer, field: .odometer, decimals: false)
                } footer: {
                    if fromDash {
                        Text("เลขไมล์จากจอรถ · ใส่ตอนเติมเต็มถังเพื่อคำนวณ กม./ลิตร")
                    } else if let last = log.lastOdometer, fill == nil {
                        Text(String(localized: "ครั้งก่อน \(String(describing: Int(last))) กม. · ใส่ตอนเติมเต็มถังเพื่อคำนวณ กม./ลิตร"))
                    } else {
                        Text("ใส่ตอนเติมเต็มถังเพื่อคำนวณ กม./ลิตร")
                    }
                }
                Section {
                    FuelBrandPicker(selection: $brand)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    TextField("ชื่อปั๊ม (ไม่บังคับ)", text: $station)
                        .focused($focused, equals: .station)
                        .onChange(of: station) { name in
                            if brand == nil, let found = FuelBrand.detect(name) { brand = found }
                        }
                    DatePicker("วันที่", selection: $date)
                } header: {
                    Text("ปั๊ม")
                }
            }
            .appListStyle()
            .navigationTitle(fill == nil ? String(localized: "บันทึกการเติม") : String(localized: "แก้ไข"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ยกเลิก") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("บันทึก") { save() }
                        .disabled((litersValue ?? 0) <= 0 || (totalValue ?? 0) <= 0)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func numberField(_ title: String, text: Binding<String>, field: Field, decimals: Bool = true) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", text: text)
                .keyboardType(decimals ? .decimalPad : .numberPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focused, equals: field)
                .frame(maxWidth: 160)
        }
    }

    @MainActor
    private func load() {
        if let fill {
            liters = Self.text(fill.liters)
            total = Self.text(fill.total)
            odometer = fill.odometer.map { String(Int($0)) } ?? ""
            full = fill.full
            fuel = fill.fuel
            station = fill.station
            brand = fill.shownBrand
            date = fill.date
            return
        }
        // the dash's odometer, read in the last half hour (CarPlay or the tyre page on the bike's Wi-Fi)
        if let odo = BikeDataStore.shared.recentOdometer(within: 30 * 60) {
            odometer = String(Int(odo))
            fromDash = true
        }
        fuel = log.lastFuel
        focused = .liters
        // A recent fix from the app's own location use; no new request needed.
        guard let location = CLLocationManager().location, location.horizontalAccuracy < 200,
              Date().timeIntervalSince(location.timestamp) < 15 * 60 else { return }
        Task { @MainActor in
            if let name = await FuelLog.station(near: location), station.isEmpty { station = name }
        }
    }

    private func save() {
        guard let litersValue, let totalValue else { return }
        var saved = fill ?? FuelFill(liters: litersValue, total: totalValue, fuel: fuel)
        saved.liters = litersValue
        saved.total = totalValue
        saved.odometer = Self.number(odometer)
        saved.full = full
        saved.fuel = fuel
        saved.station = station.trimmingCharacters(in: .whitespaces)
        saved.brand = brand
        saved.date = date
        log.save(saved)
        dismiss()
    }

    static func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    private static func text(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }
}
