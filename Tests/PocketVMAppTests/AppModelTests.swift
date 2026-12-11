import Foundation
import PocketVMCore
import Testing
import Virtualization
@testable import PocketVM

private func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "PocketVMAppTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeLibrary() -> VMLibrary {
    VMLibrary(rootURL: tempDir(), trash: { try FileManager.default.removeItem(at: $0) })
}

@MainActor private func makeModel() -> AppModel {
    let model = AppModel(library: makeLibrary())
    model.errorMessage = nil
    return model
}

/// The generic hardware-model descriptor Apple's restore image gives every macOS VM (no machine identity in it).
private let macHardwareModel = Data(base64Encoded: "YnBsaXN0MDDTAQIDBAQFXxAZRGF0YVJlcHJlc2VudGF0aW9uVmVyc2lvbl8QD1BsYXRmb3JtVmVyc2lvbl8QEk1pbmltdW1TdXBwb3J0ZWRPUxACowYHBxANEAAIDys9UlRYWgAAAAAAAAEBAAAAAAAAAAgAAAAAAAAAAAAAAAAAAABc")!

/// A stopped VM (made without running an installer) with `megabytes` of incompressible data, and a package exported from it.
private func source(megabytes: Int, name: String = "Shared VM") throws -> (lib: VMLibrary, config: VMConfig, package: URL) {
    let lib = makeLibrary()
    var c = lib.newConfig(name: name, cpu: 2, memoryGB: 4, diskGB: 1)
    let b = try lib.prepareBundle(for: c, freeGB: 500)
    try macHardwareModel.write(to: b.hardwareModelURL)
    try Data(repeating: 0x5A, count: 4096).write(to: b.auxiliaryStorageURL)
    try VZMacMachineIdentifier().dataRepresentation.write(to: b.machineIdentifierURL)
    c.installed = true
    try b.save(c)
    let random = try #require(FileHandle(forReadingAtPath: "/dev/urandom"))
    defer { try? random.close() }
    let disk = try FileHandle(forWritingTo: lib.bundle(for: c.id).diskURL)
    try disk.write(contentsOf: try #require(try random.read(upToCount: megabytes * 1024 * 1024)))
    try disk.close()
    let package = tempDir().appending(path: "\(name).cove")
    try VMPackage.export(bundle: lib.bundle(for: c.id), config: c, to: package, progress: { _ in })
    return (lib, c, package)
}

@MainActor private func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<4000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return false
}

@MainActor private func folders(_ model: AppModel) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: model.library.rootURL.path)) ?? []).filter { !$0.hasPrefix(".") }
}

@Test @MainActor func importAddsTheVMAndPointsTheListAtIt() async throws {
    let model = makeModel()
    let id = await model.importVM(from: try source(megabytes: 1).package)
    #expect(id != nil && model.vms.map(\.id) == [id] && model.lastImportedID == id)
    #expect(model.transfer == nil && !model.isBusy && model.errorMessage == nil)
}

@Test @MainActor func damagedFileGetsAPlainMessageAndNothingIsCreated() async throws {
    let model = makeModel()
    let package = try source(megabytes: 1).package
    var data = try Data(contentsOf: package)
    data[data.count - 100_000] ^= 0xFF // inside the disk data, past everything the up-front check reads
    try data.write(to: package)
    let id = await model.importVM(from: package)
    #expect(id == nil && model.vms.isEmpty && folders(model).isEmpty)
    #expect(model.errorMessage?.contains("can't be imported") == true)
    #expect(model.transfer == nil && !model.isBusy)
}

@Test @MainActor func severalFilesOpenedAtOnceAreAllImported() async throws {
    let model = makeModel()
    let a = try source(megabytes: 1, name: "First").package, b = try source(megabytes: 1, name: "Second").package
    let notAVM = tempDir().appending(path: "notes.txt")
    try Data("hello".utf8).write(to: notAVM)
    await model.importFiles([a, notAVM, b])
    #expect(model.vms.map(\.name).sorted() == ["First", "Second"])
    #expect(model.errorMessage == nil)
}

