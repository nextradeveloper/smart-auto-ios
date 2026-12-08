import Charts
import SwiftUI
import UIKit

/// The fuel log's summary, laid out like a trip computer: one large reading, a scale that puts
/// the last tank between the best and the worst, the running costs, then km per litre per tank
/// and spend per month. Tap a point or a bar to read it. The app's own black, surface and cyan;
/// nothing else is coloured.
struct FuelInsightsView: View {
    let stats: FuelStats
    let months: [FuelMonth]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reveal: Double = 0
    @State private var range: TankRange = .twelve
    @State private var selectedTank: UUID?
    @State private var selectedMonth: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            summary
            if stats.series.count >= 2 { efficiency }
            if months.contains(where: { $0.baht > 0 }) { spending }
        }
        .padding(.vertical, 4)
        .onAppear {
            guard reveal == 0 else { return }
            if reduceMotion { reveal = 1 } else {
                withAnimation(.easeOut(duration: 0.7).delay(0.05)) { reveal = 1 }
            }
        }
    }

    // MARK: Summary

    private var summary: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Eyebrow(String(localized: "ความประหยัดเฉลี่ย"))
                        Spacer()
                        if !stats.series.isEmpty {
                            Text(String(localized: "\(String(describing: stats.series.count)) ถัง"))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(stats.overallKmPerLiter.map { FuelText.one($0) } ?? "–")
                            .font(.system(size: 52, weight: .semibold).monospacedDigit())
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text("กม./ลิตร")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    lastTankLine
                }

                if stats.series.count >= 2, let overall = stats.overallKmPerLiter {
                    EfficiencyScale(values: stats.series.map(\.kmPerLiter), average: overall,
                                    latest: stats.series.last?.kmPerLiter ?? overall)
                        .opacity(reveal)
                }

                Divider().overlay(Color.white.opacity(0.06))

                HStack(spacing: 0) {
                    Figure(label: String(localized: "ต่อกิโลเมตร"), value: stats.bahtPerKm.map { String(format: NSLocalizedString("฿%.2f", comment: ""), $0) } ?? "–")
                    FigureRule()
                    Figure(label: String(localized: "เดือนนี้"), value: months.last.map { FuelText.baht($0.baht) } ?? "–")
                    FigureRule()
                    Figure(label: String(localized: "ลิตรเดือนนี้"), value: months.last.map { FuelText.one($0.liters) } ?? "–")
                }
            }
        }
    }

    @ViewBuilder
    private var lastTankLine: some View {
        if let last = stats.series.last, let overall = stats.overallKmPerLiter, stats.series.count >= 2 {
            let difference = last.kmPerLiter - overall
            HStack(spacing: 6) {
                Text(String(localized: "ถังล่าสุด \(String(describing: FuelText.one(last.kmPerLiter)))"))
                    .foregroundStyle(.secondary)
                if abs(difference) >= 0.1 {
                    Label(FuelText.one(abs(difference)), systemImage: difference > 0 ? "arrow.up.right" : "arrow.down.right")
                        .labelStyle(TightLabel())
                        .foregroundStyle(difference > 0 ? AppTheme.accent : Color.secondary)
                    Text(difference > 0 ? String(localized: "ประหยัดกว่าเฉลี่ย") : String(localized: "กินกว่าเฉลี่ย"))
                        .foregroundStyle(.secondary)
                } else {
                    Text("· เท่าค่าเฉลี่ย").foregroundStyle(.secondary)
                }
            }
            .font(.footnote.monospacedDigit())
        } else {
            Text("เติมเต็มถังพร้อมจดเลขไมล์อีกครั้ง แอปจะเริ่มคำนวณให้")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Km per litre per tank

    private var tanks: [FuelStats.Point] {
        switch range {
        case .six: return Array(stats.series.suffix(6))
        case .twelve: return Array(stats.series.suffix(12))
        case .all: return stats.series
        }
    }

    private var efficiency: some View {
        let points = tanks
        let values = points.map(\.kmPerLiter)
        let span = max((values.max() ?? 1) - (values.min() ?? 0), 2)
        let low = max(0, (values.min() ?? 0) - span * 0.35)
        let high = (values.max() ?? 1) + span * 0.35
        let selected = points.first { $0.id == selectedTank }
        let shown = selected ?? points.last

        return AppPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Eyebrow(String(localized: "กม./ลิตร แต่ละถัง"))
                    Spacer()
                    Picker("ช่วง", selection: $range) {
                        ForEach(TankRange.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }

                if let shown {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(FuelText.one(shown.kmPerLiter))
                            .font(.title2.weight(.semibold).monospacedDigit())
                            .numericTransition()
                        Text("กม./ลิตร").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(String(localized: "\(String(describing: FuelText.date(shown.date))) · \(String(describing: Int(shown.distance.rounded()))) กม. · \(String(describing: FuelText.one(shown.liters))) ลิตร"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .animation(.easeOut(duration: 0.2), value: shown.id)
                }

                Chart {
                    ForEach(points) { point in
                        LineMark(x: .value(String(localized: "วันที่"), point.date), y: .value(String(localized: "กม./ลิตร"), point.kmPerLiter))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(AppTheme.accent)
                        PointMark(x: .value(String(localized: "วันที่"), point.date), y: .value(String(localized: "กม./ลิตร"), point.kmPerLiter))
                            .symbol {
                                TankDot(fromTrips: point.fromTrips, emphasised: point.id == shown?.id)
                            }
                    }
                    if let overall = stats.overallKmPerLiter {
                        RuleMark(y: .value(String(localized: "เฉลี่ย"), overall))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .foregroundStyle(Color.white.opacity(0.28))
                            .annotation(position: .top, alignment: .leading, spacing: 2) {
                                Text(String(localized: "เฉลี่ย \(String(describing: FuelText.one(overall)))"))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                    }
                    if let selected {
                        RuleMark(x: .value(String(localized: "วันที่"), selected.date))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                            .foregroundStyle(Color.white.opacity(0.2))
                    }
                }
                .chartYScale(domain: low ... high)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisValueLabel {
                            if let date = value.as(Date.self) { Text(FuelText.date(date)) }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.white.opacity(0.07))
                        AxisValueLabel()
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { tap in
                                let origin = geometry[proxy.plotAreaFrame].origin
                                guard let date: Date = proxy.value(atX: tap.location.x - origin.x) else { return }
                                let nearest = points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                                select(tank: nearest?.id == selectedTank ? nil : nearest?.id)
                            })
                    }
                }
                .frame(height: 190)
                .mask(alignment: .leading) {
                    GeometryReader { geometry in
                        Rectangle().frame(width: geometry.size.width * reveal)
                    }
                }

                if points.contains(where: \.fromTrips) {
                    HStack(spacing: 6) {
                        TankDot(fromTrips: true, emphasised: false)
                        Text("ระยะจากทริปที่บันทึก เพราะไม่ได้จดเลขไมล์")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: range) { _ in selectedTank = nil }
    }

    // MARK: Spend per month

    private var spending: some View {
        let peak = max(months.map(\.baht).max() ?? 1, 1)
        let total = months.reduce(0) { $0 + $1.baht }
        let active = months.filter { $0.baht > 0 }.count
        let selected = months.first { $0.month == selectedMonth }
        let highlighted = selected?.month ?? months.last?.month

        return AppPanel {
            VStack(alignment: .leading, spacing: 12) {
                Eyebrow(String(localized: "ค่าน้ำมันรายเดือน"))

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let selected {
                        Text(FuelText.baht(selected.baht))
                            .font(.title2.weight(.semibold).monospacedDigit())
                            .numericTransition()
                        Spacer()
                        Text(String(localized: "\(String(describing: FuelText.month(selected.month))) · \(String(describing: FuelText.one(selected.liters))) ลิตร"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(FuelText.baht(total))
                            .font(.title2.weight(.semibold).monospacedDigit())
                            .numericTransition()
                        Text("6 เดือน").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(String(localized: "เฉลี่ย \(String(describing: FuelText.baht(total / Double(max(active, 1)))))/เดือน"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: selectedMonth)

                Chart(months) { month in
                    BarMark(x: .value(String(localized: "เดือน"), month.month, unit: .month),
                            y: .value(String(localized: "บาท"), month.baht * reveal),
                            width: .ratio(0.5))
                        .cornerRadius(3)
                        .foregroundStyle(month.month == highlighted ? AppTheme.accent : Color.white.opacity(0.16))
                }
                .chartYScale(domain: 0 ... peak * 1.1)
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .month)) { value in
                        AxisValueLabel(centered: true) {
                            if let date = value.as(Date.self) { Text(FuelText.shortMonth(date)) }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { tap in
                                let origin = geometry[proxy.plotAreaFrame].origin
                                guard let date: Date = proxy.value(atX: tap.location.x - origin.x) else { return }
                                let calendar = Calendar.current
                                let month = months.first { calendar.isDate($0.month, equalTo: date, toGranularity: .month) }
                                select(month: month?.month == selectedMonth ? nil : month?.month)
                            })
                    }
                }
                .frame(height: 140)
            }
        }
    }

    // MARK: Selection

    private func select(tank: UUID?) {
        UISelectionFeedbackGenerator().selectionChanged()
        selectedTank = tank
    }

    private func select(month: Date?) {
        UISelectionFeedbackGenerator().selectionChanged()
        selectedMonth = month
    }
}

private enum TankRange: String, CaseIterable, Identifiable {
    case six, twelve, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .six: return String(localized: "6 ถัง")
        case .twelve: return String(localized: "12 ถัง")
        case .all: return String(localized: "ทั้งหมด")
        }
    }
}

// MARK: - Parts

/// Best and worst tank as the ends of a ruler, the average as a tick, the last tank as a marker.
private struct EfficiencyScale: View {
    let values: [Double]
    let average: Double
    let latest: Double

    var body: some View {
        let low = values.min() ?? 0
        let high = max(values.max() ?? 1, low + 0.1)
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = { (value: Double) in CGFloat((value - low) / (high - low)) * width }
                ZStack(alignment: .leading) {
                    // Minor ticks, like a gauge face.
                    ForEach(0..<21) { index in
                        Rectangle()
                            .fill(Color.white.opacity(index % 5 == 0 ? 0.3 : 0.12))
                            .frame(width: 1, height: index % 5 == 0 ? 8 : 5)
                            .offset(x: width * CGFloat(index) / 20 - 0.5, y: index % 5 == 0 ? 0 : 1.5)
                    }
                    Rectangle()
                        .fill(Color.white.opacity(0.75))
                        .frame(width: 1.5, height: 14)
                        .offset(x: x(average) - 0.75, y: -3)
                    Circle()
                        .fill(AppTheme.accent)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(AppTheme.surface, lineWidth: 2))
                        .offset(x: x(latest) - 4.5, y: -0.5)
                }
                .frame(height: 8, alignment: .leading)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 16)
            HStack {
                Text(String(localized: "ต่ำสุด \(String(describing: FuelText.one(low)))"))
                Spacer()
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Rectangle().fill(Color.white.opacity(0.75)).frame(width: 1.5, height: 9)
                        Text("เฉลี่ย")
                    }
                    HStack(spacing: 4) {
                        Circle().fill(AppTheme.accent).frame(width: 6, height: 6)
                        Text("ล่าสุด")
                    }
                }
                Spacer()
                Text(String(localized: "สูงสุด \(String(describing: FuelText.one(high)))"))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "ต่ำสุด \(String(describing: FuelText.one(low))) สูงสุด \(String(describing: FuelText.one(high))) เฉลี่ย \(String(describing: FuelText.one(average))) ถังล่าสุด \(String(describing: FuelText.one(latest))) กิโลเมตรต่อลิตร"))
    }
}

