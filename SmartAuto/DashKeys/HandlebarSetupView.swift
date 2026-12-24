import SwiftUI
import UIKit

/// The set-up, button test and removal of the handlebar buttons, in the manner of iOS's own
/// set-up screens: one picture that shows what is happening, one sentence, one button.
struct HandlebarSetupView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: model.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.steps)
        .interactiveDismissDisabled(model.isWorking)
        .keepsScreenOn("keys")
        .onAppear { model.start() }
        .onDisappear { model.close() }
        .onChange(of: model.phase) { phase in
            switch phase {
            case .backedUp, .tryIt, .removed:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed, .unsupported, .closed:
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
        case .intro: String(localized: "ใช้ปุ่มแฮนด์คุม CarPlay (BETA)")
        case .preparing: String(localized: "กำลังเตรียมจอ")
        case .backedUp: String(localized: "สำรองข้อมูลแล้ว")
        case .installing: String(localized: "กำลังติดตั้ง")
        case .tryIt: model.lesson?.asking?.title ?? String(localized: "ลองกดปุ่มที่แฮนด์")
        case .unsupported: String(localized: "ซอฟต์แวร์จอรุ่นใหม่")
        case .closed: String(localized: "จอรุ่นนี้ยังไม่รองรับ")
        case .failed: String(localized: "ไม่สำเร็จ")
        case .removing: String(localized: "กำลังคืนค่าเดิม")
        case .removed: String(localized: "คืนค่าเดิมแล้ว")
        }
    }

    private var message: String {
        switch model.phase {
        case .chooseModel:
            String(localized: "เลือกให้ตรงกับรถของคุณ")
        case .intro:
            model.dashModel?.pad == .joystick
                ? String(localized: "จอย OK คุม CarPlay")
                : String(localized: "MOD เลื่อน · SET เลือก")
        case .preparing, .installing, .removing:
            String(localized: "เปิดกุญแจค้างไว้")
        case .backedUp:
            String(localized: "ยังไม่มีอะไรเปลี่ยนบนจอ")
        case .tryIt:
            tryItMessage
        case .unsupported:
            String(localized: "ยังไม่ได้ติดตั้ง ส่งข้อมูลจอให้ทีมเพื่อรองรับ")
        case .closed:
            closedMessage
        case let .failed(reason):
            reason
        case .removed:
            String(localized: "จอกลับเป็นเหมือนเดิม")
        }
    }

    private var closedMessage: String {
        switch model.portCheck {
        case .idle: String(localized: "กดส่งผลตรวจให้ทีม เพื่อหาทางรองรับรุ่นนี้")
        case .working: String(localized: "กำลังส่งผลตรวจ")
        case .sent: String(localized: "ส่งผลตรวจแล้ว ขอบคุณ")
        case .kept: String(localized: "ไม่มีอินเทอร์เน็ต จะส่งให้เองภายหลัง")
        }
    }

    private var tryItMessage: String {
        switch model.link {
        case .connected(.ready):
            guard model.checksJoystick, let version = model.dashVersion else {
                return String(localized: "กดปุ่มที่แฮนด์")
            }
            guard version >= 8 else { return String(localized: "อัปเดตตัวส่งบนจอก่อน") }
            if let lesson = model.lesson, lesson.asking != nil {
                if let same = model.sameAs { return String(localized: "สัญญาณซ้ำกับ \(same.title)") }
                return String(localized: "\(lesson.step) จาก \(JoystickWays.asked.count)")
            }
            switch model.keyCheck {
            case .idle:
                return JoystickWays.saved.isComplete
                    ? String(localized: "จำทิศจอยครบแล้ว")
                    : String(localized: "บางทิศยังอ่านไม่ได้ ส่งผลตรวจให้ทีม")
            case .working: return String(localized: "กำลังส่งผลตรวจ")
            case .sent: return String(localized: "ส่งผลตรวจแล้ว ขอบคุณ")
            case .kept: return String(localized: "ไม่มีอินเทอร์เน็ต จะส่งให้เองภายหลัง")
            }
        case .connected(.unsupported):
            return String(localized: "ซอฟต์แวร์จอไม่รองรับ")
        case .connected:
            return String(localized: "รอหน้าปัดเปิด")
        case .connecting, .offline:
            return String(localized: "กำลังต่อกับจอ")
        }
    }

    // MARK: Below the words

    @ViewBuilder
    private var detail: some View {
        switch model.phase {
        case .chooseModel:
            DashModelList(selected: model.dashModel) { model.choose($0) }
        case .intro:
            VStack(alignment: .leading, spacing: 18) {
                FactRow(symbol: "externaldrive", title: String(localized: "สำรองข้อมูลก่อนติดตั้ง"),
                        detail: String(localized: "ในจอและในแอป"))
                FactRow(symbol: "paintpalette", title: String(localized: "ธีมจอเดิมอยู่ครบ"),
                        detail: String(localized: "ไม่แก้ไฟล์ของจอ"))
                FactRow(symbol: "arrow.uturn.backward", title: String(localized: "คืนค่าเดิมได้ทุกเมื่อ"),
                        detail: String(localized: "ในหน้าปุ่มแฮนด์"))
            }
            .frame(maxWidth: 340, alignment: .leading)
        case .preparing, .installing, .removing:
            StepList(steps: model.steps)
        case .backedUp:
            if let backup = model.backup { BackupCard(backup: backup) }
        case .tryIt:
            VStack(spacing: 10) {
                ButtonLegend(buttons: model.dashModel?.pad.buttons ?? HandlebarKey.Button.classic,
                             lastKey: model.lastKey, presses: model.presses)
                if let raw = model.unknownRaw {
                    // a switch the app cannot name yet: the code is what the team needs to add it
                    Text(String(localized: "ปุ่มนี้ยังไม่รองรับ (\(String(format: "%02X", raw)))"))
                        .font(.footnote)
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
            case .intro:
                Button("ดำเนินการต่อ") { model.prepare() }
                    .buttonStyle(VehicleActionStyle())
                Text("ต่อ Wi-Fi รถก่อนเริ่ม")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            case .preparing, .installing, .removing:
                Color.clear.frame(height: 52)   // keeps the words where they are
            case .backedUp:
                Button("ติดตั้ง") { model.install() }
                    .buttonStyle(VehicleActionStyle())
                Button("ไม่ใช่ตอนนี้") { dismiss() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .tryIt where model.lesson?.asking != nil:
                Button("ข้ามทิศนี้") { model.skipWay() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .tryIt where model.checksJoystick && model.dashCanWatch:
                if model.dashReadsJoystick && model.keyCheck != .working {
                    Button("ตั้งทิศจอยใหม่") { model.teachJoystick() }
                        .buttonStyle(SetupSecondaryButtonStyle())
                }
                switch model.keyCheck {
                case .idle, .kept:
                    Button("ส่งผลตรวจให้ทีม") { model.sendKeyCheck() }
                        .buttonStyle(VehicleActionStyle())
                    Button("เสร็จสิ้น") { dismiss() }
                        .buttonStyle(SetupSecondaryButtonStyle())
                case .working:
                    ProgressView().frame(height: 52)
                case .sent:
                    Button("เสร็จสิ้น") { dismiss() }
                        .buttonStyle(VehicleActionStyle())
                }
            case .tryIt, .removed:
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(VehicleActionStyle())
            case .unsupported:
                if let dash = model.dashModel {
                    Button("ส่งข้อมูลจอ") { surveyModel = dash }
                        .buttonStyle(VehicleActionStyle())
                    Button("ปิด") { dismiss() }
                        .buttonStyle(SetupSecondaryButtonStyle())
                } else {
                    Button("ปิด") { dismiss() }
                        .buttonStyle(VehicleActionStyle())
                }
            case .closed:
                switch model.portCheck {
                case .idle, .kept:
                    Button("ส่งผลตรวจให้ทีม") { model.sendPortCheck() }
                        .buttonStyle(VehicleActionStyle())
                    Button("ปิด") { dismiss() }
                        .buttonStyle(SetupSecondaryButtonStyle())
                case .working:
                    ProgressView().frame(height: 52)
                case .sent:
                    Button("ปิด") { dismiss() }
                        .buttonStyle(VehicleActionStyle())
                }
            case .failed:
                Button("ลองอีกครั้ง") { model.tryAgain() }
                    .buttonStyle(VehicleActionStyle())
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
            case .intro:
                HandlebarDemo(model: model.dashModel)
                    .transition(.opacity)
            case .preparing, .installing, .removing:
                WorkRing(progress: model.progress, symbol: symbol(for: model.activeStep?.id))
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            case .backedUp, .removed:
                DoneMark()
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            case .tryIt:
                LiveSwitch(model: model.dashModel, lastKey: model.lastKey, presses: model.presses)
                    .transition(.opacity)
            case .unsupported, .closed, .failed:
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

/// The left handlebar switch drawn, for when the model is not known: SET above MOD (and OK on
/// the ETC joystick). With the model, HandlebarPicture shows the real one.
struct HandlebarSwitch: View {
    var lit: HandlebarKey.Button?
    var showsOK = false

    var body: some View {
        RoundedRectangle(cornerRadius: 30, style: .continuous)
            .fill(AppTheme.surface)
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
                    Keycap(label: "SET", lit: lit == .set)
                    Keycap(label: "MOD", lit: lit == .mod)
                    if showsOK { Keycap(label: "OK", lit: lit == .ok) }
                }
            }
            .accessibilityHidden(true)
    }
}

private struct Keycap: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let lit: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(lit ? AppTheme.accent : Color(white: 0.2))
            .frame(width: 80, height: 48)
            .overlay(
                Text(label)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(lit ? Color.black : Color.white)
            )
            .scaleEffect(lit && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: lit)
    }
}

/// The intro: the rider's buttons pressed in turn (MOD, MOD, SET; or OK), each with what it does.
private struct HandlebarDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var model: DashModel?
    private static let beat = 0.75
    private static let modSet: [(HandlebarKey.Button?, String)] = [
        (nil, ""), (.mod, String(localized: "ถัดไป")), (nil, ""), (.mod, String(localized: "ถัดไป")),
        (nil, ""), (.set, String(localized: "เลือก")), (nil, ""), (nil, ""),
    ]
    private static let joystick: [(HandlebarKey.Button?, String)] = [
        (nil, ""), (.ok, String(localized: "เลือก")), (nil, ""), (nil, ""),
    ]
    @State private var start = Date()

    private var script: [(HandlebarKey.Button?, String)] {
        model?.pad == .joystick ? Self.joystick : Self.modSet
    }

    var body: some View {
        if let photo = HandlebarPhoto(model: model) {
            if reduceMotion {
                HandlebarPicture(photo: photo)
            } else {
                TimelineView(.periodic(from: start, by: Self.beat)) { context in
                    let index = Int(context.date.timeIntervalSince(start) / Self.beat) % script.count
                    let (button, caption) = script[index]
                    VStack(spacing: 8) {
                        HandlebarPicture(photo: photo, lit: button)
                            .frame(maxHeight: .infinity)
                        Text(caption.isEmpty ? " " : caption)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                            .opacity(button == nil ? 0 : 1)
                            .animation(.easeOut(duration: 0.2), value: index)
                    }
                }
            }
        } else if reduceMotion {
            HandlebarSwitch()
        } else {
            // no model chosen: the drawn switch
            TimelineView(.periodic(from: start, by: Self.beat)) { context in
                let index = Int(context.date.timeIntervalSince(start) / Self.beat) % script.count
                let (button, caption) = script[index]
                HStack(spacing: 18) {
                    HandlebarSwitch(lit: button)
                    Text(caption)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 56, alignment: .leading)
                        .opacity(button == nil ? 0 : 1)
                        .offset(y: button == .mod ? 31 : -31)
                        .animation(.easeOut(duration: 0.2), value: index)
                }
                .offset(x: 28)
            }
        }
    }
}

