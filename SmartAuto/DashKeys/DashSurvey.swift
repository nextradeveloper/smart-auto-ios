import Foundation
import SwiftUI
import UIKit

/// Which parts of a dashboard program to copy off the dash: everything but its big picture and
/// theme data. The stock 368G Launcher is 128 MB, 125 MB of it .rodata (the theme); its code,
/// symbols and tables, all zt_keyd needs studied for a new model, are under 3 MB.
struct LauncherPieces: Equatable {
    struct Section: Equatable {
        let name: String
        let type: UInt32
        let offset: UInt64
        let size: UInt64
    }

    static let blockSize = 65_536
    /// A section this big is pictures and fonts, not code.
    static let bulkSection: UInt64 = 4 * 1024 * 1024

    let fileSize: UInt64
    let sections: [Section]
    /// The byte ranges to copy, in file order.
    let ranges: [Range<UInt64>]

    var total: UInt64 { ranges.reduce(0) { $0 + UInt64($1.count) } }

    /// The 64 KiB blocks that hold `ranges`.
    var blocks: [Int] {
        var set = Set<Int>()
        for range in ranges where !range.isEmpty {
            let first = Int(range.lowerBound / UInt64(Self.blockSize))
            let last = Int((range.upperBound - 1) / UInt64(Self.blockSize))
            set.formUnion(first ... last)
        }
        return set.sorted()
    }

    /// The ELF header's place for the section table: (offset, entry size, count, names index).
    static func sectionTable(header: Data) -> (offset: UInt64, entrySize: Int, count: Int, names: Int)? {
        // 64-bit, little endian
        guard header.count >= 64, header.prefix(4) == Data([0x7F, 0x45, 0x4C, 0x46]),
              header[header.startIndex + 4] == 2, header[header.startIndex + 5] == 1 else { return nil }
        let offset = header.le(UInt64.self, at: 0x28)
        let entrySize = Int(header.le(UInt16.self, at: 0x3A))
        let count = Int(header.le(UInt16.self, at: 0x3C))
        let names = Int(header.le(UInt16.self, at: 0x3E))
        guard entrySize >= 64, count > 0, names < count else { return nil }
        return (offset, entrySize, count, names)
    }

    /// Plans the copy from the section table and the section names.
    static func plan(fileSize: UInt64, table: Data, entrySize: Int, count: Int, nameTable: Data) -> LauncherPieces {
        var sections: [Section] = []
        for index in 0..<count {
            let base = index * entrySize
            guard base + 64 <= table.count else { break }
            let nameOffset = Int(table.le(UInt32.self, at: base))
            sections.append(Section(
                name: nameTable.cString(at: nameOffset),
                type: table.le(UInt32.self, at: base + 4),
                offset: table.le(UInt64.self, at: base + 0x18),
                size: table.le(UInt64.self, at: base + 0x20)
            ))
        }
        let nobits: UInt32 = 8
        let skipped = sections
            .filter { $0.type != nobits && $0.size >= bulkSection && $0.offset < fileSize }
            .map { $0.offset ..< ($0.offset + min(fileSize - $0.offset, $0.size)) }
            .sorted { $0.lowerBound < $1.lowerBound }
        var ranges: [Range<UInt64>] = []
        var cursor: UInt64 = 0
        for skip in skipped where skip.lowerBound >= cursor {
            if skip.lowerBound > cursor { ranges.append(cursor ..< skip.lowerBound) }
            cursor = skip.upperBound
        }
        if cursor < fileSize { ranges.append(cursor ..< fileSize) }
        return LauncherPieces(fileSize: fileSize, sections: sections, ranges: ranges)
    }
}

private extension Data {
    func le<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var value: T = 0
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset + size <= count else { return 0 }
        for k in 0..<size { value |= T(self[startIndex + offset + k]) << (8 * k) }
        return value
    }

    func cString(at offset: Int) -> String {
        guard offset >= 0, offset < count else { return "" }
        let start = startIndex + offset
        let end = self[start...].firstIndex(of: 0) ?? endIndex
        return String(decoding: self[start..<end], as: UTF8.self)
    }
}

