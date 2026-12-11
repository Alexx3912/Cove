import Foundation
import Testing
@testable import PocketVMCore

private let GB = 1_073_741_824

/// A library whose "delete" removes files instead of filling the real Trash during tests.
private func makeLibrary(_ root: URL = tempDir()) -> VMLibrary {
    VMLibrary(rootURL: root, trash: { try FileManager.default.removeItem(at: $0) })
}

@Test func preparedBundleIsListedWithASparseDisk() throws {
    let lib = makeLibrary()
    let c = lib.newConfig(name: "Mac", cpu: 4, memoryGB: 8, diskGB: 64)
    let b = try lib.prepareBundle(for: c, freeGB: 500)
    #expect(lib.list().map(\.id) == [c.id])
    #expect(c.os == .macOS && !c.installed)
    #expect(try b.diskURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == 64 * GB)
    #expect(try b.diskURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize! < 10_000_000) // sparse
    #expect(try b.loadConfig() == c)
}

@Test func blankNameGetsDefault() throws {
    let lib = makeLibrary()
    #expect(lib.newConfig(name: "   ", cpu: 4, memoryGB: 8, diskGB: 64).name == "macOS desktop")
    #expect(lib.newConfig(name: "", cpu: 4, memoryGB: 8, diskGB: 64).name == "macOS desktop")
}

@Test func duplicateNamesAllowed() throws {
    let lib = makeLibrary()
    _ = try makeStoppedVM(in: lib, name: "Same")
    _ = try makeStoppedVM(in: lib, name: "Same")
    #expect(lib.list().map(\.name) == ["Same", "Same"])
}

@Test func newConfigHasRandomLocalMAC() {
    let lib = makeLibrary()
    let a = lib.newConfig(name: "a", cpu: 2, memoryGB: 4, diskGB: 8)
    let b = lib.newConfig(name: "b", cpu: 2, memoryGB: 4, diskGB: 8)
    #expect(a.macAddress != b.macAddress)
    #expect(a.macAddress.split(separator: ":").count == 6)
    #expect(!a.installed)
}

@Test func listSkipsCorruptFolders() throws {
    let root = tempDir(); let lib = makeLibrary(root)
    try FileManager.default.createDirectory(at: root.appending(path: UUID().uuidString), withIntermediateDirectories: true)
    let bad = root.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: bad.appending(path: "config.json"))
    try Data("stray".utf8).write(to: root.appending(path: ".DS_Store"))
    _ = try makeStoppedVM(in: lib, name: "ok")
    #expect(lib.list().count == 1)
}

@Test func listSkipsAVMForAnotherOperatingSystem() throws {
    let root = tempDir(); let lib = makeLibrary(root)
    let c = try makeStoppedVM(in: lib, name: "old")
    let url = lib.bundle(for: c.id).configURL
    let json = try #require(String(data: Data(contentsOf: url), encoding: .utf8))
    try Data(json.replacingOccurrences(of: "\"macOS\"", with: "\"linux\"").utf8).write(to: url)
    #expect(lib.list().isEmpty)
}

@Test func listOnMissingRootIsEmpty() {
    #expect(makeLibrary(tempDir().appending(path: "nope")).list().isEmpty)
}

@Test func lowDiskRefusesAndLeavesNothing() throws {
    let root = tempDir(); let lib = makeLibrary(root)
    #expect(throws: PocketVMError.notEnoughDisk(neededGB: 40, freeGB: 3)) {
        try lib.prepareBundle(for: lib.newConfig(name: "x", cpu: 4, memoryGB: 8, diskGB: 64), freeGB: 3)
    }
    #expect((try? FileManager.default.contentsOfDirectory(atPath: root.path))?.isEmpty ?? true)
}

@Test func cloneGetsNewIdentity() throws {
    let lib = makeLibrary()
    let a = try makeStoppedVM(in: lib, name: "Base")
    let b = try lib.clone(id: a.id)
    #expect(b.id != a.id && b.macAddress != a.macAddress && b.name == "Base copy")
    let ma = try Data(contentsOf: lib.bundle(for: a.id).machineIdentifierURL)
    let mb = try Data(contentsOf: lib.bundle(for: b.id).machineIdentifierURL)
    #expect(ma != mb)
    #expect(try Data(contentsOf: lib.bundle(for: b.id).hardwareModelURL) == macHardwareModel)
    #expect(lib.list().count == 2)
    #expect(try lib.bundle(for: b.id).loadConfig() == b)
    #expect(FileManager.default.fileExists(atPath: lib.bundle(for: b.id).diskURL.path))
}

@Test func updateGrowsDiskAndDeleteRemoves() throws {
    let lib = makeLibrary()
    var c = try makeStoppedVM(in: lib, name: "x")
    c.diskGB = 16
    try lib.update(c)
    #expect(try lib.bundle(for: c.id).loadConfig().diskGB == 16)
    #expect(try lib.bundle(for: c.id).diskURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == 16 * GB)
    try lib.delete(id: c.id)
    #expect(lib.list().isEmpty)
}

@Test func removeBundleHardDeletes() throws {
    let lib = makeLibrary()
    let c = try makeStoppedVM(in: lib, name: "x")
    lib.removeBundle(id: c.id)
    #expect(!FileManager.default.fileExists(atPath: lib.bundle(for: c.id).url.path))
}

@Test func defaultRootIsInApplicationSupport() {
    #expect(VMLibrary.defaultRoot.path.hasSuffix("Library/Application Support/Cove/Desktops"))
}

@Test func listIgnoresFolderWhoseNameDoesNotMatchItsConfig() throws {
    let root = tempDir(); let lib = makeLibrary(root)
    let c = try makeStoppedVM(in: lib, name: "x")
    try FileManager.default.copyItem(at: lib.bundle(for: c.id).url, to: root.appending(path: "\(c.id.uuidString) copy"))
    #expect(lib.list().map(\.id) == [c.id])
}

@Test func incompleteBundlesAreRemoved() throws {
    let lib = makeLibrary()
    let half = lib.newConfig(name: "half", cpu: 4, memoryGB: 8, diskGB: 64)
    _ = try lib.prepareBundle(for: half, freeGB: 500) // installed == false, like a crashed install
    let good = try makeStoppedVM(in: lib, name: "ok")
    #expect(lib.removeIncompleteBundles() == [half.id])
    #expect(lib.list().map(\.id) == [good.id])
}
