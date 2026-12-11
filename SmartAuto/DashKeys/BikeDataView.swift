import SwiftUI
import UIKit

/// Tyres and the rest of what the dash shows, read through zt_keyd 3: the bike from above with
/// each tyre's pressure beside it, then odometer, trip, fuel, coolant and battery.
struct BikeDataView: View {
    @EnvironmentObject private var model: ZontesAppModel
    @ObservedObject private var store = BikeDataStore.shared
    @StateObject private var live = BikeDataLive()
    @AppStorage("tyreUnit") private var unitRaw = PressureUnit.psi.rawValue
    @AppStorage("tyreTargetFront") private var targetFront = TyrePosition.manualKPa
    @AppStorage("tyreTargetRear") private var targetRear = TyrePosition.manualKPa
    @State private var installed = HandlebarKeys.isInstalled

    private var unit: PressureUnit { PressureUnit(rawValue: unitRaw) ?? .psi }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    SourceLine(store: store, installed: installed, needsUpdate: live.needsUpdate, now: context.date)
                }
                TyreStage(style: model.vehicleStyle,
                          front: store.reading?.front, rear: store.reading?.rear,
                          targetFront: targetFront, targetRear: targetRear, unit: unit)
                if !installed || live.needsUpdate { setupCard }
                WarningLightsPanel(reading: store.reading)
                metrics
                targets
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle("ลมยางและข้อมูลรถ")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            installed = HandlebarKeys.isInstalled
            live.watch(installed)
        }
        .onDisappear { live.watch(false) }
    }

    // MARK: Sections

    private var setupCard: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AppRowIcon(symbol: "antenna.radiowaves.left.and.right")
                    Text(installed ? "อัปเดตตัวส่งข้อมูลบนจอ" : "อ่านข้อมูลจากจอรถ")
                        .font(.headline)
                }
                Text(installed
                     ? "ตัวส่งปุ่มบนจอเป็นรุ่นเก่า ยังไม่ส่งข้อมูลบางอย่าง เช่น ไฟเตือน อัปเดตครั้งเดียวในหน้าปุ่มแฮนด์ (ต่อ Wi-Fi รถและเปิดกุญแจไว้)"
                     : "ลมยาง เลขไมล์ และข้อมูลอื่นอ่านจากจอผ่านตัวส่งขนาดเล็กตัวเดียวกับปุ่มแฮนด์ อ่านอย่างเดียว ไม่แก้ไฟล์ของจอหรือธีม และถอนออกได้")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                NavigationLink {
                    HandlebarKeysView()
                } label: {
                    Text(installed ? "ไปอัปเดต" : "ติดตั้ง")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private var metrics: some View {
        let reading = store.reading
        return VStack(spacing: 12) {
            OdometerTile(odometer: reading?.odometerKm, trip: reading?.tripKm)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                GaugeTile(title: String(localized: "น้ำมัน"), symbol: "fuelpump.fill",
                          bars: reading?.fuelBars, count: BikeReading.fuelBarCount,
                          detail: reading?.rangeKm.map { String(localized: "วิ่งได้อีก \(String(describing: $0)) กม.") },
                          colour: { filled, bars in
                              bars == 0 ? .orange : (filled <= 1 ? .orange : AppTheme.accent)
                          })
                GaugeTile(title: String(localized: "อุณหภูมิน้ำ"), symbol: "thermometer.medium",
                          bars: reading?.coolantBars, count: BikeReading.coolantBarCount,
                          detail: reading?.coolantBars.map { $0 >= 8 ? String(localized: "ร้อนจัด") : ($0 == 7 ? String(localized: "ร้อน") : String(localized: "ปกติ")) },
                          colour: { index, bars in
                              bars >= 8 ? .red : (index >= 7 ? .red : (index == 6 ? .orange : .blue))
                          })
                ValueTile(title: String(localized: "แบตเตอรี่"), symbol: "minus.plus.batteryblock.fill",
                          value: reading?.batteryVolts.map { String(format: "%.1f", $0) }, unit: "V",
                          detail: reading?.batteryVolts.map(Self.batteryNote), tint: reading?.batteryVolts.map(Self.batteryColour))
                ValueTile(title: String(localized: "เช็คระยะอีก"), symbol: "wrench.and.screwdriver.fill",
                          value: reading?.serviceKm.map { $0.formatted() }, unit: String(localized: "กม."),
                          detail: nil, tint: nil)
            }
        }
    }

    private var targets: some View {
        AppPanel {
            VStack(alignment: .leading, spacing: 14) {
                AppSectionTitle(title: String(localized: "ลมยางที่แนะนำ"))
                Picker("หน่วย", selection: $unitRaw) {
                    ForEach(PressureUnit.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                TargetStepper(title: TyrePosition.front.title, kPa: $targetFront, unit: unit)
                Divider()
                TargetStepper(title: TyrePosition.rear.title, kPa: $targetRear, unit: unit)
                Text("ค่าเริ่มต้นตามคู่มือ 368G: หน้าและหลัง 230 kPa (33 psi) วัดตอนยางเย็น รุ่นอื่นดูที่คู่มือหรือป้ายที่ตัวรถ แอปเตือนเมื่อลมต่ำกว่า 90% หรือสูงกว่า 120% ของค่านี้")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if targetFront != TyrePosition.manualKPa || targetRear != TyrePosition.manualKPa {
                    Button("คืนค่าตามคู่มือ") {
                        targetFront = TyrePosition.manualKPa
                        targetRear = TyrePosition.manualKPa
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    static func batteryNote(_ volts: Double) -> String {
        if volts >= 13.2 { return String(localized: "กำลังชาร์จ") }
        if volts >= 12.4 { return String(localized: "ปกติ") }
        if volts >= 12.0 { return String(localized: "เริ่มอ่อน") }
        return String(localized: "อ่อน")
    }

    static func batteryColour(_ volts: Double) -> Color {
        if volts >= 12.4 { return .green }
        if volts >= 12.0 { return .orange }
        return .red
    }
}

/// Listens to the dash while the page is open, unless CarPlay already does.
@MainActor
final class BikeDataLive: ObservableObject {
    @Published private(set) var needsUpdate = false
    private var client: DashKeyClient?

    nonisolated init() {}

    func watch(_ on: Bool) {
        client?.stop()
        client = nil
        guard on else { return }
        let client = DashKeyClient()
        let feed = BikeDataFeed()
        client.onMessage = { [weak self] message in
            if case let .hello(version) = message { self?.needsUpdate = version < DashKeyClient.currentVersion }
            feed.receive(message)
        }
        client.start()
        self.client = client
    }
}

// MARK: - Where the numbers come from

private struct SourceLine: View {
    @ObservedObject var store: BikeDataStore
    let installed: Bool
    let needsUpdate: Bool
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isLive ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
                .overlay {
                    if isLive {
                        Circle().stroke(Color.green.opacity(0.4), lineWidth: 4).blur(radius: 1)
                    }
                }
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var isLive: Bool { store.isLive(at: now) }

    private var text: String {
        if isLive { return String(localized: "สดจากจอรถ") }
        if let updated = store.updated {
            let ago = RelativeDateTimeFormatter().localizedString(for: updated, relativeTo: now)
            return String(localized: "ค่าล่าสุดจากจอ \(ago) · ต่อ Wi-Fi รถเพื่ออัปเดต")
        }
        if !installed || needsUpdate { return String(localized: "ยังไม่มีข้อมูลจากจอ") }
        return String(localized: "ต่อ Wi-Fi ของรถและเปิดกุญแจ เพื่ออ่านข้อมูลจากจอ")
    }
}

// MARK: - The bike from above

/// The top-view picture with a callout per tyre. The picture and its tyre alert layers share
/// one 453 × 837 canvas, front up; the tyres sit on its centre line at these heights.
private struct TyreStage: View {
    let style: MotorStyle?
    let front: TyreReading?
    let rear: TyreReading?
    let targetFront: Int
    let targetRear: Int
    let unit: PressureUnit
    private static let canvas = CGSize(width: 453, height: 837)
    private static let frontY: CGFloat = 113 / 837
    private static let rearY: CGFloat = 666 / 837

    var body: some View {
        let frontStatus = TyreStatus(kPa: front?.kPa, target: targetFront)
        let rearStatus = TyreStatus(kPa: rear?.kPa, target: targetRear)
        GeometryReader { proxy in
            let height = proxy.size.height
            let bikeHeight = height - 24
            let bikeWidth = bikeHeight * Self.canvas.width / Self.canvas.height
            let centreX = proxy.size.width / 2
            let top: CGFloat = 12
            let frontPoint = CGPoint(x: centreX, y: top + bikeHeight * Self.frontY)
            let rearPoint = CGPoint(x: centreX, y: top + bikeHeight * Self.rearY)
            let calloutWidth = min(150, (proxy.size.width - bikeWidth * 0.55) / 2 - 4)

            ZStack(alignment: .topLeading) {
                // a soft floor under the bike
                Ellipse()
                    .fill(RadialGradient(colors: [AppTheme.accent.opacity(0.16), .clear],
                                         center: .center, startRadius: 4, endRadius: bikeWidth))
                    .frame(width: bikeWidth * 1.5, height: bikeHeight * 0.9)
                    .position(x: centreX, y: top + bikeHeight / 2)

                bike(width: bikeWidth, height: bikeHeight, frontStatus: frontStatus, rearStatus: rearStatus)
                    .position(x: centreX, y: top + bikeHeight / 2)

                Leader(from: CGPoint(x: calloutWidth + 6, y: frontPoint.y), to: frontPoint, colour: frontStatus.colour)
                Leader(from: CGPoint(x: proxy.size.width - calloutWidth - 6, y: rearPoint.y), to: rearPoint, colour: rearStatus.colour)

                TyreCallout(position: .front, reading: front, status: frontStatus, unit: unit)
                    .frame(width: calloutWidth)
                    .position(x: calloutWidth / 2, y: min(max(frontPoint.y, 82), height - 82))
                TyreCallout(position: .rear, reading: rear, status: rearStatus, unit: unit)
                    .frame(width: calloutWidth)
                    .position(x: proxy.size.width - calloutWidth / 2, y: min(max(rearPoint.y, 82), height - 82))
            }
        }
        .frame(height: 430)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.11), Color(white: 0.04)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.07), lineWidth: 0.5)
                }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func bike(width: CGFloat, height: CGFloat, frontStatus: TyreStatus, rearStatus: TyreStatus) -> some View {
        ZStack {
            if let url = style?.images?["top-view"] {
                VehicleArtwork(url: url, maxPixelSize: 900)
                alert(style?.images?["pressure-front-alert"], on: frontStatus.needsAttention)
                alert(style?.images?["pressure-rear-alert"], on: rearStatus.needsAttention)
            } else {
                TopViewOutline()
                    .stroke(Color.white.opacity(0.35), lineWidth: 1.5)
                    .padding(.horizontal, width * 0.18)
            }
            wheelGlow(at: CGPoint(x: width / 2, y: height * Self.frontY), status: frontStatus)
            wheelGlow(at: CGPoint(x: width / 2, y: height * Self.rearY), status: rearStatus)
        }
        .frame(width: width, height: height)
    }

    /// The model's own red outline of the tyre, pulsing, while that tyre needs air (or has too much).
    @ViewBuilder
    private func alert(_ url: URL?, on: Bool) -> some View {
        if on, let url { TyreAlertLayer(url: url) }
    }

    /// A dot on the tyre in its status colour, so the callout's line ends somewhere.
    private func wheelGlow(at point: CGPoint, status: TyreStatus) -> some View {
        Circle()
            .fill(status.colour)
            .frame(width: 9, height: 9)
            .shadow(color: status.colour.opacity(0.9), radius: 6)
            .position(point)
            .accessibilityHidden(true)
    }
}

/// An alert layer: nothing until loaded (no placeholder over the bike), then a slow pulse.
private struct TyreAlertLayer: View {
    let url: URL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var bright = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .opacity(reduceMotion || bright ? 1 : 0.35)
                    .onAppear {
                        guard !reduceMotion else { return }
                        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bright = true }
                    }
            }
        }
        .accessibilityHidden(true)
        .task(id: url) {
            image = try? await VehicleArtworkStore.shared.image(url: url, maxPixelSize: 900)
        }
    }
}