/// Collects what is needed to make the handlebar buttons work on another model, read-only:
/// the dash's system details and its dashboard program without the theme, packed into one
/// file and sent to our Supabase, one per model and Launcher version.
@MainActor
final class DashSurvey: ObservableObject {
    enum Phase: Equatable {
        case intro
        case working
        /// In Supabase: the team has this model's dash now.
        case sent
        /// An identical model and Launcher report is already on file.
        case alreadyHave
        /// Collected, but the phone had no internet: kept, and sent later from Settings.
        case kept
        case failed(String)
    }

    @Published private(set) var phase: Phase = .intro
    @Published private(set) var steps: [HandlebarKeysSetup.Step] = []
    @Published private(set) var progress: Double = 0

    let model: DashModel
    private var task: Task<Void, Never>?
    /// The report once packed, so trying again only sends it.
    private var packed: URL?
    @Published private(set) var diagnostic: DashDiagnostics?

    nonisolated init(model: DashModel) {
        self.model = model
    }

    /// Only software release information. Exclude hostname, serial numbers and network settings.
    private nonisolated static let commands: [String] = [
        "uname -m -r",
        "grep -E '^(NAME|VERSION|VERSION_ID|ID)=' /etc/os-release 2>/dev/null",
        "busybox 2>&1 | head -n 2",
    ]

