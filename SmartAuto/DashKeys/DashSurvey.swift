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
/// file and sent to our Supabase, one per voluntary collection.
@MainActor
final class DashSurvey: ObservableObject {
    enum Phase: Equatable {
        case intro
        case testing
        case working
        /// In Supabase: the team has this model's dash now.
        case sent
        /// This exact upload was already received.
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
    private(set) var partialReason: String?
    @Published private(set) var trial: DashButtonTrial?
    @Published private(set) var notice: String?
    @Published private(set) var committing = false
    private var checkpoint: URL?
    private var cancelledByRider = false
    private var testID: UUID?
    private var testVehicle: UUID?
    private var testStart: TimeInterval = 0
    private var stepTimes: [String: Int] = [:]
    private var testMS: Int { Int((ProcessInfo.processInfo.systemUptime - testStart) * 1000) }

    nonisolated init(model: DashModel) {
        self.model = model
    }

    /// Only software release information. Exclude hostname, serial numbers and network settings.
    private nonisolated static let commands: [String] = [
        "uname -m -r",
        "grep -E '^(NAME|VERSION|VERSION_ID|ID)=' /etc/os-release 2>/dev/null",
        "busybox 2>&1 | head -n 2",
    ]

    func begin(continuing pairingID: UUID? = nil) {
        guard phase == .intro, !cancelledByRider else { return }
        let store = BikeDataStore.shared
        guard store.forwardedButtons.connected else { return }
        if let pairingID {
            guard let first = store.forwardedButtons.continueTrial(pairingID, model: model) else { return }
            testStart = first.start
            trial = first.trial
        } else {
            guard store.forwardedButtons.testID == nil else { return }
            testStart = ProcessInfo.processInfo.systemUptime
            trial = DashButtonTrial(model: model, outcome: .running, sender: store.forwardedButtons.senderSnapshot)
        }
        notice = nil
        testVehicle = store.generation
        let id = UUID()
        store.forwardedButtons.begin(model: model, id: id) { [weak self] signal in
            guard let self, self.phase == .testing, self.testID == id, self.ownsTrial else { return }
            let ms = self.testMS
            self.trial?.record(signal, at: ms)
        }
        testID = store.forwardedButtons.testID
        phase = .testing
        waitForPress()
    }

    // Give each physical prompt its own time budget, including the last direction of a joystick.
    private func waitForPress() {
        task?.cancel()
        task = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 75_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            self?.endTrial(.timedOut)
        }
    }

    func confirmPress(for prompt: DashButtonTrial.Prompt) {
        guard phase == .testing, trial?.current?.prompt == prompt else { return }
        guard ownsTrial else { endTrial(.disconnected); return }
        let ms = testMS
        trial?.advance(confirmed: true, at: ms, sender: BikeDataStore.shared.forwardedButtons.senderSnapshot)
        if trial?.outcome == .completed { endTrial(.completed) }
        else { waitForPress() }
    }

    private var ownsTrial: Bool {
        let store = BikeDataStore.shared
        return testID != nil && testID == store.forwardedButtons.testID
            && store.forwardedButtons.connected && testVehicle == store.generation
    }

    func linkChanged() {
        if phase == .testing, !ownsTrial { endTrial(.disconnected) }
    }

    func endTrial(_ reason: DashButtonTrial.Outcome) {
        guard phase == .testing else { return }
        task?.cancel()
        let ms = testMS
        trial?.finish(reason, at: ms)
        let canCollect = ownsTrial && reason == .completed && trial?.permitsCollection == true
        stopListening()
        guard canCollect else {
            trial = nil
            notice = reason == .timedOut
                ? String(localized: "หมดเวลาลองปุ่ม ยังไม่ได้ส่งข้อมูล โปรดเริ่มใหม่")
                : String(localized: "การลองปุ่มหยุดก่อนครบ ยังไม่ได้ส่งข้อมูล โปรดเริ่มใหม่")
            phase = .intro
            return
        }
        start()
    }

    private func stopListening() {
        let store = BikeDataStore.shared
        if let testID, testID == store.forwardedButtons.testID { store.forwardedButtons.finish() }
        testID = nil
    }

