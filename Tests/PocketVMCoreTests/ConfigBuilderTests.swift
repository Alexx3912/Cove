import Foundation
import Testing
import Virtualization
@testable import PocketVMCore

private func makeLibrary() -> VMLibrary {
    VMLibrary(rootURL: tempDir(), trash: { try FileManager.default.removeItem(at: $0) })
}

@Test func macConfigIsBuiltFromTheVMsSettings() throws {
    let lib = makeLibrary()
    let c = try makeStoppedVM(in: lib, name: "x")
    let cfg = try ConfigBuilder.build(bundle: lib.bundle(for: c.id), config: c)
    #expect(cfg.cpuCount == 2 && cfg.memorySize == 4 * 1_073_741_824)
    #expect(cfg.storageDevices.count == 1)
    #expect(cfg.networkDevices.first?.macAddress.string == c.macAddress)
    #expect(cfg.bootLoader is VZMacOSBootLoader && cfg.platform is VZMacPlatformConfiguration)
}

@Test func missingDiskThrows() throws {
    let lib = makeLibrary()
    let c = try makeStoppedVM(in: lib, name: "x")
    try FileManager.default.removeItem(at: lib.bundle(for: c.id).diskURL)
    #expect(throws: PocketVMError.missingFile("disk.img")) {
        try ConfigBuilder.build(bundle: lib.bundle(for: c.id), config: c)
    }
}

@Test func macOSBundleWithoutHardwareModelThrows() throws {
    let lib = makeLibrary()
    let c = lib.newConfig(name: "m", cpu: 4, memoryGB: 8, diskGB: 64)
    let b = try lib.prepareBundle(for: c, freeGB: 500)
    #expect(throws: PocketVMError.missingFile("HardwareModel")) { try ConfigBuilder.build(bundle: b, config: c) }
}
