import Charts
import SwiftUI

/// The fuel log's summary: km per litre with a count-up, a few friendly numbers, km per litre per
/// tank and spend per month as charts that grow in when the screen opens.
struct FuelInsightsView: View {
    let stats: FuelStats
    let months: [FuelMonth]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: Double = 0

    var body: some View {
        VStack(spacing: 14) {
            hero
            chips
            if stats.series.count >= 2 { efficiencyChart }
            if months.contains(where: { $0.baht > 0 }) { spendChart }
        }
        .onAppear {
            guard progress == 0 else { return }
            if reduceMotion { progress = 1 } else {
                withAnimation(.spring(response: 1.1, dampingFraction: 0.82).delay(0.1)) { progress = 1 }
            }
        }
    }

    // MARK: Hero

    private var hero: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(FuelPalette.warm)
                    .frame(width: 64, height: 64)
                    .shadow(color: FuelPalette.amber.opacity(0.35), radius: 12, y: 4)
                Image(systemName: "drop.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .scaleEffect(0.7 + 0.3 * progress)
                    .rotationEffect(.degrees(-12 * (1 - progress)))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("ความประหยัดเฉลี่ย")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let overall = stats.overallKmPerLiter {
                        CountingNumber(value: overall * progress, format: "%.1f")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                    } else {
                        Text("–").font(.system(size: 40, weight: .bold, design: .rounded))
                    }
                    Text("กม./ลิตร")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if let insight {
                    Text(insight.text)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(insight.good ? FuelPalette.mint : FuelPalette.amber)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background((insight.good ? FuelPalette.mint : FuelPalette.amber).opacity(0.14), in: Capsule())
                        .opacity(progress)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FuelCard())
    }

    /// The latest tank against the average, in a friendly line.
    private var insight: (text: String, good: Bool)? {
        guard let last = stats.series.last, let overall = stats.overallKmPerLiter, stats.series.count >= 2 else {
            return stats.series.isEmpty ? ("เติมเต็มถังอีกครั้งเพื่อเริ่มคำนวณ", true) : nil
        }
        let difference = last.kmPerLiter - overall
        if abs(difference) < 0.3 { return ("ถังล่าสุดใกล้เคียงค่าเฉลี่ย ขี่สม่ำเสมอดีมาก", true) }
        if difference > 0 { return (String(format: "ถังล่าสุดประหยัดกว่าเฉลี่ย %.1f กม./ลิตร 🌿", difference), true) }
        return (String(format: "ถังล่าสุดกินน้ำมันกว่าเฉลี่ย %.1f กม./ลิตร", -difference), false)
    }

    // MARK: Chips

    private var chips: some View {
        let thisMonth = months.last
        return HStack(spacing: 10) {
            FuelChip(symbol: "bahtsign.circle.fill", tint: FuelPalette.amber,
                     value: stats.bahtPerKm.map { String(format: "%.2f", $0 * progress) } ?? "–", label: "บาท/กม.")
            FuelChip(symbol: "calendar", tint: FuelPalette.coral,
                     value: thisMonth.map { String(format: "%.0f", $0.baht * progress) } ?? "–", label: "บาทเดือนนี้")
            FuelChip(symbol: "drop.halffull", tint: FuelPalette.mint,
                     value: thisMonth.map { String(format: "%.1f", $0.liters * progress) } ?? "–", label: "ลิตรเดือนนี้")
        }
    }

    // MARK: Charts

    private var efficiencyChart: some View {
        let points = Array(stats.series.suffix(12))
        let values = points.map(\.kmPerLiter)
        let low = max(0, (values.min() ?? 0) - 3)
        let high = (values.max() ?? 1) + 3
        return VStack(alignment: .leading, spacing: 10) {
            AppSectionTitle(title: "กม./ลิตร แต่ละถัง", detail: points.contains(where: \.fromTrips) ? "บางถังคิดจากระยะทริป" : nil)
            Chart {
                ForEach(points) { point in
                    let shown = low + (point.kmPerLiter - low) * progress
                    AreaMark(x: .value("วันที่", point.date), yStart: .value("ฐาน", low), yEnd: .value("กม./ลิตร", shown))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(LinearGradient(colors: [FuelPalette.mint.opacity(0.35), FuelPalette.mint.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("วันที่", point.date), y: .value("กม./ลิตร", shown))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                        .foregroundStyle(FuelPalette.mint)
                    PointMark(x: .value("วันที่", point.date), y: .value("กม./ลิตร", shown))
                        .symbolSize(point.id == points.last?.id ? 90 : 36)
                        .foregroundStyle(point.fromTrips ? FuelPalette.amber : .white)
                }
                if let overall = stats.overallKmPerLiter {
                    RuleMark(y: .value("เฉลี่ย", overall))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(.white.opacity(0.35 * progress))
                        .annotation(position: .top, alignment: .leading) {
                            Text(String(format: "เฉลี่ย %.1f", overall))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .opacity(progress)
                        }
                }
            }
            .chartYScale(domain: low ... high)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(.white.opacity(0.08))
                    AxisValueLabel()
                }
            }
            .frame(height: 180)
        }
        .padding(16)
        .background(FuelCard())
    }

    private var spendChart: some View {
        let peak = max(months.map(\.baht).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 10) {
            AppSectionTitle(title: "ค่าน้ำมันรายเดือน", detail: "6 เดือนล่าสุด")
            Chart(months) { month in
                BarMark(x: .value("เดือน", month.month, unit: .month), y: .value("บาท", month.baht * progress), width: .ratio(0.55))
                    .cornerRadius(8)
                    .foregroundStyle(month.id == months.last?.id ? AnyShapeStyle(FuelPalette.warm)
                                                                 : AnyShapeStyle(FuelPalette.amber.opacity(0.35)))
                    .annotation(position: .top) {
                        if month.baht > 0 {
                            Text(String(format: "%.0f", month.baht))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .opacity(progress)
                        }
                    }
            }
            .chartYScale(domain: 0 ... peak * 1.25)
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                }
            }
            .frame(height: 160)
        }
        .padding(16)
        .background(FuelCard())
    }
}

private enum FuelPalette {
    static let mint = Color(red: 0.42, green: 0.86, blue: 0.74)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.38)
    static let coral = Color(red: 1.0, green: 0.52, blue: 0.47)
    static let warm = LinearGradient(colors: [amber, coral], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// A soft dark card with a faint warm glow in the corner.
private struct FuelCard: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.12), Color(white: 0.07)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(alignment: .topTrailing) {
                Circle()
                    .fill(FuelPalette.amber.opacity(0.10))
                    .frame(width: 160, height: 160)
                    .blur(radius: 40)
                    .offset(x: 40, y: -50)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(.white.opacity(0.06), lineWidth: 0.5)
            }
    }
}

private struct FuelChip: View {
    let symbol: String
    let tint: Color
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FuelCard())
    }
}

/// A number that counts up as `value` animates.
private struct CountingNumber: View, Animatable {
    var value: Double
    let format: String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(String(format: format, value)).monospacedDigit()
    }
}