    func start() {
        guard !cancelledByRider, trial?.permitsCollection == true else { return }
        task?.cancel()
        phase = .working
        if let packed {
            committing = true
            if !FileManager.default.fileExists(atPath: packed.path) {
                self.packed = nil
                phase = .alreadyHave
                return
            }
            send(packed)
            return
        }
        guard testVehicle == BikeDataStore.shared.generation else {
            trial = nil
            phase = .intro
            notice = String(localized: "รถที่เลือกเปลี่ยนไป โปรดลองปุ่มใหม่")
            return
        }
        committing = false
        diagnostic = nil
        partialReason = nil
        stepTimes = [:]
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
            guard let self, !Task.isCancelled else { return }
            let observation = DashReportObservation(model: model, trial: self.trial)
            defer { observation.stop() }
            var draft: URL?
            if self.trial?.steps.isEmpty == false {
                let checkpoint = observation.report
                draft = try? await HandlebarKeysSetup.offMain {
                    var interrupted = checkpoint
                    interrupted.failedStep = "collect"
                    interrupted.failure = "interrupted"
                    return try Self.archive(key: interrupted.diagnosticKey, report: interrupted,
                                            directory: DashReports.staging(in: DashReports.folder)) { _ in }
                }
                if self.cancelledByRider {
                    if let draft { try? FileManager.default.removeItem(at: draft) }
                    return
                }
                self.checkpoint = draft
            }
            do {
                try Task.checkCancellation()
                let shell = try await HandlebarKeysSetup.connectToDash(operation: "survey", model: model,
                                                                      generation: generation, observation: observation) {
                    self.mark("connect", $0)
                }
                defer { shell.close() }
                self.progress = 0.05
                let variant = try await self.step("info") {
                    let output = try shell.run(DashVariant.checksumCommand, timeout: 60).output
                    guard let variant = DashVariant(model: model, output: output) else {
                        throw DashReadFailure.versionUnavailable
                    }
                    return variant
                }
                guard generation == BikeDataStore.shared.generation else { throw CancellationError() }
                BikeDataStore.shared.remember(variant)
                let check = BikeDataStore.shared.compatibility(of: variant)?.rawValue ?? "unknown"
                observation.report.launcherMD5 = variant.checksum
                observation.report.lastCheck = check
                EventLog.record("DASH_SETUP", "survey model=\(model.reportKey) launcher=\(variant.checksum.prefix(12)) check=\(check)")
                // Keep every completed read if a later one fails. Never let another
                // rider's Launcher checksum suppress this session's button evidence.
                var info = ""
                for (index, command) in Self.commands.enumerated() {
                    let result = try await self.step("info") { try shell.run(command, timeout: 60) }
                    if result.status == 0 {
                        info += "$ \(command)\n\(result.output)\n\n"
                        observation.report.systemInfo = (observation.report.systemInfo ?? "") + String(result.output.prefix(2048)) + "\n"
                    } else {
                        observation.report.readWarnings.append("system_\(index)_exit_\(result.status)")
                    }
                }
                self.progress = 0.12
                let program = try await self.step("program") {
                    let program = try Self.program(shell) { fraction in
                        Task { @MainActor [weak self] in self?.progress = 0.12 + 0.8 * fraction }
                    }
                    guard let pieces = program.pieces, !program.bytes.isEmpty,
                          program.bytes.count == pieces.total else {
                        throw DashReadFailure.incomplete
                    }
                    return program
                }
                guard generation == BikeDataStore.shared.generation else { throw CancellationError() }
                observation.report.elapsedMS = self.stepTimes
                observation.report.programProgress = 100
                let report = observation.report
                let systemInfo = info
                self.committing = true
                let file = try await self.step("pack") {
                    try Self.pack(variant: variant, check: check, info: systemInfo, program: program, report: report)
                }
                shell.close()   // the dash is done with; sending may need the phone off its Wi-Fi
                if let draft { try? FileManager.default.removeItem(at: draft) }
                self.packed = file
                self.progress = 0.95
                self.send(file)
                return
            } catch {
                guard !Task.isCancelled else { return }
                if error is CancellationError || generation != BikeDataStore.shared.generation {
                    if let draft { try? FileManager.default.removeItem(at: draft) }
                    self.trial = nil
                    self.notice = String(localized: "รถที่เลือกเปลี่ยนไป โปรดลองปุ่มใหม่")
                    self.phase = .intro
                    return
                }
                if observation.report.senderState == "connecting" && observation.report.senderIssue == nil {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
                guard !Task.isCancelled else { return }
                observation.report.failedStep = self.steps.first { $0.state == .failed }?.id ?? "collect"
                observation.report.failure = DashDiagnostics.reason(error)
                observation.report.elapsedMS = self.stepTimes
                if observation.report.failedStep == "program" {
                    observation.report.programProgress = max(0, min(99, Int((self.progress - 0.12) * 125)))
                }
                self.diagnostic = observation.report
                if observation.report.failedStep == "connect" {
                    self.partialReason = observation.report.guidance(for: error)
                }
                self.sendDiagnostic(replacing: draft)
            }
        }
    }

