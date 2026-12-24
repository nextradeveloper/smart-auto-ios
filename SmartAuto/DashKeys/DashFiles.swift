import Foundation

/// The system files of a dash, as ztkeyd/dashfiles.sh lists them: what a new model needs to be
/// worked on without the bike. Big files go in blocks of 4 MiB, each named by its MD5, so a block
/// that another rider's dash had already is neither read nor sent again.
struct DashFiles: Equatable {
    struct Block: Hashable {
        let path: String
        let index: Int
        let md5: String
        let size: Int

        var part: String { "part-\(md5)" }
    }

    static let blockSize = 4 * 1024 * 1024

    let blocks: [Block]
    /// Bytes of all the small files, which come as one archive.
    let small: Int

    /// Each block once: files that are there twice, and empty stretches, are the same block.
    var parts: [Block] {
        var seen = Set<String>()
        return blocks.filter { seen.insert($0.md5).inserted }
    }

    /// Nil when the list is cut short or has a line this app does not know.
    init?(list: String) {
        var blocks: [Block] = []
        var small = 0
        var file: (path: String, size: Int, seen: Int)?
        var isWhole = false
        func isComplete(_ file: (path: String, size: Int, seen: Int)?) -> Bool {
            guard let file else { return true }
            return file.seen * Self.blockSize >= file.size
        }
        for line in list.split(separator: "\n") {
            let words = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 2).map(String.init)
            switch words.first {
            case "F" where words.count == 3:
                guard isComplete(file), let size = Int(words[1]), size > 0 else { return nil }
                file = (words[2], size, 0)
            case "B" where words.count == 2:
                guard let now = file, words[1].count == 32, words[1].allSatisfy(\.isHexDigit) else { return nil }
                let left = now.size - now.seen * Self.blockSize
                guard left > 0 else { return nil }
                blocks.append(Block(path: now.path, index: now.seen, md5: words[1], size: min(left, Self.blockSize)))
                file?.seen += 1
            case "S" where words.count == 3:
                guard isComplete(file), let size = Int(words[1]) else { return nil }
                small += size
            case "END":
                isWhole = isComplete(file)
            case nil:
                continue
            default:
                return nil
            }
        }
        guard isWhole, !blocks.isEmpty else { return nil }
        self.blocks = blocks
        self.small = small
    }

    /// What `block` and `small` print: the bytes, once they are as the dash packed them.
    static func unpack(_ output: String) -> Data? {
        guard let end = output.firstIndex(of: "\n") else { return nil }
        let first = output[..<end].split(separator: " ")
        guard first.count == 2, first[0] == "M",
              let data = Data(base64Encoded: String(output[end...]), options: .ignoreUnknownCharacters),
              !data.isEmpty, ClusterShell.md5(data) == first[1] else { return nil }
        return data
    }
}

/// Account › Send the dash's files: reads them on the bike's Wi-Fi, keeps them on the phone, and
/// sends them once the rider says so.
@MainActor
final class DashFilesJob: ObservableObject {
    enum Phase: Equatable {
        case choose         // which bike
        case intro
        case reading
        case ready          // on the phone; `size` is what goes out
        case sending
        case sent
        case alreadyHave    // from another dash with the same files
        case closed         // this dash lets nobody read it; its ports are the report
        case failed(String)
    }

    @Published private(set) var phase: Phase
    @Published private(set) var progress: Double = 0
    @Published private(set) var size: Int64 = 0
    @Published private(set) var model = DashModel.saved

    private var task: Task<Void, Never>?

    nonisolated static let directory = "/tmp/smartauto-files"
    private nonisolated static let script = "/tmp/smartauto-files/dashfiles.sh"

