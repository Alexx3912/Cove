import AppKit
import Observation
import PocketVMCore

/// Glue between the windows and PocketVMCore. Every error ends up in `errorMessage` or `createError`.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    enum MacSource: Equatable {
        case downloadLatest
        case ipsw(URL)
    }

    let library: VMLibrary
    private(set) var vms: [VMConfig] = []
    var runners: [UUID: VMRunner] = [:]
    var errorMessage: String?

    /// An import or export in progress.
    struct Transfer: Equatable {
        var title: String
        var detail: String
        var progress: Double
    }

    private(set) var transfer: Transfer?
    private var transferCancel: CancelFlag?
    private var checkingImport = false
    /// The VM being exported, if any. It must not be started until the export ends.
    private(set) var exportingID: UUID?
    /// Set when an import finishes, so the list can select the new VM.
    private(set) var lastImportedID: UUID?

    /// True while a VM is being created, imported or exported.
    var isBusy: Bool { isCreating || transfer != nil || checkingImport }

    // New-VM progress
    private(set) var isCreating = false
    private(set) var createPhase = ""
    private(set) var createProgress: Double = 0
    var createError: String?

    /// `POCKETVM_LIBRARY` points the app at another VM folder; used for testing without touching real VMs.
    nonisolated static func defaultLibrary() -> VMLibrary {
        if let override = ProcessInfo.processInfo.environment["POCKETVM_LIBRARY"], !override.isEmpty {
            return VMLibrary(rootURL: URL(fileURLWithPath: override, isDirectory: true))
        }
        VMLibrary.moveOldDefaultRoot()
        return VMLibrary(rootURL: VMLibrary.defaultRoot)
    }

    /// A VM that ships inside the app, ready to be set up on this Mac with one click.
    struct ReadyMade: Identifiable, Equatable {
        let url: URL
        var id: String { url.deletingPathExtension().lastPathComponent }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    /// Built-in VMs that have not been set up on this Mac yet (by name).
    private(set) var readyMade: [ReadyMade] = []
    private let readyMadeFolder: URL?

    /// Where the app keeps its built-in VMs.
    nonisolated static func bundledReadyMadeFolder() -> URL? {
        Bundle.main.resourceURL?.appending(path: "ReadyMade", directoryHint: .isDirectory)
    }

    init(library: VMLibrary = AppModel.defaultLibrary(), readyMadeFolder: URL? = AppModel.bundledReadyMadeFolder()) {
        self.library = library
        self.readyMadeFolder = readyMadeFolder
        library.removeIncompleteBundles() // leftovers from quitting mid-install
        refresh()
        if !HostInfo.isVirtualizationSupported {
            errorMessage = PocketVMError.virtualizationUnsupported.localizedDescription
        }
    }

    func refresh() {
        vms = library.list()
        refreshReadyMade()
    }

    // MARK: Built-in VMs

    /// Which built-in VM each set-up VM came from, kept next to the VMs: { "macOS": "<vm id>" }.
    private var readyMadeRecordURL: URL { library.rootURL.appending(path: "ready-made.json") }

    private func readyMadeRecord() -> [String: String] {
        let raw = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: readyMadeRecordURL))) ?? [:]
        // Older versions keyed the record by file name ("macOS.pocketvm"); key by name alone.
        return Dictionary(raw.map { (URL(fileURLWithPath: $0.key).deletingPathExtension().lastPathComponent, $0.value) },
                          uniquingKeysWith: { a, _ in a })
    }

    private func refreshReadyMade() {
        guard let folder = readyMadeFolder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            readyMade = []
            return
        }
        let record = readyMadeRecord()
        let existing = Set(vms.map(\.id.uuidString))
        readyMade = files
            .filter { $0.pathExtension.lowercased() == VMPackage.fileExtension }
            .map(ReadyMade.init(url:))
            .filter { item in record[item.id].map { !existing.contains($0) } ?? true }
            .sorted { $0.name < $1.name }
    }

    /// Sets a built-in VM up on this Mac (a copy with its own identity) and returns the new VM's id.
    func setUpReadyMade(_ item: ReadyMade) async -> UUID? {
        guard let id = await importVM(from: item.url) else { return nil }
        var record = readyMadeRecord()
        record[item.id] = id.uuidString
        try? JSONEncoder().encode(record).write(to: readyMadeRecordURL, options: .atomic)
        refresh()
        return id
    }

    func config(_ id: UUID) -> VMConfig? { vms.first { $0.id == id } }

    func runner(for id: UUID) -> VMRunner {
        if let existing = runners[id] { return existing }
        let new = VMRunner(id: id)
        runners[id] = new
        return new
    }

    func isRunning(_ id: UUID) -> Bool { runners[id]?.isActive ?? false }

    var anyRunning: Bool { runners.values.contains { $0.isActive } }

    var isDownloading: Bool { isCreating && createPhase.hasPrefix("Downloading") }

    // MARK: Lifecycle

    func start(_ id: UUID) async {
        guard let config = config(id) else { return }
        guard config.installed else {
            errorMessage = "This desktop's macOS install didn't finish. Delete it and create a new one."
            return
        }
        guard exportingID != id else {
            errorMessage = PocketVMError.vmBeingExported.localizedDescription
            return
        }
        do {
            try await runner(for: id).start(bundle: library.bundle(for: id), config: config)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stop(_ id: UUID) {
        do { try runners[id]?.requestStop() } catch { errorMessage = error.localizedDescription }
    }

    func forceStop(_ id: UUID) async {
        do { try await runners[id]?.forceStop() } catch { errorMessage = error.localizedDescription }
    }

    func stopAll() async {
        for runner in runners.values where runner.isActive {
            try? await runner.forceStop()
        }
    }

    // MARK: Library actions (refused while the VM runs)

    func clone(_ id: UUID) {
        guard refuseIfRunning(id) else { return }
        do { _ = try library.clone(id: id); refresh() } catch { errorMessage = error.localizedDescription }
    }

    func delete(_ id: UUID) {
        guard refuseIfRunning(id) else { return }
        do {
            try library.delete(id: id)
            runners[id] = nil
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func save(_ config: VMConfig) {
        guard refuseIfRunning(config.id) else { return }
        var cleaned = config
        let trimmed = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.name = trimmed.isEmpty ? "\(config.os.displayName) desktop" : trimmed
        do { try library.update(cleaned); refresh() } catch { errorMessage = error.localizedDescription }
    }

    func showInFinder(_ id: UUID) {
        NSWorkspace.shared.activateFileViewerSelecting([library.bundle(for: id).url])
    }

    /// Returns true when it's OK to continue.
    private func refuseIfRunning(_ id: UUID) -> Bool {
        if isRunning(id) {
            errorMessage = PocketVMError.vmIsRunning.localizedDescription
            return false
        }
        return true
    }

    // MARK: Importing and exporting .pocketvm files

    func importVM(from url: URL) async -> UUID? {
        guard !isBusy else {
            errorMessage = "Cove is busy with another desktop. Try again when it finishes."
            return nil
        }
        let library = self.library
        // The cancel switch exists from the first moment, so a Cancel or Quit during the file check isn't lost.
        let flag = CancelFlag()
        transferCancel = flag
        // Check the file (format, checksums, fits this Mac, enough space) before showing any progress,
        // so a bad file gets a plain message instead of a progress bar that fails.
        checkingImport = true
        do {
            let info = try await Task.detached(priority: .userInitiated) { try VMPackage.readInfo(at: url) }.value
            try FileManager.default.createDirectory(at: library.rootURL, withIntermediateDirectories: true)
            try HostInfo.ensureFreeSpace(neededGB: info.neededFreeGB, freeGB: HostInfo.freeDiskGB(at: library.rootURL))
        } catch {
            checkingImport = false
            transferCancel = nil
            errorMessage = error.localizedDescription
            return nil
        }
        checkingImport = false
        guard !flag.isSet else {
            transferCancel = nil
            return nil
        }
        let result = await runTransfer(title: "Importing “\(url.deletingPathExtension().lastPathComponent)”…",
                                       detail: "Copying the desktop onto this Mac. It gets its own fresh identity.",
                                       flag: flag) { report, flag in
            try VMPackage.importPackage(at: url, into: library, progress: report, isCancelled: { flag.isSet })
        }
        refresh()
        if let result { lastImportedID = result.id }
        return result?.id
    }

    func exportVM(_ id: UUID, to url: URL) async {
        guard let config = config(id), refuseIfRunning(id) else { return }
        guard !isBusy else {
            errorMessage = "Cove is busy with another desktop. Try again when it finishes."
            return
        }
        let bundle = library.bundle(for: id)
        exportingID = id
        defer { exportingID = nil }
        _ = await runTransfer(title: "Exporting “\(config.name)”…",
                              detail: "Writing one file you can copy to a USB stick.",
                              flag: CancelFlag()) { report, flag in
            try VMPackage.export(bundle: bundle, config: config, to: url, progress: report, isCancelled: { flag.isSet })
            return config
        }
    }

    func cancelTransfer() { transferCancel?.set() }

    /// For quitting: stops an import or export and waits until it has cleaned up after itself
    /// (no half-imported VM, no unfinished export file).
    func cancelTransferAndWait() async {
        cancelTransfer()
        while transfer != nil || checkingImport {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Imports every .pocketvm file in `urls`, one after another (e.g. several files opened at once).
    func importFiles(_ urls: [URL]) async {
        for url in urls where url.pathExtension.lowercased() == VMPackage.fileExtension {
            _ = await importVM(from: url)
        }
    }

    private func runTransfer(title: String, detail: String, flag: CancelFlag,
                             work: @escaping @Sendable (@escaping (Double) -> Void, CancelFlag) throws -> VMConfig) async -> VMConfig? {
        transferCancel = flag
        transfer = Transfer(title: title, detail: detail, progress: 0)
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying a desktop")
        var failure: String?
        var result: VMConfig?
        do {
            result = try await Task.detached(priority: .userInitiated) { [weak self] in
                try work({ fraction in
                    Task { @MainActor [weak self] in self?.transfer?.progress = fraction }
                }, flag)
            }.value
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
        ProcessInfo.processInfo.endActivity(activity)
        transfer = nil
        transferCancel = nil
        if let failure {
            // Let the progress sheet finish closing first; an alert raised in the same moment can get lost.
            try? await Task.sleep(for: .milliseconds(500))
            errorMessage = failure
        }
        return result
    }

    // MARK: Creating VMs

    func createMac(source: MacSource, name: String, cpu: Int, memoryGB: Int, diskGB: Int) async -> UUID? {
        guard !isBusy else {
            createError = "Cove is busy with another desktop. Try again when it finishes."
            return nil
        }
        isCreating = true
        createError = nil
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Creating a macOS desktop")
        defer {
            ProcessInfo.processInfo.endActivity(activity)
            isCreating = false
            createPhase = ""
        }
        do {
            let ipsw: URL
            switch source {
            case let .ipsw(url):
                ipsw = url
            case .downloadLatest:
                createPhase = "Downloading macOS from Apple…"
                createProgress = 0
                // Cove's own folder, so the installer can be removed once macOS is set up.
                let downloads = library.rootURL.deletingLastPathComponent().appending(path: "Installer", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
                ipsw = try await MacInstaller.downloadLatest(into: downloads) { [weak self] in self?.createProgress = $0 }
            }
            try Task.checkCancellation()
            createPhase = "Installing macOS…"
            createProgress = 0
            let config = try await MacInstaller.install(ipsw: ipsw, library: library, name: name, cpu: cpu,
                                                        memoryGB: memoryGB, diskGB: diskGB) { [weak self] in
                self?.createProgress = $0
            }
            if case .downloadLatest = source { try? FileManager.default.removeItem(at: ipsw) }
            refresh()
            return config.id
        } catch is CancellationError {
            return nil
        } catch {
            createError = error.localizedDescription
            return nil
        }
    }
}

/// A thread-safe "please stop" switch shared with background work.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}
