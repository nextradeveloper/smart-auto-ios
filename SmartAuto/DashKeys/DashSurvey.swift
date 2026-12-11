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
            .map { $0.offset ..< min(fileSize, $0.offset + $0.size) }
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
/// file and sent to our Supabase, one report per model. Nothing on the dash is written or changed.
@MainActor
final class DashSurvey: ObservableObject {
    enum Phase: Equatable {
        case intro
        case working
        /// In Supabase: the team has this model's dash now.
        case sent
        /// Another rider's report of this model is in already; nothing was read.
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

    nonisolated init(model: DashModel) {
        self.model = model
    }

    /// Read-only commands; their output goes into the report as it is. Nothing that holds the
    /// owner's Wi-Fi password or the bike's binding code is read.
    private static let commands: [String] = [
        "uname -a",
        "cat /proc/cpuinfo | head -n 24",
        "head -n 3 /proc/meminfo",
        "cat /etc/issue /etc/os-release /etc/version 2>/dev/null",
        "busybox 2>&1 | head -n 2",
        "ls -l /usr/bin/Launcher; md5sum /usr/bin/Launcher",
        "for p in $(pidof Launcher); do ls -l /proc/$p/exe; tr '\\0' ' ' < /proc/$p/cmdline; echo; grep -c . /proc/$p/maps; done",
        "ls -l /etc/init.d/; cat /etc/init.d/rcS",
        "mount; df",
        "ls -l /usr/bin /usr/lib | head -n 200",
        "ls -l /data | head -n 80",
        "ls /dev | grep -E 'tty|fb|input' | tr '\\n' ' '",
    ]

