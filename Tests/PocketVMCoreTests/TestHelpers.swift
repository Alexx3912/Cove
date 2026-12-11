import Foundation
import Virtualization
@testable import PocketVMCore

/// A fresh, empty temporary directory for one test.
func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "PocketVMTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// The generic hardware-model descriptor Apple's restore image gives every macOS VM (no machine identity in it).
let macHardwareModel = Data(base64Encoded: "YnBsaXN0MDDTAQIDBAQFXxAZRGF0YVJlcHJlc2VudGF0aW9uVmVyc2lvbl8QD1BsYXRmb3JtVmVyc2lvbl8QEk1pbmltdW1TdXBwb3J0ZWRPUxACowYHBxANEAAIDys9UlRYWgAAAAAAAAEBAAAAAAAAAAgAAAAAAAAAAAAAAAAAAABc")!

/// Stand-in for a VM's firmware storage: the right file in the right place, not bootable.
let testAuxiliaryStorage = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

/// A stopped, installed-looking macOS VM made without running an installer: the real folder layout,
/// a fresh machine identifier and an empty sparse disk.
func makeStoppedVM(in lib: VMLibrary, name: String, cpu: Int = 2, memoryGB: Int = 4, diskGB: Int = 8) throws -> VMConfig {
    var c = lib.newConfig(name: name, cpu: cpu, memoryGB: memoryGB, diskGB: diskGB)
    let b = try lib.prepareBundle(for: c, freeGB: 500)
    try macHardwareModel.write(to: b.hardwareModelURL)
    try testAuxiliaryStorage.write(to: b.auxiliaryStorageURL)
    try VZMacMachineIdentifier().dataRepresentation.write(to: b.machineIdentifierURL)
    c.installed = true
    try b.save(c)
    return c
}
