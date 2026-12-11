import SwiftUI
import UIKit

/// The set-up, button test and removal of the handlebar buttons, in the manner of iOS's own
/// set-up screens: one picture that shows what is happening, one sentence, one button.
struct HandlebarSetupView: View {
    @StateObject private var model: HandlebarKeysSetup
    @Environment(\.dismiss) private var dismiss
    @State private var surveyModel: DashModel?

    init(entry: HandlebarSetupEntry) {
        _model = StateObject(wrappedValue: HandlebarKeysSetup(entry: entry))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if !model.isWorking && model.phase != .tryIt {
                    Button("ยกเลิก") { dismiss() }
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(height: 44)

            if model.phase == .chooseModel {
                Spacer(minLength: 0).frame(maxHeight: 8)
            } else {
                Spacer(minLength: 8)
                SetupHero(model: model)
                    .frame(height: 220)
            }

            VStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 24)
            .padding(.horizontal, 8)
            .id(model.phase)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))

            detail
                .padding(.top, 24)

            if model.phase != .chooseModel { Spacer(minLength: 16) }
            buttons
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.background.ignoresSafeArea())
        .animation(.spring(response: 0.5, dampingFraction: 0.88), value: model.phase)
        .animation(.easeInOut(duration: 0.25), value: model.steps)
        .interactiveDismissDisabled(model.isWorking)
        .onAppear { model.start() }
        .onDisappear { model.close() }
        .onChange(of: model.phase) { phase in
            switch phase {
            case .backedUp, .tryIt, .removed:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed, .unsupported:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            default:
                break
            }
        }
        .onChange(of: model.presses) { _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        .fullScreenCover(item: $surveyModel) { DashSurveyView(model: $0) }
        .preferredColorScheme(.dark)
    }

    // MARK: Words

    private var title: String {
        switch model.phase {
        case .chooseModel: String(localized: "รถของคุณรุ่นไหน")
        case .notYet: String(localized: "\(model.dashModel?.id ?? "") ยังไม่รองรับ")
        case .intro: String(localized: "ใช้ปุ่มแฮนด์คุม CarPlay (BETA)")
        case .preparing: String(localized: "กำลังเตรียมจอ")
        case .backedUp: String(localized: "สำรองข้อมูลแล้ว")
        case .installing: String(localized: "กำลังติดตั้ง")
        case .tryIt: String(localized: "ลองกดปุ่มที่แฮนด์")
        case .unsupported: String(localized: "จอรุ่นนี้ยังไม่รองรับ")
        case .failed: String(localized: "ไม่สำเร็จ")
        case .removing: String(localized: "กำลังคืนค่าเดิม")
        case .removed: String(localized: "คืนค่าเดิมแล้ว")
        }
    }

    private var message: String {
        switch model.phase {
        case .chooseModel:
            String(localized: "ตัวส่งปุ่มทำมาสำหรับจอแต่ละรุ่น เลือกให้ตรงกับรถของคุณ")
        case .notYet:
            model.chosenIsCollected
                ? String(localized: "ทีมได้ข้อมูลจอรุ่นนี้แล้วและกำลังทำตัวติดตั้งให้ ตอนนี้จึงยังไม่ติดตั้งอะไรลงจอ")
                : String(localized: "ยังไม่มีตัวส่งปุ่มสำหรับจอรุ่นนี้ จึงจะไม่ติดตั้งอะไรลงจอ ช่วยเก็บข้อมูลจอส่งให้ทีม แล้วทีมจะทำให้รุ่นของคุณ")
        case .intro:
            String(localized: "MOD เลื่อนไปรายการถัดไป SET เลือก บน CarPlay ที่ขึ้นจอรถ")
        case .preparing, .installing, .removing:
            String(localized: "เปิดกุญแจค้างไว้และถือ iPhone ไว้ใกล้รถ")
        case .backedUp:
            String(localized: "บันทึกสภาพจอก่อนติดตั้งไว้แล้ว ตอนนี้ยังไม่มีอะไรเปลี่ยนบนจอ")
        case .tryIt:
            tryItMessage
        case .unsupported:
            String(localized: "ซอฟต์แวร์ในจอนี้ไม่ตรงกับที่ทดสอบไว้ จึงไม่ได้ติดตั้งอะไรลงจอ")
        case let .failed(reason):
            reason
        case .removed:
            model.notes.isEmpty
                ? String(localized: "ลบตัวส่งปุ่มออกจากจอแล้ว ธีมและไฟล์ระบบตรงกับตอนก่อนติดตั้ง")
                : String(localized: "ลบตัวส่งปุ่มออกจากจอแล้ว มีไฟล์ระบบที่ต่างจากตอนสำรอง ซึ่งไม่ได้เกิดจากตัวส่งปุ่ม")
        }
    }

    private var tryItMessage: String {
        switch model.link {
        case .connected(.ready):
            return String(localized: "ปุ่มที่กดจะสว่างขึ้นที่นี่")
        case .connected(.unsupported):
            return String(localized: "จอไม่ได้อ่านปุ่มอยู่ ซอฟต์แวร์จออาจถูกอัปเดต")
        case .connected:
            return String(localized: "รอหน้าปัดเปิดเสร็จ")
        case .connecting, .offline:
            return String(localized: "กำลังต่อกับจอ ต้องต่อ Wi-Fi ของรถอยู่")
        }
    }

    // MARK: Below the words

    @ViewBuilder
    private var detail: some View {
        switch model.phase {
        case .chooseModel:
            DashModelList(selected: model.dashModel, collected: model.collectedModels) { model.choose($0) }
        case .notYet:
            EmptyView()
        case .intro:
            VStack(alignment: .leading, spacing: 18) {
                FactRow(symbol: "externaldrive", title: String(localized: "สำรองข้อมูลก่อนติดตั้ง"),
                        detail: String(localized: "เก็บไว้ทั้งในจอและในแอป"))
                FactRow(symbol: "paintpalette", title: String(localized: "ธีมจอเดิมอยู่ครบ"),
                        detail: String(localized: "เพิ่มไฟล์เล็ก ๆ 2 ไฟล์ ไม่แก้ไฟล์ของจอ"))
                FactRow(symbol: "arrow.uturn.backward", title: String(localized: "คืนค่าเดิมได้ทุกเมื่อ"),
                        detail: String(localized: "จากหน้าปุ่มแฮนด์ในแอป"))
            }
            .frame(maxWidth: 340, alignment: .leading)
        case .preparing, .installing, .removing:
            StepList(steps: model.steps)
        case .backedUp:
            if let backup = model.backup { BackupCard(backup: backup) }
        case .tryIt:
            ButtonLegend(lastKey: model.lastKey, presses: model.presses)
        case .removed where !model.notes.isEmpty:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.notes, id: \.self) { note in
                    Text(note.kind == .gone
                         ? String(localized: "หายไปแล้ว: \(note.path)")
                         : String(localized: "เปลี่ยนไป: \(note.path)"))
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        case .failed:
            StepList(steps: model.steps)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var buttons: some View {
        VStack(spacing: 4) {
            switch model.phase {
            case .chooseModel:
                EmptyView()
            case .notYet:
                if model.chosenIsCollected {
                    Button("ปิด") { dismiss() }
                        .buttonStyle(SetupButtonStyle())
                } else {
                    Button("เก็บข้อมูลจอ") { surveyModel = model.dashModel }
                        .buttonStyle(SetupButtonStyle())
                }
                Button("เลือกรุ่นอื่น") { model.chooseAgain() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .intro:
                Button("ดำเนินการต่อ") { model.prepare() }
                    .buttonStyle(SetupButtonStyle())
                Text("ต่อ Wi-Fi ของรถก่อนเริ่ม ใช้เวลาไม่ถึงนาที")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            case .preparing, .installing, .removing:
                Color.clear.frame(height: 52)   // keeps the words where they are
            case .backedUp:
                Button("ติดตั้ง") { model.install() }
                    .buttonStyle(SetupButtonStyle())
                Button("ไม่ใช่ตอนนี้") { dismiss() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .tryIt, .removed:
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(SetupButtonStyle())
            case .unsupported:
                Button("ปิด") { dismiss() }
                    .buttonStyle(SetupButtonStyle())
            case .failed:
                Button("ลองอีกครั้ง") { model.tryAgain() }
                    .buttonStyle(SetupButtonStyle())
                Button("ปิด") { dismiss() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            }
        }
    }
}

// MARK: - The picture

/// One picture per phase: the switch on the handlebar, a ring that follows the work, a tick.
private struct SetupHero: View {
    @ObservedObject var model: HandlebarKeysSetup

    var body: some View {
        ZStack {
            switch model.phase {
            case .chooseModel:
                EmptyView()
            case .notYet:
                Image(systemName: "wrench.and.screwdriver")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(AppTheme.accent)
                    .transition(.opacity)
            case .intro:
                HandlebarDemo()
                    .transition(.opacity)
            case .preparing, .installing, .removing:
                WorkRing(progress: model.progress, symbol: symbol(for: model.activeStep?.id))
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            case .backedUp, .removed:
                DoneMark()
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            case .tryIt:
                LiveSwitch(lastKey: model.lastKey, presses: model.presses)
                    .transition(.opacity)
            case .unsupported, .failed:
                ProblemMark()
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
    }

    private func symbol(for step: String?) -> String {
        switch step {
        case "connect": "wifi"
        case "upload": "arrow.up"
        case "check": "magnifyingglass"
        case "backup": "externaldrive"
        case "install": "arrow.down.to.line"
        case "remove": "arrow.uturn.backward"
        case "verify": "checklist"
        default: "ellipsis"
        }
    }
}

/// The left handlebar switch: MOD above SET (and OK on the V2 pad).
struct HandlebarSwitch: View {
    var lit: HandlebarKey.Button?
    var showsOK = false

    var body: some View {
        RoundedRectangle(cornerRadius: 30, style: .continuous)
            .fill(Color(white: 0.12))
            .overlay(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .stroke(.white.opacity(0.07), lineWidth: 1)
            )
            .frame(width: 124, height: showsOK ? 236 : 176)
            .background {
                // the handlebar, leaving the picture on the left (outside the layout)
                Capsule()
                    .fill(Color(white: 0.09))
                    .frame(width: 300, height: 28)
                    .offset(x: -110)
            }
            .overlay {
                VStack(spacing: 14) {
                    Keycap(label: "MOD", lit: lit == .mod)
                    Keycap(label: "SET", lit: lit == .set)
                    if showsOK { Keycap(label: "OK", lit: lit == .ok) }
                }
            }
            .accessibilityHidden(true)
    }
}

private struct Keycap: View {
    let label: String
    let lit: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(lit ? AppTheme.accent : Color(white: 0.19))
            .frame(width: 80, height: 48)
            .overlay(
                Text(label)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(lit ? Color.black : Color.white.opacity(0.8))
            )
            .scaleEffect(lit ? 0.93 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.62), value: lit)
    }
}

/// The intro: MOD, MOD, SET pressed in turn, each with what it does.
private struct HandlebarDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let beat = 0.75
    private static let script: [(HandlebarKey.Button?, String)] = [
        (nil, ""), (.mod, String(localized: "ถัดไป")), (nil, ""), (.mod, String(localized: "ถัดไป")),
        (nil, ""), (.set, String(localized: "เลือก")), (nil, ""), (nil, ""),
    ]
    @State private var start = Date()

    var body: some View {
        if reduceMotion {
            HandlebarSwitch()
        } else {
            TimelineView(.periodic(from: start, by: Self.beat)) { context in
                let index = Int(context.date.timeIntervalSince(start) / Self.beat) % Self.script.count
                let (button, caption) = Self.script[index]
                HStack(spacing: 18) {
                    HandlebarSwitch(lit: button)
                    Text(caption)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 56, alignment: .leading)
                        .opacity(button == nil ? 0 : 1)
                        .offset(y: button == .set ? 31 : -31)
                        .animation(.easeOut(duration: 0.2), value: index)
                }
                .offset(x: 28)
            }
        }
    }
}

/// The button test: the switch lights with every real press, briefly.
private struct LiveSwitch: View {
    let lastKey: HandlebarKey?
    let presses: Int
    @State private var lit: HandlebarKey.Button?

    var body: some View {
        HandlebarSwitch(lit: lit, showsOK: lastKey?.button == .ok)
            .scaleEffect(0.86)
            .onChange(of: presses) { _ in
                let pressed = lastKey?.button
                lit = pressed
                let held = lastKey?.press == .long
                DispatchQueue.main.asyncAfter(deadline: .now() + (held ? 0.6 : 0.3)) {
                    if lit == pressed { lit = nil }
                }
            }
    }
}

/// Progress of the work, with what is being done in the middle.
struct WorkRing: View {
    let progress: Double
    let symbol: String

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(0.08), lineWidth: 7)
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.4), value: progress)
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.white)
                .id(symbol)
                .transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity),
                                        removal: .opacity))
        }
        .frame(width: 150, height: 150)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: symbol)
    }
}