    /// Not Documents/DashReports, whose reports go out by themselves: these are big.
    nonisolated static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashFiles", isDirectory: true)
    }

    init() {
        phase = DashModel.saved == nil ? .choose : .intro
        size = Self.waiting().reduce(0) { $0 + Self.size(of: $1) }
        if Self.isWhole { phase = .ready }
    }

    var isWorking: Bool { phase == .reading || phase == .sending }

    func choose(_ model: DashModel) {
        DashModel.saved = model
        self.model = model
        phase = .intro
    }

    func change() { phase = .choose }

    /// What was read stays, and is not read again.
    func stop() {
        task?.cancel()
        task = nil
    }

    // MARK: From the dash

    func read() {
        guard let model else { return phase = .choose }
        task?.cancel()
        phase = .reading
        progress = 0
        task = Task { [weak self] in
            do {
                try await DashNetwork.shared.reach()
                try await self?.collect(model)
            } catch ClusterShell.Failure.refused, ClusterShell.Failure.passwordProtected {
                await self?.sendPorts(model)
            } catch {
                if !Task.isCancelled { self?.phase = .failed(error.localizedDescription) }
            }
        }
    }

    private func collect(_ model: DashModel) async throws {
        let program = try HandlebarKeysPayload.file("dashfiles.sh")
        let held = (try? await DashReports.collected()) ?? []
        let shell = try await HandlebarKeysSetup.offMain { try HandlebarKeysSetup.connectToDash() }
        defer {
            DispatchQueue.global(qos: .utility).async {
                _ = try? shell.run("rm -rf \(Self.directory)", timeout: 10)
                shell.close()
            }
        }
        let text = try await HandlebarKeysSetup.offMain { () -> String in
            _ = try shell.sh("rm -rf \(Self.directory) && mkdir -p \(Self.directory)")
            try shell.put(program, to: Self.script)
            return try shell.run("sh \(Self.script) list", timeout: 120).output
        }
        try Task.checkCancellation()
        guard let files = DashFiles(list: text) else { throw SetupError(String(localized: "อ่านไฟล์จากจอไม่สำเร็จ ลองอีกครั้งใกล้ ๆ รถ")) }
        let report = "\(model.reportKey)-files-\(ClusterShell.md5(Data(text.utf8)))"
        guard !held.contains(report) else {
            Self.clear()
            size = 0
            return phase = .alreadyHave
        }
        try Self.begin(report)

        let parts = files.parts.filter { !held.contains($0.part) && !Self.isKept($0.part) }
        let total = Double(max(1, files.parts.reduce(files.small) { $0 + $1.size }))
        var done = total - Double(parts.reduce(files.small) { $0 + $1.size })
        progress = done / total
        for block in parts {
            try await HandlebarKeysSetup.offMain {
                let data = try Self.fetch("block \(block.path) \(block.index)", with: shell)
                try Self.keep(["block.gz": data], as: block.part)
            }
            try Task.checkCancellation()
            done += Double(block.size)
            progress = done / total
        }
        try await HandlebarKeysSetup.offMain {
            let small = try Self.fetch("small", with: shell)
            let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            let info = "model \(model.id)\napp \(app)\n\n" + (try DashSurvey.systemInfo(shell))
            // last: with it everything is there
            try Self.keep(["files.txt": Data(text.utf8), "info.txt": Data(info.utf8), "small.tgz": small], as: report)
        }
        try Task.checkCancellation()
        size = Self.waiting().reduce(0) { $0 + Self.size(of: $1) }
        progress = 1
        phase = .ready
    }

    private nonisolated static func fetch(_ command: String, with shell: ClusterShell) throws -> Data {
        for _ in 0 ..< 3 {
            if let data = DashFiles.unpack(try shell.run("sh \(script) \(command)", timeout: 60).output) { return data }
        }
        throw SetupError(String(localized: "อ่านไฟล์จากจอไม่สำเร็จ ลองอีกครั้งใกล้ ๆ รถ"))
    }

    /// Nothing can be read there, but which doors it has says how it may be reached one day.
    private func sendPorts(_ model: DashModel) async {
        let host = HandlebarKeys.dashHost
        let answers = (try? await HandlebarKeysSetup.offMain { DashPorts.scan(host: host) }) ?? [:]
        let app = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let text = "model \(model.id)\napp \(app)\nports \(DashPorts.summary(answers))\n"
        _ = try? DashReports.pack(name: "\(model.reportKey)-ports-\(DashReports.uniquePart())", files: ["ports.txt": Data(text.utf8)])
        await DashReports.sendPending()
        if !Task.isCancelled { phase = .closed }
    }

    // MARK: To the team

    func send() {
        task?.cancel()
        phase = .sending
        progress = 0
        task = Task { [weak self] in
            do {
                let held = (try? await DashReports.collected()) ?? []
                let files = Self.waiting()
                let total = Double(max(1, files.reduce(0) { $0 + Self.size(of: $1) }))
                var done = 0.0
                for file in files {
                    let bytes = Double(Self.size(of: file))
                    if !held.contains(file.deletingPathExtension().lastPathComponent) {
                        _ = try await DashReports.upload(file)
                    }
                    try Task.checkCancellation()
                    try? FileManager.default.removeItem(at: file)
                    done += bytes
                    self?.progress = done / total
                    self?.size = Self.waiting().reduce(0) { $0 + Self.size(of: $1) }
                }
                Self.clear()
                self?.phase = .sent
            } catch {
                if !Task.isCancelled { self?.phase = .failed(error.localizedDescription) }
            }
        }
    }

    /// After a failure: goes on where it stopped.
    func tryAgain() {
        if Self.isWhole { send() } else { read() }
    }

    func forget() {
        stop()
        Self.clear()
        size = 0
        phase = .intro
    }

    // MARK: On the phone

    /// The parts first; the report last, since it says that they are all there.
    private nonisolated static func waiting() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let zips = files.filter { $0.pathExtension == "zip" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return zips.filter(isPart) + zips.filter { !isPart($0) }
    }

    private nonisolated static func isPart(_ file: URL) -> Bool { file.lastPathComponent.hasPrefix("part-") }

    /// Everything of one dash has been read.
    private nonisolated static var isWhole: Bool { waiting().contains { !isPart($0) } }

    private nonisolated static func size(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    private nonisolated static func isKept(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".zip").path)
    }

    /// Files of another dash, or of this one before an update, are of no use to this report.
    private nonisolated static func begin(_ report: String) throws {
        let note = folder.appendingPathComponent("report")
        if (try? String(contentsOf: note, encoding: .utf8)) != report { clear() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var place = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        try Data(report.utf8).write(to: note)
    }

    private nonisolated static func keep(_ files: [String: Data], as name: String) throws {
        _ = try DashReports.pack(name: name, files: files, in: folder)
    }

    private nonisolated static func clear() { try? FileManager.default.removeItem(at: folder) }
}