    /// Consent covers sending the available results even if a later step fails.
    func sendDiagnostic(replacing draft: URL? = nil) {
        guard !cancelledByRider, let report = diagnostic, report.buttonTrial?.permitsCollection == true else { return }
        committing = true
        phase = .working
        steps = [.init(id: "send", title: String(localized: "ส่งผลตรวจให้ทีม Smart Auto"))]
        task = Task {
            do {
                let file = try await HandlebarKeysSetup.offMain {
                    try Self.archive(key: report.diagnosticKey, report: report) { _ in }
                }
                if let draft = draft ?? self.checkpoint { try? FileManager.default.removeItem(at: draft) }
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
        guard !cancelledByRider, trial?.permitsCollection == true else { return }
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
        stopListening()
        task?.cancel()
        task = nil
    }

    /// A deliberate cancellation must not leave a recoverable report in the upload queue.
    func cancelByRider() {
        guard !committing else { return }
        cancelledByRider = true
        cancel()
        if let checkpoint { try? FileManager.default.removeItem(at: checkpoint) }
        trial = nil
        phase = .intro
    }

    private func step<T>(_ id: String, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        let start = ProcessInfo.processInfo.systemUptime
        defer { stepTimes[id, default: 0] += Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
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

    private nonisolated static func program(_ shell: ClusterShell, progress: @escaping (Double) -> Void) throws -> Program {
        let path = "/usr/bin/Launcher"
        let listing = try shell.run("ls -l \(path)", timeout: 20)
        let fields = listing.output.split(separator: " ", omittingEmptySubsequences: true)
        guard listing.status == 0, fields.count > 4, let size = UInt64(fields[4]), size > 64, size <= UInt64(Int.max) else {
            throw DashReadFailure.programUnavailable
        }
        let header = try shell.read(path, block: 0, count: 1)
        guard let table = LauncherPieces.sectionTable(header: header) else {
            throw DashReadFailure.unexpectedFormat
        }
        let invalid = DashReadFailure.invalidManifest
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
            throw DashReadFailure.tooLarge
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
        try archive(key: report.fullKey, report: report) { folder in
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
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var store = BikeDataStore.shared
    @StateObject private var survey: DashSurvey
    @State private var readyPrompt: DashButtonTrial.Prompt?
    @Environment(\.dismiss) private var dismiss

    init(model: DashModel) {
        _survey = StateObject(wrappedValue: DashSurvey(model: model))
    }

    init(started: DashSurvey) {
        _survey = StateObject(wrappedValue: started)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if survey.phase == .intro || survey.phase == .testing || (survey.phase == .working && !survey.committing) {
                    Button("ยกเลิก") {
                        survey.cancelByRider()
                        dismiss()
                    }.foregroundStyle(.secondary)
                } else if survey.phase != .working {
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
                        if survey.phase == .intro || survey.phase == .working || survey.phase == .testing {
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
        .onChange(of: store.forwardedButtons.testID) { _ in survey.linkChanged() }
        .onChange(of: store.forwardedButtons.connected) { _ in survey.linkChanged() }
        .onChange(of: store.generation) { _ in survey.linkChanged() }
        .onChange(of: scenePhase) { if $0 != .active { survey.endTrial(.interrupted) } }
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
        case .testing:
            if let pad = HandlebarPad(model: survey.model) {
                HandlebarIllustration(pad: pad, lit: survey.trial?.current?.prompt.highlight)
            } else {
                Image(systemName: "hand.tap").font(.system(size: 72)).foregroundStyle(AppTheme.accent)
            }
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
        case .testing: String(localized: "ลองปุ่มที่แฮนด์ \(survey.trial?.steps.count ?? 0)/\(survey.trial?.prompts.count ?? 0)")
        case .working: survey.diagnostic == nil ? String(localized: "กำลังเก็บและส่งข้อมูล") : String(localized: "กำลังส่งผลตรวจ")
        case .sent: survey.diagnostic == nil ? String(localized: "ส่งข้อมูลแล้ว ขอบคุณ") : String(localized: "ส่งข้อมูลเท่าที่อ่านได้แล้ว")
        case .alreadyHave: String(localized: "ทีมได้รับข้อมูลนี้แล้ว")
        case .kept: String(localized: "เก็บข้อมูลไว้ในเครื่องแล้ว")
        case .failed: String(localized: "ไม่สำเร็จ")
        }
    }

    private var message: String {
        switch survey.phase {
        case .intro:
            if !store.forwardedButtons.connected {
                String(localized: "เปิด CarPlay ให้ภาพขึ้นจอรถก่อนเริ่มลองปุ่ม")
            } else if store.forwardedButtons.testID != nil {
                String(localized: "จบการทดสอบปุ่มที่กำลังทำอยู่ก่อน")
            } else {
                String(localized: "จอดรถไว้ แล้วลองกดปุ่มตามภาพให้ครบทุกปุ่ม")
            }
        case .testing:
            survey.trial?.current?.prompt.instruction ?? ""
        case .working:
            survey.diagnostic == nil ? String(localized: "เปิดจอรถไว้จนอ่านข้อมูลเสร็จ") : String(localized: "กำลังส่งข้อมูลที่เก็บได้")
        case .sent:
            survey.diagnostic == nil ? String(localized: "ทีมได้รับข้อมูลสำหรับตรวจสอบแล้ว") :
                (survey.partialReason ?? String(localized: "อ่านข้อมูลจอได้บางส่วน ทีมได้รับผลตรวจที่เก็บไว้แล้ว"))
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
        case .testing:
            VStack(spacing: 12) {
                if let step = survey.trial?.current {
                    if !step.events.isEmpty {
                        Label("ได้รับข้อมูลปุ่มแล้ว", systemImage: "checkmark.circle.fill").foregroundStyle(AppTheme.accent)
                    } else if step.sampleCount > 0 {
                        Label("ได้รับข้อมูลจากจอ ยังระบุปุ่มไม่ได้", systemImage: "waveform")
                    } else if !step.issues.isEmpty {
                        Label("พบข้อความปุ่มที่ยังใช้ไม่ได้", systemImage: "exclamationmark.circle")
                    }
                }
                Text("กดที่แฮนด์แล้วแตะ “กดแล้ว” แม้ไม่มีสัญญาณ ถ้ารูปไม่ตรงกับรถ ให้ยกเลิก")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        case .intro:
            if let notice = survey.notice {
                Text(notice).foregroundStyle(.orange)
            }
            Text("เมื่อยืนยันปุ่มสุดท้าย แอปจะเก็บและส่งเวอร์ชันระบบ ส่วนของโปรแกรมหน้าปัด ผลการเชื่อมต่อ รหัสและเวลาที่จอส่งสัญญาณระหว่างลองปุ่มให้ทีม Smart Auto แม้อ่านจอได้เพียงบางส่วน ไม่แก้ไขจอ ไม่ส่งรหัส Wi-Fi หรือประวัติการเดินทาง")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 350)
        case .working, .failed, .kept, .sent, .alreadyHave:
            EmptyView()
        }
    }

    @ViewBuilder
    private var buttons: some View {
        VStack(spacing: 4) {
            switch survey.phase {
            case .intro:
                let canBegin = store.forwardedButtons.connected && store.forwardedButtons.testID == nil
                Button("เริ่มลองปุ่ม") { survey.begin() }
                    .buttonStyle(VehicleActionStyle())
                    .disabled(!canBegin)
                    .opacity(canBegin ? 1 : 0.45)
            case .testing:
                if let prompt = survey.trial?.current?.prompt {
                    let last = survey.trial?.steps.count == survey.trial?.prompts.count
                    Button(last ? "กดแล้ว · เก็บและส่ง" : "กดแล้ว") {
                        guard readyPrompt == prompt else { return }
                        readyPrompt = nil
                        survey.confirmPress(for: prompt)
                    }
                    .buttonStyle(VehicleActionStyle())
                    .disabled(readyPrompt != prompt)
                    .opacity(readyPrompt == prompt ? 1 : 0.55)
                    .task(id: prompt) {
                        readyPrompt = nil
                        do { try await Task.sleep(nanoseconds: 650_000_000) } catch { return }
                        guard !Task.isCancelled, survey.trial?.current?.prompt == prompt else { return }
                        readyPrompt = prompt
                    }
                }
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
                    Button("ส่งข้อมูลที่เก็บได้") { survey.sendDiagnostic() }
                        .buttonStyle(SetupSecondaryButtonStyle())
                }
            }
        }
    }
}