/// A full ring and a tick that draws itself.
struct DoneMark: View {
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .stroke(AppTheme.accent, lineWidth: 7)
            Checkmark()
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                .frame(width: 66, height: 66)
        }
        .frame(width: 150, height: 150)
        .onAppear {
            if reduceMotion {
                drawn = true
            } else {
                withAnimation(.easeOut(duration: 0.45).delay(0.15)) { drawn = true }
            }
        }
    }
}

private struct Checkmark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.12, y: rect.minY + rect.height * 0.54))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.40, y: rect.minY + rect.height * 0.80))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.90, y: rect.minY + rect.height * 0.22))
        return path
    }
}

struct ProblemMark: View {
    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.orange.opacity(0.9), lineWidth: 7)
            Image(systemName: "exclamationmark")
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(Color.orange)
        }
        .frame(width: 150, height: 150)
    }
}

// MARK: - Below the picture

struct FactRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What is being done, iOS "setting up" style: waiting, working, done.
struct StepList: View {
    let steps: [HandlebarKeysSetup.Step]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(steps) { step in
                HStack(spacing: 12) {
                    icon(step.state)
                        .frame(width: 22, height: 22)
                    Text(step.title)
                        .font(.subheadline)
                        .foregroundStyle(step.state == .waiting ? .secondary : .primary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: 300, alignment: .leading)
    }

    @ViewBuilder
    private func icon(_ state: HandlebarKeysSetup.StepState) -> some View {
        switch state {
        case .waiting:
            Circle().stroke(.white.opacity(0.2), lineWidth: 1.5).padding(2)
        case .running:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(AppTheme.accent)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(Color.orange)
        }
    }
}

private struct BackupCard: View {
    let backup: HandlebarKeysSetup.Backup

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(symbol: "gauge.medium", place: String(localized: "ในจอ"), detail: "/data/bootbak/ztkeyd")
            Divider()
            HStack(spacing: 12) {
                row(symbol: "iphone", place: String(localized: "ในแอป"),
                    detail: String(localized: "ไฟล์ระบบ \(backup.entries) รายการ"))
                Spacer()
                ShareLink(item: backup.fileURL) {
                    Text("ดูไฟล์").font(.subheadline.weight(.semibold))
                }
            }
        }
        .padding(16)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .frame(maxWidth: 360)
    }

    private func row(symbol: String, place: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(place).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// What each button does, as the rider set it; the row of the last press marked.
struct ButtonLegend: View {
    var lastKey: HandlebarKey?
    var presses = 0
    /// Bumped by the settings screen after a change, to read the mapping again.
    var revision = 0

    private struct Row: Hashable {
        let button: HandlebarKey.Button
        let gesture: HandlebarGesture
    }

    private var rows: [Row] {
        HandlebarKey.Button.allCases.flatMap { button in
            HandlebarGesture.allCases.compactMap { gesture -> Row? in
                // a gesture left unused is not worth a row, except SET held: say why it is off
                let action = HandlebarMapping.action(button, gesture)
                if action == .none && !(button == .set && gesture == .long) { return nil }
                return Row(button: button, gesture: gesture)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                let action = HandlebarMapping.action(row.button, row.gesture)
                if index > 0 { Divider().padding(.leading, 16) }
                HStack {
                    Text(Self.name(row.button, row.gesture))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(action == .none && row.button == .set && row.gesture == .long
                         ? String(localized: "ไม่ใช้ — จอจะเข้าเมนูตั้งค่า")
                         : action.title)
                        .font(.subheadline)
                        .foregroundStyle(action == .none ? .secondary : .primary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(isLast(row) ? AppTheme.accent.opacity(0.16) : .clear)
                .animation(.easeOut(duration: 0.2), value: presses)
            }
        }
        .id(revision)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .frame(maxWidth: 360)
    }

    private func isLast(_ row: Row) -> Bool {
        guard let lastKey, lastKey.button == row.button else { return false }
        return lastKey.press == .long ? row.gesture == .long : row.gesture == .short
    }

    static func name(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> String {
        let label = button == .ok ? String(localized: "OK (V2)") : button.rawValue
        return "\(label) \(gesture.title)"
    }
}

// MARK: - Buttons

struct SetupButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.black : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(isEnabled ? AppTheme.accent : AppTheme.surface,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SetupSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17))
            .foregroundStyle(AppTheme.accent)
            .frame(maxWidth: .infinity, minHeight: 44)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

// MARK: - Which bike

/// The Thai line-up, each with its picture; models the installer cannot do yet say so.
struct DashModelList: View {
    var selected: DashModel?
    /// Models whose dash data the team has (DashModel.reportKey).
    var collected: Set<String>?
    let choose: (DashModel) -> Void
    private static let pictures: [String: URL] = Dictionary(
        ThaiMotorCatalog.bundledCategories().compactMap { category in category.styles.first.map { (category.name, $0.imageURL) } },
        uniquingKeysWith: { first, _ in first }
    )

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(DashModel.all) { dash in
                    Button { choose(dash) } label: { row(dash) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func row(_ dash: DashModel) -> some View {
        HStack(spacing: 14) {
            Group {
                if let url = Self.pictures[dash.id] {
                    VehicleArtwork(url: url, maxPixelSize: 240)
                } else {
                    Image(systemName: "motorcycle")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 72, height: 60)

            VStack(alignment: .leading, spacing: 3) {
                Text("ZONTES \(dash.id)")
                    .font(.headline)
                if !dash.supported, collected?.contains(dash.reportKey) == true {
                    Text("ยังไม่รองรับ · ทีมได้ข้อมูลจอแล้ว กำลังทำ")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !dash.supported {
                    Text("ยังไม่รองรับ · ช่วยเก็บข้อมูลจอได้")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !dash.detail.isEmpty {
                    Text(dash.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: selected == dash ? "checkmark.circle.fill" : "chevron.right")
                .foregroundStyle(selected == dash ? AppTheme.accent : .secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
