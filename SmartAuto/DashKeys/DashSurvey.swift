import Foundation

/// Layout of program pieces in historical archives. Used by offline format tests.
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

/// In-memory reader for the legacy guided trial format. A completed trial ends here.
/// The local button setup uses ButtonPairing and does not enter this flow.
@MainActor
final class DashSurvey {
    enum Phase: Equatable { case intro, testing, completed }
    private(set) var phase: Phase = .intro
    private(set) var trial: DashButtonTrial?
    let model: DashModel
    private var task: Task<Void, Never>?
    private var cancelledByRider = false
    private var testID: UUID?
    private var testVehicle: UUID?
    private var testStart: TimeInterval = 0
    private var testMS: Int { Int((ProcessInfo.processInfo.systemUptime - testStart) * 1000) }

    nonisolated init(model: DashModel) {
        self.model = model
    }

    func begin() {
        guard phase == .intro, !cancelledByRider else { return }
        let store = BikeDataStore.shared
        guard store.forwardedButtons.connected, store.forwardedButtons.testID == nil else { return }
        testStart = ProcessInfo.processInfo.systemUptime
        trial = DashButtonTrial(model: model, outcome: .running, sender: store.forwardedButtons.senderSnapshot)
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
        let completed = ownsTrial && reason == .completed && trial?.permitsCollection == true
        stopListening()
        if !completed { trial = nil }
        phase = completed ? .completed : .intro
    }

    private func stopListening() {
        let store = BikeDataStore.shared
        if let testID, testID == store.forwardedButtons.testID { store.forwardedButtons.finish() }
        testID = nil
    }

    func cancel() {
        stopListening()
        task?.cancel()
        task = nil
    }

    func cancelByRider() {
        cancelledByRider = true
        cancel()
        trial = nil
        phase = .intro
    }

    /// Reproduce historical archive fixtures entirely on disk.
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
