import AppIntents
import SwiftUI
import WidgetKit

@main
struct SmartAutoWidgets: WidgetBundle {
    var body: some Widget {
        VehicleWidget()
        CarPlayRemoteWidget()
        DashRemoteWidget()
        SeatControl()
        LockControl()
        UnlockControl()
        FuelLidControl()
    }
}

// MARK: - Home Screen and Lock Screen

struct VehicleEntry: TimelineEntry {
    let date: Date
    let status: VehicleWidgetStatus?
}

struct VehicleProvider: TimelineProvider {
    func placeholder(in context: Context) -> VehicleEntry {
        VehicleEntry(date: Date(), status: VehicleWidgetStatus(name: "ZONTES", locked: true, voltage: 12.6))
    }

    func getSnapshot(in context: Context, completion: @escaping (VehicleEntry) -> Void) {
        completion(VehicleEntry(date: Date(), status: VehicleWidgetStatus.load() ?? placeholder(in: context).status))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VehicleEntry>) -> Void) {
        // The app reloads the widget whenever the vehicle reports; this only refreshes "updated".
        let entry = VehicleEntry(date: Date(), status: VehicleWidgetStatus.load())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

struct VehicleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: VehicleWidgetStatus.widgetKind, provider: VehicleProvider()) { entry in
            VehicleWidgetView(entry: entry)
        }
        .configurationDisplayName("รถของฉัน")
        .description("สถานะล็อก แบตเตอรี่ และปุ่มสั่งรถ")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

private enum WidgetPalette {
    static let mint = Color(red: 0.42, green: 0.86, blue: 0.74)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.38)
    static let coral = Color(red: 1.0, green: 0.48, blue: 0.45)
    static let background = LinearGradient(
        colors: [Color(red: 0.10, green: 0.12, blue: 0.16), Color(red: 0.05, green: 0.06, blue: 0.09)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct VehicleWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    let entry: VehicleEntry

    private var status: VehicleWidgetStatus? { entry.status }
    private var homeForeground: Color {
        showsBackground && renderingMode == .fullColor ? .white : .primary
    }

    var body: some View {
        content
            .containerBackground(for: .widget) {
                if family == .systemSmall || family == .systemMedium { WidgetPalette.background } else { Color.clear }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            Button(intent: OpenSeatIntent()) {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: VehicleAction.seat.symbol).font(.title3)
                }
            }
            .buttonStyle(.plain)
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(lockText, systemImage: lockSymbol).font(.headline).widgetAccentable()
                Text(batteryText).font(.caption)
                Text(status?.name ?? "Smart Auto").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 14) {
                summary
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ActionButton(action: .lock, intent: LockVehicleIntent())
                        ActionButton(action: .unlock, intent: UnlockVehicleIntent())
                    }
                    HStack(spacing: 8) {
                        ActionButton(action: .seat, intent: OpenSeatIntent())
                        ActionButton(action: .fuelLid, intent: OpenFuelLidIntent())
                    }
                }
            }
            .foregroundStyle(homeForeground)
        default:
            VStack(alignment: .leading, spacing: 8) {
                summary
                HStack(spacing: 8) {
                    if status?.locked == true {
                        ActionButton(action: .unlock, intent: UnlockVehicleIntent())
                    } else {
                        ActionButton(action: .lock, intent: LockVehicleIntent())
                    }
                    ActionButton(action: .seat, intent: OpenSeatIntent())
                }
            }
            .foregroundStyle(homeForeground)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(status?.name.isEmpty == false ? status!.name : "Smart Auto")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 6) {
                Image(systemName: lockSymbol)
                    .foregroundStyle(status?.locked == false ? WidgetPalette.amber : WidgetPalette.mint)
                Text(lockText).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            }
            HStack(spacing: 6) {
                Image(systemName: status?.isBatteryLow == true ? "battery.25" : "battery.75")
                    .foregroundStyle(status?.isBatteryLow == true ? WidgetPalette.coral : WidgetPalette.mint)
                Text(batteryText).font(.subheadline.monospacedDigit())
            }
            if let status {
                Group {
                    if status.connected {
                        Text("เชื่อมต่ออยู่")
                    } else {
                        Text("อัปเดต \(status.updated, style: .relative)ที่แล้ว")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lockText: String {
        switch status?.locked {
        case true?: return String(localized: "ล็อกอยู่")
        case false?: return String(localized: "ปลดล็อก")
        case nil: return status == nil ? String(localized: "ยังไม่เชื่อมรถ") : String(localized: "ไม่ทราบสถานะ")
        }
    }

    private var lockSymbol: String { status?.locked == false ? "lock.open.fill" : "lock.fill" }

    private var batteryText: String {
        status?.voltage.map { String(format: "%.1f V", $0) } ?? String(localized: "แบต --")
    }
}

private struct ActionButton<Intent: AppIntent>: View {
    let action: VehicleAction
    let intent: Intent

    var body: some View {
        Button(intent: intent) {
            Image(systemName: action.symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
    }
}

// MARK: - Control Center, Lock Screen controls and the Action button

struct SeatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.nextradeveloper.smartauto.control.seat") {
            ControlWidgetButton(action: OpenSeatIntent()) {
                Label(VehicleAction.seat.title, systemImage: VehicleAction.seat.symbol)
            }
        }
        .displayName("เปิดเบาะ")
        .description("เปิดเบาะรถผ่าน Bluetooth")
    }
}

struct LockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.nextradeveloper.smartauto.control.lock") {
            ControlWidgetButton(action: LockVehicleIntent()) {
                Label(VehicleAction.lock.title, systemImage: VehicleAction.lock.symbol)
            }
        }
        .displayName("ล็อกรถ")
        .description("ล็อกรถผ่าน Bluetooth")
    }
}

struct UnlockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.nextradeveloper.smartauto.control.unlock") {
            ControlWidgetButton(action: UnlockVehicleIntent()) {
                Label(VehicleAction.unlock.title, systemImage: VehicleAction.unlock.symbol)
            }
        }
        .displayName("ปลดล็อกรถ")
        .description("ปลดล็อกรถผ่าน Bluetooth")
    }
}

struct FuelLidControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.nextradeveloper.smartauto.control.fuel") {
            ControlWidgetButton(action: OpenFuelLidIntent()) {
                Label(VehicleAction.fuelLid.title, systemImage: VehicleAction.fuelLid.symbol)
            }
        }
        .displayName("เปิดฝาถังน้ำมัน")
        .description("เปิดฝาถังน้ำมันผ่าน Bluetooth")
    }
}