private struct Leader: View {
    let from: CGPoint
    let to: CGPoint
    let colour: Color

    var body: some View {
        Path { path in
            path.move(to: from)
            path.addLine(to: to)
        }
        .stroke(colour.opacity(0.55), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
        .accessibilityHidden(true)
    }
}

private struct TyreCallout: View {
    let position: TyrePosition
    let reading: TyreReading?
    let status: TyreStatus
    let unit: PressureUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(position.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(reading.map { unit.format($0.kPa) } ?? "--")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(unit.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Image(systemName: "thermometer.medium")
                Text(reading.map { "\($0.celsius)°C" } ?? "--")
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(status.title)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(status.colour)
                .background(status.colour.opacity(0.15), in: Capsule())
            if let reading, Date().timeIntervalSince(reading.seen) > 3600 {
                Text(RelativeDateTimeFormatter().localizedString(for: reading.seen, relativeTo: Date()))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(status.needsAttention ? status.colour.opacity(0.7) : .white.opacity(0.08), lineWidth: status.needsAttention ? 1.2 : 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(position.title)
        .accessibilityValue(reading.map { "\(unit.format($0.kPa)) \(unit.title), \($0.celsius) องศา, \(status.title)" } ?? status.title)
    }
}

/// A plain bike-from-above outline for when no colour (and so no picture) is chosen.
private struct TopViewOutline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height, x = rect.minX, y = rect.minY
        let tyreW = w * 0.16
        path.addRoundedRect(in: CGRect(x: x + (w - tyreW) / 2, y: y + h * 0.01, width: tyreW, height: h * 0.25),
                            cornerSize: CGSize(width: tyreW / 2, height: tyreW / 2))
        path.addRoundedRect(in: CGRect(x: x + (w - tyreW * 1.2) / 2, y: y + h * 0.67, width: tyreW * 1.2, height: h * 0.26),
                            cornerSize: CGSize(width: tyreW * 0.6, height: tyreW * 0.6))
        path.addRoundedRect(in: CGRect(x: x + w * 0.22, y: y + h * 0.2, width: w * 0.56, height: h * 0.6),
                            cornerSize: CGSize(width: w * 0.2, height: w * 0.2))
        path.move(to: CGPoint(x: x, y: y + h * 0.35))
        path.addLine(to: CGPoint(x: x + w, y: y + h * 0.35))
        return path
    }
}

extension TyreStatus {
    var colour: Color {
        switch self {
        case .waiting: .secondary
        case .normal: .green
        case .low, .high: .orange
        case .veryLow: .red
        }
    }
}

// MARK: - Warning lights

/// The dash's warning lights as it shows them now, with the ECO/Sport letter.
private struct WarningLightsPanel: View {
    let reading: BikeReading?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Text("ไฟเตือนบนจอ").font(.headline)
                Spacer(minLength: 8)
                if let mode = reading?.ridingMode { ModeChip(mode: mode) }
            }
            summary
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 14) {
                ForEach(DashLight.allCases) { light in
                    LightTile(light: light, on: reading?.isOn(light))
                }
            }
            Text("ไฟ ABS และ TCS ติดตอนเปิดกุญแจแล้วดับเมื่อรถวิ่งเกิน 5 กม./ชม. ไฟ TCS ติดค้างเมื่อปิดระบบ TCS")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
    }

    @ViewBuilder
    private var summary: some View {
        if let reading, reading.lights != nil {
            let warnings = reading.warnings
            if warnings.isEmpty {
                Label("ไม่มีไฟเตือน", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Label(String(localized: "มีไฟเตือน \(String(describing: warnings.count)) ดวง: \(warnings.map(\.title).joined(separator: ", "))"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(warnings.contains { $0.severity == .critical } ? Color.red : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Label(reading == nil ? String(localized: "ต่อ Wi-Fi ของรถเพื่อดูไฟเตือน") : String(localized: "อัปเดตตัวส่งบนจอเพื่อดูไฟเตือน"),
                  systemImage: "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ModeChip: View {
    let mode: RidingMode

    var body: some View {
        HStack(spacing: 6) {
            Text(mode.letter)
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.black)
                .frame(width: 22, height: 22)
                .background(mode == .eco ? Color.green : Color.white, in: Circle())
            Text(mode.title)
                .font(.caption.weight(.semibold))
        }
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.08), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode.title)
    }
}

private struct LightTile: View {
    let light: DashLight
    let on: Bool?

    var body: some View {
        VStack(spacing: 6) {
            glyph
                .foregroundStyle(isOn ? colour : Color.white.opacity(0.22))
                .shadow(color: isOn ? colour.opacity(0.8) : .clear, radius: 6)
                .frame(width: 48, height: 40)
                .background(isOn ? colour.opacity(0.16) : Color.white.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(light.title)
                .font(.caption2.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Color.primary : Color.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(light.title)
        .accessibilityValue(on == nil ? String(localized: "ไม่ทราบ") : (isOn ? String(localized: "ติด") : String(localized: "ดับ")))
    }

    private var isOn: Bool { on == true }

    private var colour: Color {
        switch light.severity {
        case .critical: .red
        case .caution: .orange
        case .info: .blue
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch light {
        case .engine: Image(systemName: Self.symbol("engine.combustion.fill", or: "exclamationmark.triangle.fill")).font(.system(size: 20, weight: .semibold))
        case .abs: TextGlyph(text: "ABS")
        case .tcs: TextGlyph(text: "TCS")
        case .rearABSOff: TextGlyph(text: "ABS", struck: true)
        case .overheat: Image(systemName: "thermometer.sun.fill").font(.system(size: 20, weight: .semibold))
        case .lowFuel: Image(systemName: "fuelpump.fill").font(.system(size: 19, weight: .semibold))
        case .service: Image(systemName: "wrench.fill").font(.system(size: 18, weight: .semibold))
        case .highBeam: Image(systemName: Self.symbol("headlight.high.beam.fill", or: "light.max")).font(.system(size: 19, weight: .semibold))
        }
    }

    /// A newer symbol where this iOS has it.
    private static func symbol(_ name: String, or fallback: String) -> String {
        UIImage(systemName: name) == nil ? fallback : name
    }
}

/// ABS / TCS the way dashboards letter them: in a ring, struck through when switched off.
private struct TextGlyph: View {
    let text: String
    var struck = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .overlay { Capsule().stroke(lineWidth: 1.6) }
            .overlay {
                if struck {
                    Rectangle().frame(height: 1.6).rotationEffect(.degrees(-25))
                }
            }
    }
}

// MARK: - Tiles

private struct OdometerTile: View {
    let odometer: Double?
    let trip: Double?

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label("เลขไมล์", systemImage: "speedometer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(odometer.map { Int($0).formatted() } ?? "--")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("กม.").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text("ทริป")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(trip.map { String(format: "%.1f กม.", $0) } ?? "--")
                    .font(.headline.monospacedDigit())
            }
        }
        .padding(16)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct GaugeTile: View {
    let title: String
    let symbol: String
    let bars: Int?
    let count: Int
    let detail: String?
    /// The colour of bar `index` (1-based) when `bars` are lit.
    let colour: (_ index: Int, _ bars: Int) -> Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 3) {
                ForEach(1 ... count, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(lit(index) ? colour(index, bars ?? 0) : Color.white.opacity(0.08))
                        .frame(height: 8 + CGFloat(index) * 1.5)
                }
            }
            .frame(height: 20, alignment: .bottom)
            Text(detail ?? (bars == nil ? "--" : ""))
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(bars.map { "\($0) / \(count)" + (detail.map { ", \($0)" } ?? "") } ?? "--")
    }

    private func lit(_ index: Int) -> Bool {
        guard let bars else { return false }
        return index <= bars
    }
}

private struct ValueTile: View {
    let title: String
    let symbol: String
    let value: String?
    let unit: String
    let detail: String?
    let tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "--")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if value != nil {
                    Text(unit).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            Text(detail ?? " ")
                .font(.footnote.weight(.medium))
                .foregroundStyle(tint ?? .secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct TargetStepper: View {
    let title: String
    @Binding var kPa: Int
    let unit: PressureUnit

    var body: some View {
        Stepper(value: $kPa, in: 150 ... 330, step: 5) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                Text("\(unit.format(kPa)) \(unit.title)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A one-line summary for the home screen: odometer and both tyres; opens BikeDataView.
struct BikeDataStrip: View {
    @ObservedObject private var store = BikeDataStore.shared
    @AppStorage("tyreUnit") private var unitRaw = PressureUnit.psi.rawValue
    @AppStorage("tyreTargetFront") private var targetFront = TyrePosition.manualKPa
    @AppStorage("tyreTargetRear") private var targetRear = TyrePosition.manualKPa
    let open: () -> Void

    var body: some View {
        if let reading = store.reading {
            let unit = PressureUnit(rawValue: unitRaw) ?? .psi
            let front = TyreStatus(kPa: reading.front?.kPa, target: targetFront)
            let rear = TyreStatus(kPa: reading.rear?.kPa, target: targetRear)
            Button(action: open) {
                HStack(spacing: 12) {
                    Label(reading.odometerKm.map { "\(Int($0).formatted()) กม." } ?? "--", systemImage: "speedometer")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !reading.warnings.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(reading.warnings.contains { $0.severity == .critical } ? Color.red : Color.orange)
                            .accessibilityLabel("มีไฟเตือน")
                    }
                    HStack(spacing: 6) {
                        Circle().fill(worst(front, rear).colour).frame(width: 7, height: 7)
                        Text(tyres(reading, unit: unit))
                            .font(.subheadline.monospacedDigit())
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("ลมยางและข้อมูลรถ")
        }
    }

    private func tyres(_ reading: BikeReading, unit: PressureUnit) -> String {
        let front = reading.front.map { unit.format($0.kPa) } ?? "--"
        let rear = reading.rear.map { unit.format($0.kPa) } ?? "--"
        return "\(front) · \(rear) \(unit.title)"
    }

    private func worst(_ a: TyreStatus, _ b: TyreStatus) -> TyreStatus {
        for status in [TyreStatus.veryLow, .low, .high, .normal] where a == status || b == status { return status }
        return .waiting
    }
}