    func start() {
        task?.cancel()
        phase = .working
        if let packed {
            send(packed)
            return
        }
        progress = 0
        steps = [
            .init(id: "connect", title: String(localized: "เชื่อมต่อจอ")),
            .init(id: "info", title: String(localized: "อ่านข้อมูลระบบของจอ")),
            .init(id: "program", title: String(localized: "อ่านโปรแกรมหน้าปัด (ไม่รวมรูปธีม)")),
            .init(id: "pack", title: String(localized: "รวมเป็นไฟล์เดียว")),
            .init(id: "send", title: String(localized: "ส่งให้ทีม Smart Auto")),
        ]
        let model = model
        task = Task { [weak self] in
            guard let self else { return }
            do {
                // one report per model: do not read a dash the team has already
                if let have = try? await DashReports.collected(), have.contains(model.reportKey) {
                    self.phase = .alreadyHave
                    return
                }
                let shell = try await self.step("connect") { try HandlebarKeysSetup.connectToDash() }
                defer { shell.close() }
                self.progress = 0.05
                let info = try await self.step("info") { try Self.systemInfo(shell) }
                self.progress = 0.12
                let program = try await self.step("program") {
                    try Self.program(shell) { fraction in
                        Task { @MainActor [weak self] in self?.progress = 0.12 + 0.8 * fraction }
                    }
                }
                let file = try await self.step("pack") { try Self.pack(model: model, info: info, program: program) }
                shell.close()   // the dash is done with; sending may need the phone off its Wi-Fi
                self.packed = file
                self.progress = 0.95
                self.send(file)
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .failed(error.localizedDescription)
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
        guard listing.status == 0, fields.count > 4, let size = UInt64(fields[4]), size > 64 else {
            return Program(pieces: nil, bytes: Data(), note: "no \(path)")
        }
        let header = try shell.read(path, block: 0, count: 1)
        guard let table = LauncherPieces.sectionTable(header: header) else {
            return Program(pieces: nil, bytes: Data(), note: "\(path) is not a 64-bit ELF file")
        }
        var cache: [Int: Data] = [0: header]
        func bytes(_ range: Range<UInt64>) throws -> Data {
            let first = Int(range.lowerBound / UInt64(LauncherPieces.blockSize))
            let last = Int((max(range.upperBound, range.lowerBound + 1) - 1) / UInt64(LauncherPieces.blockSize))
            var out = Data()
            for block in first ... last {
                if cache[block] == nil { cache[block] = try shell.read(path, block: block, count: 1) }
                out.append(cache[block]!)
            }
            let skip = Int(range.lowerBound - UInt64(first * LauncherPieces.blockSize))
            return out.subdata(in: skip ..< min(out.count, skip + range.count))
        }
        let tableBytes = try bytes(table.offset ..< table.offset + UInt64(table.entrySize * table.count))
        let namesEntry = table.names * table.entrySize
        let namesOffset = tableBytes.le(UInt64.self, at: namesEntry + 0x18)
        let namesSize = tableBytes.le(UInt64.self, at: namesEntry + 0x20)
        let names = try bytes(namesOffset ..< namesOffset + min(namesSize, 1 << 20))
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

    /// Documents/DashReports/<model>-<time>.zip, holding info.txt, launcher.json and
    /// launcher.parts (the copied ranges, one after another).
    private nonisolated static func pack(model: DashModel, info: String, program: Program) throws -> URL {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let name = "dash-\(model.reportKey)-\(stamp.string(from: Date()))"
        let reports = DashReports.folder
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        try ("model \(model.id)\napp \(app) (\(build))\n\n" + info)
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

        // The system's own zip: a folder read "for uploading" comes back as a .zip.
        var zipped: URL?
        var copyError: Error?
        var coordinationError: NSError?
        let destination = reports.appendingPathComponent(name + ".zip")
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zip in
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: zip, to: destination)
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

            Spacer(minLength: 8)
            hero.frame(height: 200)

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

            detail.padding(.top, 24)
            Spacer(minLength: 16)
            buttons
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .background(AppTheme.background.ignoresSafeArea())
        .animation(.spring(response: 0.5, dampingFraction: 0.88), value: survey.phase)
        .animation(.easeInOut(duration: 0.25), value: survey.steps)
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
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(AppTheme.accent)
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
        case .working: String(localized: "กำลังอ่านข้อมูลจอ")
        case .sent: String(localized: "ส่งข้อมูลแล้ว ขอบคุณ")
        case .alreadyHave: String(localized: "ได้ข้อมูลรุ่นนี้แล้ว")
        case .kept: String(localized: "เก็บข้อมูลไว้ในเครื่องแล้ว")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch survey.phase {
        case .intro:
            String(localized: "ข้อมูลนี้ช่วยให้ทีมทำตัวติดตั้งปุ่มแฮนด์สำหรับรุ่นของคุณ")
        case .working:
            String(localized: "เปิดกุญแจค้างไว้และถือ iPhone ไว้ใกล้รถ ใช้เวลาไม่กี่นาที")
        case .sent:
            String(localized: "ทีมได้ข้อมูลจอ \(survey.model.id) แล้ว จะแจ้งในแอปเมื่อติดตั้งปุ่มแฮนด์ได้")
        case .alreadyHave:
            String(localized: "มีผู้ใช้ \(survey.model.id) ส่งข้อมูลจอมาแล้ว ไม่ต้องเก็บซ้ำ ทีมกำลังทำตัวติดตั้งให้รุ่นนี้")
        case .kept:
            String(localized: "ยังส่งไม่ได้เพราะไม่มีอินเทอร์เน็ต ลองส่งอีกครั้ง หรือออกจาก Wi-Fi ของรถก่อน แอปจะส่งให้เองเมื่อเปิดหน้าปุ่มแฮนด์")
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
                        detail: String(localized: "ไม่ติดตั้งหรือเปลี่ยนอะไรบนจอ"))
                FactRow(symbol: "cpu", title: String(localized: "ข้อมูลระบบและโปรแกรมหน้าปัด"),
                        detail: String(localized: "ไม่รวมรูปธีม ไม่อ่านรหัส Wi-Fi หรือข้อมูลการผูกรถ"))
                FactRow(symbol: "person.fill.checkmark", title: String(localized: "รุ่นละคันเดียว"),
                        detail: String(localized: "ส่งตรงถึงทีม ถ้ามีคนส่งรุ่นนี้แล้วจะไม่เก็บซ้ำ"))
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
                Button("เริ่มเก็บข้อมูล") { survey.start() }
                    .buttonStyle(SetupButtonStyle())
                Text("ต่อ Wi-Fi ของรถก่อนเริ่ม")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            case .working:
                Color.clear.frame(height: 52)
            case .sent, .alreadyHave:
                Button("เสร็จสิ้น") { dismiss() }
                    .buttonStyle(SetupButtonStyle())
            case .kept:
                Button("ส่งอีกครั้ง") { survey.start() }
                    .buttonStyle(SetupButtonStyle())
                Button("ไว้ทีหลัง") { dismiss() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            case .failed:
                Button("ลองอีกครั้ง") { survey.start() }
                    .buttonStyle(SetupButtonStyle())
                Button("ปิด") { dismiss() }
                    .buttonStyle(SetupSecondaryButtonStyle())
            }
        }
    }
}