private struct TankDot: View {
    let fromTrips: Bool
    let emphasised: Bool

    var body: some View {
        let size: CGFloat = emphasised ? 10 : 7
        Circle()
            .fill(fromTrips ? AppTheme.surface : AppTheme.accent)
            .overlay(Circle().stroke(AppTheme.accent, lineWidth: fromTrips ? 1.5 : 0))
            .overlay(Circle().stroke(AppTheme.surface, lineWidth: emphasised && !fromTrips ? 2 : 0))
            .frame(width: size, height: size)
    }
}

private struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct Figure: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct FigureRule: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 0.5, height: 30)
            .padding(.horizontal, 12)
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

private extension View {
    @ViewBuilder
    func numericTransition() -> some View {
        if #available(iOS 17.0, *) {
            contentTransition(.numericText())
        } else {
            self
        }
    }
}

private enum FuelText {
    static func one(_ value: Double) -> String { String(format: "%.1f", value) }

    static func baht(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return String(localized: "฿") + (formatter.string(from: NSNumber(value: value.rounded())) ?? "\(Int(value.rounded()))")
    }

    static func date(_ date: Date) -> String { format(date, "dMMM") }
    static func shortMonth(_ date: Date) -> String { format(date, "MMM") }
    static func month(_ date: Date) -> String { format(date, "MMMMy") }

    private static func format(_ date: Date, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "th_TH")
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