/// The button test: the switch lights with every real press, briefly.
private struct LiveSwitch: View {
    var model: DashModel?
    let lastKey: HandlebarKey?
    let presses: Int
    @State private var lit: HandlebarKey.Button?

    var body: some View {
        Group {
            if let photo = HandlebarPhoto(model: model) {
                HandlebarPicture(photo: photo, lit: lit)
            } else {
                // no model chosen: the drawn switch, with OK once one is pressed
                HandlebarSwitch(lit: lit, showsOK: lastKey?.button == .ok)
                    .scaleEffect(0.86)
            }
        }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: progress)
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.white)
                .id(symbol)
                .transition(.asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity),
                                        removal: .opacity))
        }
        .frame(width: 150, height: 150)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: symbol)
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
            row(symbol: "gauge.medium", place: String(localized: "ในจอ"))
            Divider()
            HStack(spacing: 12) {
                row(symbol: "iphone", place: String(localized: "ในแอป"))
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

    private func row(symbol: String, place: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(place).font(.subheadline.weight(.semibold))
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(AppTheme.accent)
        }
    }
}

/// What each button does, as the rider set it; the row of the last press marked.
struct ButtonLegend: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The buttons this bike has (the V1 switch has no OK).
    var buttons: [HandlebarKey.Button] = HandlebarKey.Button.classic
    var lastKey: HandlebarKey?
    var presses = 0
    /// Bumped by the settings screen after a change, to read the mapping again.
    var revision = 0

    private struct Row: Hashable {
        let button: HandlebarKey.Button
        let gesture: HandlebarGesture
    }

    private var rows: [Row] {
        // a press of a button not listed (the model was not known) still shows
        var shown: [HandlebarKey.Button] = buttons
        if let pressed = lastKey?.button, !shown.contains(pressed) { shown.append(pressed) }
        return shown.flatMap { button in
            HandlebarGesture.allCases.compactMap { gesture -> Row? in
                // a gesture left unused is not worth a row, except SET held: say why it is off
                let action = HandlebarMapping.action(button, gesture)
                if action == .none && !(button == .set && gesture == .long) { return nil }
                // the joystick held does what a push does: one row for both
                if button.isDirection && gesture == .long && action == HandlebarMapping.action(button, .short) {
                    return nil
                }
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
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: presses)
            }
        }
        .id(revision)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .frame(maxWidth: 360)
    }

    private func isLast(_ row: Row) -> Bool {
        guard let lastKey, lastKey.button == row.button else { return false }
        let gesture: HandlebarGesture = lastKey.press == .long ? .long : .short
        if row.gesture == gesture { return true }
        // a held joystick lights its push row when held has no row of its own
        return gesture == .long && row.gesture == .short && !rows.contains(Row(button: row.button, gesture: .long))
    }

    static func name(_ button: HandlebarKey.Button, _ gesture: HandlebarGesture) -> String {
        // a push of the joystick reads as just its way
        if button.isDirection && gesture == .short { return button.title }
        return "\(button.title) \(gesture.title)"
    }
}

// MARK: - Buttons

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

/// The Thai line-up, each with its picture and what the reports so far say of its dash.
struct DashModelList: View {
    var selected: DashModel?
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
                Text(dash.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