@Test @MainActor func quittingDuringAnImportCancelsItAndLeavesNothing() async throws {
    let model = makeModel()
    let package = try source(megabytes: 300).package
    let importing = Task { await model.importVM(from: package) }
    #expect(await waitUntil { model.transfer != nil })
    await model.cancelTransferAndWait()
    #expect(model.transfer == nil && !model.isBusy)
    #expect(await importing.value == nil)
    #expect(model.vms.isEmpty && folders(model).isEmpty && model.errorMessage == nil)
}

@Test @MainActor func cancelWhileTheFileIsStillBeingCheckedIsNotLost() async throws {
    let model = makeModel()
    let package = try source(megabytes: 300).package
    let importing = Task { await model.importVM(from: package) }
    await Task.yield() // the import has started and is checking the file; no progress sheet yet
    #expect(model.isBusy && model.transfer == nil)
    await model.cancelTransferAndWait()
    #expect(await importing.value == nil)
    #expect(model.vms.isEmpty && folders(model).isEmpty)
}

@Test @MainActor func quittingDuringAnExportLeavesNoPartFile() async throws {
    let vm = try source(megabytes: 300)
    let model = AppModel(library: vm.lib)
    model.errorMessage = nil
    let folder = tempDir()
    let exporting = Task { await model.exportVM(vm.config.id, to: folder.appending(path: "out.cove")) }
    #expect(await waitUntil { model.transfer != nil })
    await model.cancelTransferAndWait()
    await exporting.value
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
}

@Test @MainActor func vmBeingExportedCannotBeStarted() async throws {
    let vm = try source(megabytes: 300)
    let model = AppModel(library: vm.lib)
    model.errorMessage = nil
    let exporting = Task { await model.exportVM(vm.config.id, to: tempDir().appending(path: "out.cove")) }
    #expect(await waitUntil { model.exportingID == vm.config.id })
    await model.start(vm.config.id)
    #expect(model.errorMessage == PocketVMError.vmBeingExported.localizedDescription)
    #expect(model.runners[vm.config.id] == nil) // never got as far as creating a runner
    await exporting.value
    #expect(model.exportingID == nil)
}

// MARK: VMs that come built into the app

@Test @MainActor func builtInVMsAreListedAndSetUpOnFirstStart() async throws {
    let builtIn = tempDir()
    try FileManager.default.copyItem(at: try source(megabytes: 1, name: "macOS").package, to: builtIn.appending(path: "macOS.cove"))
    try FileManager.default.copyItem(at: try source(megabytes: 1, name: "macOS Tools").package, to: builtIn.appending(path: "macOS Tools.cove"))
    try Data("x".utf8).write(to: builtIn.appending(path: "notes.txt"))
    let library = makeLibrary()
    let model = AppModel(library: library, readyMadeFolder: builtIn)
    model.errorMessage = nil
    #expect(model.readyMade.map(\.name) == ["macOS", "macOS Tools"]) // offered without importing anything
    #expect(model.vms.isEmpty)

    let second = try #require(model.readyMade.last)
    let id = await model.setUpReadyMade(second)
    #expect(id != nil && model.vms.map(\.name) == ["macOS Tools"])
    #expect(model.readyMade.map(\.name) == ["macOS"]) // the one now set up is no longer offered

    // After a relaunch it is still a normal VM, not offered a second time.
    let relaunched = AppModel(library: library, readyMadeFolder: builtIn)
    #expect(relaunched.readyMade.map(\.name) == ["macOS"] && relaunched.vms.count == 1)

    // Deleting that VM brings the built-in one back, so a fresh copy is always available.
    relaunched.delete(try #require(id))
    #expect(relaunched.readyMade.map(\.name) == ["macOS", "macOS Tools"])
}

@Test @MainActor func appWithoutBuiltInVMsOffersNone() {
    #expect(AppModel(library: makeLibrary(), readyMadeFolder: tempDir()).readyMade.isEmpty)
    #expect(AppModel(library: makeLibrary(), readyMadeFolder: nil).readyMade.isEmpty)
}