    func start() {
        task?.cancel()
        phase = .working
        if let packed {
            if !FileManager.default.fileExists(atPath: packed.path) {
                self.packed = nil
                phase = .alreadyHave
                return
            }
            send(packed)
            return
        }
        diagnostic = nil
        progress = 0
        steps = [
            .init(id: "connect", title: String(localized: "เชื่อมต่อจอ")),
            .init(id: "info", title: String(localized: "อ่านข้อมูลระบบของจอ")),
            .init(id: "program", title: String(localized: "อ่านโปรแกรมหน้าปัด (ไม่รวมรูปธีม)")),
            .init(id: "pack", title: String(localized: "รวมเป็นไฟล์เดียว")),
            .init(id: "send", title: String(localized: "ส่งให้ทีม Smart Auto")),
        ]
        let model = model
        let generation = BikeDataStore.shared.generation
        task = Task { [weak self] in
            guard let self else { return }
            let observation = DashReportObservation(model: model)
            defer { observation.stop() }
            do {
                let shell = try await HandlebarKeysSetup.connectToDash(operation: "survey", model: model,
                                                                      generation: generation, observation: observation) {
                    self.mark("connect", $0)
                }
                defer { shell.close() }
                self.progress = 0.05
                let variant = try await self.step("info") {
                    let output = try shell.run(DashVariant.checksumCommand, timeout: 60).output
                    guard let variant = DashVariant(model: model, output: output) else {
                        throw SetupError(String(localized: "อ่านเวอร์ชันซอฟต์แวร์จอไม่ได้ ลองอีกครั้ง"))
                    }
                    return variant
                }
                guard generation == BikeDataStore.shared.generation else { throw CancellationError() }
                BikeDataStore.shared.remember(variant)
                let check = BikeDataStore.shared.compatibility(of: variant)?.rawValue ?? "unknown"
                observation.report.launcherMD5 = variant.checksum
                observation.report.lastCheck = check
                EventLog.record("DASH_SETUP", "survey model=\(model.reportKey) launcher=\(variant.checksum.prefix(12)) check=\(check)")
                let key = DashReports.fullKey(variant)
                if let pending = DashReports.pending().first(where: { $0.key == key }) {
                    self.packed = pending.file
                    self.send(pending.file)
                    return
                }
                let have = try? await DashReports.collected()
                try Task.checkCancellation()
                if have?.contains(key) == true {
                    self.phase = .alreadyHave
                    return
                }
                let info = try await self.step("info") { try Self.systemInfo(shell) }
                self.progress = 0.12
                let program = try await self.step("program") {
                    let program = try Self.program(shell) { fraction in
                        Task { @MainActor [weak self] in self?.progress = 0.12 + 0.8 * fraction }
                    }
                    guard let pieces = program.pieces, !program.bytes.isEmpty,
                          program.bytes.count == pieces.total else {
                        throw SetupError(String(localized: "อ่านโปรแกรมหน้าปัดไม่ครบ ส่งเฉพาะผลตรวจให้ทีมได้"))
                    }
                    return program
                }
                guard generation == BikeDataStore.shared.generation else { throw CancellationError() }
                let report = observation.report
                let file = try await self.step("pack") {
                    try Self.pack(variant: variant, check: check, info: info, program: program, report: report)
                }
                shell.close()   // the dash is done with; sending may need the phone off its Wi-Fi
                self.packed = file
                self.progress = 0.95
                self.send(file)
                return
            } catch {
                guard !Task.isCancelled else { return }
                if error is CancellationError {
                    self.phase = .failed(String(localized: "มีการเปลี่ยนรถ กรุณาปิดแล้วเริ่มใหม่"))
                    return
                }
                if observation.report.senderState == "connecting" && observation.report.senderIssue == nil {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
                guard !Task.isCancelled else { return }
                observation.report.failedStep = self.steps.first { $0.state == .failed }?.id ?? "collect"
                observation.report.failure = DashDiagnostics.reason(error)
                self.diagnostic = observation.report
                self.phase = .failed(observation.report.guidance(for: error))
            }
        }
    }

    /// The rider can send a small diagnostic even when the dashboard program was unavailable.
    func sendDiagnostic() {
        guard let report = diagnostic, case .failed = phase else { return }
        phase = .working
        steps = [.init(id: "send", title: String(localized: "ส่งผลตรวจให้ทีม Smart Auto"))]
        task = Task {
            do {
                let file = try await HandlebarKeysSetup.offMain {
                    try Self.archive(key: report.diagnosticKey, report: report) { _ in }
                }
                try Task.checkCancellation()
                packed = file
                send(file)
            } catch {
                if !Task.isCancelled { phase = .failed(String(localized: "บันทึกผลตรวจไม่ได้ ตรวจพื้นที่ว่างใน iPhone")) }
            }
        }
    }

    /// Sends the packed report. Without internet it stays on the phone for later.
    private func send(_ file: URL) {
        let model = model
        task = Task { [weak self] in
            guard let self else { return }
            self.mark("send", .running)
            do {
                let outcome = try await DashReports.upload(file, model: model)
                try? FileManager.default.removeItem(at: file)
                self.packed = nil
                self.mark("send", .done)
                self.progress = 1
                self.phase = outcome == .sent ? .sent : .alreadyHave
            } catch {
                guard !Task.isCancelled else { return }
                self.mark("send", .failed)
                self.phase = .kept
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func step<T>(_ id: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        mark(id, .running)
        do {
            let value = try await HandlebarKeysSetup.offMain(body)
            try Task.checkCancellation()
            mark(id, .done)
            return value
        } catch {
            let reason = DashDiagnostics.reason(error)
            EventLog.record("DASH_SETUP", "survey model=\(model.reportKey) failed=\(id) reason=\(reason)")
            mark(id, .failed)
            throw error
        }
    }

    private func mark(_ id: String, _ state: HandlebarKeysSetup.StepState) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].state = state
    }

    // MARK: Off the main thread

    private struct Program {
        let pieces: LauncherPieces?
        let bytes: Data
        let note: String
    }

    private nonisolated static func systemInfo(_ shell: ClusterShell) throws -> String {
        var report = ""
        for command in commands {
            let result = try shell.run(command, timeout: 60)
            report += "$ \(command)\n\(result.output)\n[exit \(result.status)]\n\n"
        }
        return report
    }

    private nonisolated static func program(_ shell: ClusterShell, progress: @escaping (Double) -> Void) throws -> Program {
        let path = "/usr/bin/Launcher"
        let listing = try shell.run("ls -l \(path)", timeout: 20)
        let fields = listing.output.split(separator: " ", omittingEmptySubsequences: true)
        guard listing.status == 0, fields.count > 4, let size = UInt64(fields[4]), size > 64, size <= UInt64(Int.max) else {
            return Program(pieces: nil, bytes: Data(), note: "no \(path)")
        }
        let header = try shell.read(path, block: 0, count: 1)
        guard let table = LauncherPieces.sectionTable(header: header) else {
            return Program(pieces: nil, bytes: Data(), note: "\(path) is not a 64-bit ELF file")
        }
        let invalid = SetupError(String(localized: "ข้อมูลส่วนประกอบของโปรแกรมหน้าปัดไม่ครบ"))
        let tableSize = UInt64(table.entrySize * table.count)
        guard tableSize <= 4 * 1024 * 1024, table.offset <= size, tableSize <= size - table.offset else {
            throw invalid
        }
        var cache: [Int: Data] = [0: header]
        func bytes(_ range: Range<UInt64>) throws -> Data {
            guard range.upperBound <= size else { throw invalid }
            guard !range.isEmpty else { return Data() }
            let first = Int(range.lowerBound / UInt64(LauncherPieces.blockSize))
            let last = Int((max(range.upperBound, range.lowerBound + 1) - 1) / UInt64(LauncherPieces.blockSize))
            var out = Data()
            for block in first ... last {
                if cache[block] == nil { cache[block] = try shell.read(path, block: block, count: 1) }
                guard let data = cache[block],
                      data.count == min(UInt64(LauncherPieces.blockSize), size - UInt64(block * LauncherPieces.blockSize))
                else { throw invalid }
                out.append(data)
            }
            let skip = Int(range.lowerBound - UInt64(first * LauncherPieces.blockSize))
            return out.subdata(in: skip ..< min(out.count, skip + range.count))
        }
        let tableBytes = try bytes(table.offset ..< table.offset + tableSize)
        let namesEntry = table.names * table.entrySize
        let namesOffset = tableBytes.le(UInt64.self, at: namesEntry + 0x18)
        let namesSize = tableBytes.le(UInt64.self, at: namesEntry + 0x20)
        guard namesOffset <= size, namesSize <= size - namesOffset, namesSize <= 1 << 20 else { throw invalid }
        let names = try bytes(namesOffset ..< namesOffset + namesSize)
        let plan = LauncherPieces.plan(fileSize: size, table: tableBytes, entrySize: table.entrySize,
                                       count: table.count, nameTable: names)
        guard plan.total <= 24 * 1024 * 1024 else {
            return Program(pieces: plan, bytes: Data(), note: "program parts too big to copy (\(plan.total) bytes)")
        }
        // runs of up to 4 blocks per read
        let needed = plan.blocks.filter { cache[$0] == nil }
        var index = 0
        while index < needed.count {
            var run = 1
            while run < 4, index + run < needed.count, needed[index + run] == needed[index] + run { run += 1 }
            let data = try shell.read(path, block: needed[index], count: run)
            for k in 0..<run {
                let start = k * LauncherPieces.blockSize
                guard start < data.count else { break }
                cache[needed[index] + k] = data.subdata(in: start ..< min(data.count, start + LauncherPieces.blockSize))
            }
            index += run
            progress(Double(index) / Double(max(1, needed.count)))
        }
        var out = Data()
        for range in plan.ranges { out.append(try bytes(range)) }
        return Program(pieces: plan, bytes: out, note: "ok")
    }

    nonisolated static func archive(key: String, report: DashDiagnostics, directory: URL = DashReports.folder,
                                    write: (URL) throws -> Void) throws -> URL {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let name = "dash-\(key)-\(stamp.string(from: Date()))"
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = temp.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try report.data().write(to: folder.appendingPathComponent("diagnostics.json"), options: .atomic)
        try write(folder)
        return try zip(folder: folder, destination: directory.appendingPathComponent(name + ".zip"))
    }

    private nonisolated static func pack(variant: DashVariant, check: String, info: String, program: Program,
                                         report: DashDiagnostics) throws -> URL {
        try archive(key: DashReports.fullKey(variant), report: report) { folder in
            try writeProgram(variant: variant, check: check, info: info, program: program, report: report, folder: folder)
        }
    }

    private nonisolated static func writeProgram(variant: DashVariant, check: String, info: String, program: Program,
                                                report: DashDiagnostics, folder: URL) throws {
        let details = "launcherMD5 \(variant.checksum)\nsender \(DashKeyClient.currentVersion)\nlastCheck \(check)"
        try ("model \(variant.model.id)\napp \(report.app) (\(report.build))\n\(details)\n\n" + info)
            .write(to: folder.appendingPathComponent("info.txt"), atomically: true, encoding: .utf8)
        var manifest: [String: Any] = ["path": "/usr/bin/Launcher", "note": program.note]
        if let pieces = program.pieces {
            manifest["fileSize"] = pieces.fileSize
            manifest["ranges"] = pieces.ranges.map { [$0.lowerBound, UInt64($0.count)] }
            manifest["sections"] = pieces.sections.map { ["name": $0.name, "type": $0.type, "offset": $0.offset, "size": $0.size] }
            manifest["partsMD5"] = ClusterShell.md5(program.bytes)
        }
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appendingPathComponent("launcher.json"))
        if !program.bytes.isEmpty {
            try program.bytes.write(to: folder.appendingPathComponent("launcher.parts"))
        }
    }

    private nonisolated static func zip(folder: URL, destination: URL) throws -> URL {
        var zipped: URL?
        var copyError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zip in
            do {
                try Data(contentsOf: zip, options: .mappedIfSafe).write(to: destination, options: .atomic)
                zipped = destination
            } catch {
                copyError = error
            }
        }
        if let error = (coordinationError as Error?) ?? copyError { throw error }
        guard let zipped else { throw SetupError(String(localized: "รวมไฟล์ไม่สำเร็จ")) }
        return zipped
    }
}

/// Settings › Handlebar buttons, for a model the buttons do not work on yet: collect the dash's
/// details for the developers. Same look as the installer.
struct DashSurveyView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var survey: DashSurvey
    @Environment(\.dismiss) private var dismiss

    init(model: DashModel) {
        _survey = StateObject(wrappedValue: DashSurvey(model: model))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if survey.phase != .working {
                    Button("ปิด") { dismiss() }.foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(height: 44)

            GeometryReader { space in
                ScrollView {
                    VStack(spacing: 18) {
                        hero.frame(height: 170)
                        Text(title)
                            .font(.title.bold())
                            .multilineTextAlignment(.center)
                        if survey.phase == .intro || survey.phase == .working {
                            HandlebarTip(text: message)
                        } else {
                            Text(message)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        detail
                    }
                    .frame(maxWidth: .infinity, minHeight: space.size.height)
                }
            }
            buttons
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.vehicleBackdrop.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: survey.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: survey.steps)
        .interactiveDismissDisabled(survey.phase == .working)
        .onDisappear { survey.cancel() }
        .onChange(of: survey.phase) { phase in
            switch phase {
            case .sent, .alreadyHave: UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed, .kept: UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var hero: some View {
        switch survey.phase {
        case .intro:
            if let pad = HandlebarPad(model: survey.model) {
                HandlebarIllustration(pad: pad, lit: nil)
            } else {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 72, weight: .light))
                    .foregroundStyle(AppTheme.accent)
            }
        case .working:
            WorkRing(progress: survey.progress, symbol: "arrow.down.doc")
        case .sent, .alreadyHave:
            DoneMark()
        case .kept:
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(AppTheme.accent)
        case .failed:
            ProblemMark()
        }
    }

    private var title: String {
        switch survey.phase {
        case .intro: String(localized: "ช่วยเก็บข้อมูลจอ \(survey.model.id)")
        case .working: survey.diagnostic == nil ? String(localized: "กำลังเก็บและส่งข้อมูล") : String(localized: "กำลังส่งผลตรวจ")
        case .sent: survey.diagnostic == nil ? String(localized: "ส่งข้อมูลแล้ว ขอบคุณ") : String(localized: "ส่งผลตรวจแล้ว")
        case .alreadyHave: survey.diagnostic == nil ? String(localized: "มีข้อมูลจอเวอร์ชันนี้แล้ว") : String(localized: "ทีมมีผลตรวจนี้แล้ว")
        case .kept: String(localized: "เก็บข้อมูลไว้ในเครื่องแล้ว")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch survey.phase {
        case .intro:
            String(localized: "เปิดจอรถไว้ แล้วแตะเก็บและส่งด้านล่าง ไม่ต้องกดปุ่มที่แฮนด์")
        case .working:
            survey.diagnostic == nil ? String(localized: "เปิดจอรถไว้จนอ่านข้อมูลเสร็จ") : String(localized: "ส่งเฉพาะผลตรวจการเชื่อมต่อ")
        case .sent:
            survey.diagnostic == nil ? String(localized: "ทีมได้รับข้อมูลสำหรับตรวจสอบแล้ว") : String(localized: "ทีมได้รับผลตรวจแล้ว ยังไม่ได้ส่งโปรแกรมหน้าปัด")
        case .alreadyHave:
            String(localized: "ไม่ต้องส่งข้อมูลซ้ำ")
        case .kept:
            String(localized: "แอปจะลองส่งให้อัตโนมัติเมื่อกลับเข้าแอปและมีอินเทอร์เน็ต")
        case let .failed(reason):
            reason
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch survey.phase {
        case .intro:
            VStack(alignment: .leading, spacing: 18) {
                FactRow(symbol: "eye", title: String(localized: "อ่านอย่างเดียว"),
                        detail: String(localized: "ไม่เปลี่ยนอะไรบนจอ"))
                FactRow(symbol: "cpu", title: String(localized: "เวอร์ชันระบบ โปรแกรมหน้าปัด และผลตรวจตัวส่งปุ่ม"),
                        detail: String(localized: "ไม่รวมรูปธีม รหัส Wi-Fi และประวัติการเดินทาง"))
                FactRow(symbol: "person.fill.checkmark", title: String(localized: "ส่งครั้งเดียวต่อรุ่นและเวอร์ชันจอ"),
                        detail: String(localized: "ถ้าออฟไลน์ แอปจะเก็บไว้ส่งภายหลัง"))
            }
            .frame(maxWidth: 340, alignment: .leading)
        case .working, .failed, .kept:
            StepList(steps: survey.steps)
        case .sent, .alreadyHave:
            EmptyView()
        }
    }

    @ViewBuilder
    private var buttons: some View {
        VStack(spacing: 4) {
            switch survey.phase {
            case .intro:
                Button("เก็บและส่งให้ทีม Smart Auto") { survey.start() }
                    .buttonStyle(VehicleActionStyle())
                Text("เปิดจอรถไว้ แอปจะต่อ Wi-Fi ของรถที่บันทึกไว้")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            case .working:
                Color.clear.frame(height: 52)
            case .sent, .alreadyHave:
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(VehicleActionStyle())
            case .kept:
                Button("ส่งอีกครั้ง") { survey.start() }
                    .buttonStyle(VehicleActionStyle())
                Button("ไว้ทีหลัง") { dismiss() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .failed:
                Button("ลองอีกครั้ง") { survey.start() }
                    .buttonStyle(VehicleActionStyle())
                if survey.diagnostic != nil {
                    Button("ส่งเฉพาะผลตรวจให้ทีม") { survey.sendDiagnostic() }
                        .buttonStyle(SetupSecondaryButtonStyle())
                }
            }
        }
    }
}
