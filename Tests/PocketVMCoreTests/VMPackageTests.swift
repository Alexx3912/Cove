import Foundation
import Testing
import Virtualization
import zlib
@testable import PocketVMCore

private let GB: UInt64 = 1_073_741_824

private func makeLibrary() -> VMLibrary {
    VMLibrary(rootURL: tempDir(), trash: { try FileManager.default.removeItem(at: $0) })
}

private func write(_ data: Data, to url: URL, at offset: UInt64) throws {
    let h = try FileHandle(forWritingTo: url); defer { try? h.close() }
    try h.seek(toOffset: offset); try h.write(contentsOf: data)
}

private func read(_ url: URL, at offset: UInt64, count: Int) throws -> Data {
    let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
    try h.seek(toOffset: offset); return try h.read(upToCount: count) ?? Data()
}

private func isEmptyFolder(_ url: URL) -> Bool {
    ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).isEmpty
}

private let tailOffset = 5 * GB + 123

/// A stopped VM with recognisable data on its disk.
private func sourceVM(cpu: Int = 2, memoryGB: Int = 4) throws -> (lib: VMLibrary, config: VMConfig, head: Data, tail: Data) {
    let lib = makeLibrary()
    let c = try makeStoppedVM(in: lib, name: "Fresh Mac", cpu: cpu, memoryGB: memoryGB)
    var rng = SystemRandomNumberGenerator()
    let head = Data((0..<300_000).map { _ in UInt8.random(in: 0...255, using: &rng) }) // incompressible
    let tail = Data("hello from deep in the disk".utf8)
    try write(head, to: lib.bundle(for: c.id).diskURL, at: 0)
    try write(tail, to: lib.bundle(for: c.id).diskURL, at: tailOffset)
    return (lib, c, head, tail)
}

private func exported(_ vm: (lib: VMLibrary, config: VMConfig, head: Data, tail: Data)) throws -> URL {
    let pkg = tempDir().appending(path: "Fresh Mac.cove")
    try VMPackage.export(bundle: vm.lib.bundle(for: vm.config.id), config: vm.config, to: pkg, progress: { _ in })
    return pkg
}

private let bigHost = HostLimits(cpuCount: 8, memoryGB: 16)

@Test func exportThenImportReproducesTheVM() throws {
    let vm = try sourceVM()
    let pkg = try exported(vm)
    #expect(try pkg.resourceValues(forKeys: [.fileSizeKey]).fileSize! < 2_000_000) // 8 GB disk, tiny file

    let dest = makeLibrary()
    let imported = try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    #expect(imported.name == "Fresh Mac" && imported.os == .macOS)
    #expect(imported.cpuCount == 2 && imported.memoryGB == 4 && imported.diskGB == 8)
    #expect(imported.installed)
    #expect(imported.id != vm.config.id && imported.macAddress != vm.config.macAddress)

    let a = vm.lib.bundle(for: vm.config.id), b = dest.bundle(for: imported.id)
    #expect(try b.diskURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(8 * GB))
    #expect(try read(b.diskURL, at: 0, count: vm.head.count) == vm.head)
    #expect(try read(b.diskURL, at: tailOffset, count: vm.tail.count) == vm.tail)
    #expect(try b.diskURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize! < 20_000_000) // still sparse
    #expect(try Data(contentsOf: b.hardwareModelURL) == Data(contentsOf: a.hardwareModelURL))
    #expect(try Data(contentsOf: b.auxiliaryStorageURL) == Data(contentsOf: a.auxiliaryStorageURL))
    #expect(try Data(contentsOf: b.machineIdentifierURL) != Data(contentsOf: a.machineIdentifierURL))
    #expect(dest.list().map(\.id) == [imported.id])
    _ = try ConfigBuilder.build(bundle: b, config: imported) // importable into a real VM configuration
}

@Test func packageCarriesNoIdentity() throws {
    let vm = try sourceVM()
    let bytes = try Data(contentsOf: exported(vm))
    for secret in [vm.config.id.uuidString, vm.config.macAddress] {
        #expect(bytes.range(of: Data(secret.utf8)) == nil, "package leaks \(secret)")
    }
    let machineID = try Data(contentsOf: vm.lib.bundle(for: vm.config.id).machineIdentifierURL)
    #expect(bytes.range(of: machineID) == nil)
}

@Test func readInfoDescribesThePackage() throws {
    let info = try VMPackage.readInfo(at: exported(sourceVM()))
    #expect(info.name == "Fresh Mac" && info.os == .macOS && info.diskGB == 8)
    #expect(info.dataBytes > 0 && info.dataBytes <= 2 * 4 * 1024 * 1024)
    #expect(info.neededFreeGB == 3)
}

@Test func truncatedPackageIsRejectedAndLeavesNothing() throws {
    let pkg = try exported(sourceVM())
    let data = try Data(contentsOf: pkg)
    try data.prefix(data.count - 100).write(to: pkg)
    let dest = makeLibrary()
    #expect(throws: PocketVMError.self) {
        try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    }
    #expect(isEmptyFolder(dest.rootURL))
}

@Test func corruptedPackageIsRejectedAndLeavesNothing() throws {
    let pkg = try exported(sourceVM())
    var data = try Data(contentsOf: pkg)
    data[data.count - 150_000] ^= 0xFF // inside the first disk chunk
    try data.write(to: pkg)
    let dest = makeLibrary()
    #expect(throws: PocketVMError.self) {
        try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    }
    #expect(isEmptyFolder(dest.rootURL))
}

@Test func fileThatIsNotAPackageIsRejected() throws {
    let junk = tempDir().appending(path: "holiday.cove")
    try Data(repeating: 0x41, count: 10_000).write(to: junk)
    #expect(throws: PocketVMError.self) { try VMPackage.readInfo(at: junk) }
    try Data().write(to: junk)
    #expect(throws: PocketVMError.self) { try VMPackage.readInfo(at: junk) }
}

@Test func importClampsCPUAndMemoryToThisMac() throws {
    let pkg = try exported(sourceVM(cpu: 8, memoryGB: 16))
    let imported = try VMPackage.importPackage(at: pkg, into: makeLibrary(), host: .init(cpuCount: 4, memoryGB: 8),
                                               freeGB: 500, progress: { _ in })
    #expect(imported.cpuCount == 4 && imported.memoryGB == 4)
}

@Test func importRefusedWhenDiskIsFull() throws {
    let pkg = try exported(sourceVM())
    let dest = makeLibrary()
    #expect(throws: PocketVMError.notEnoughDisk(neededGB: 3, freeGB: 1)) {
        try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 1, progress: { _ in })
    }
    #expect(isEmptyFolder(dest.rootURL))
}

@Test func cancelledExportLeavesNoFile() throws {
    let vm = try sourceVM()
    let dir = tempDir()
    #expect(throws: CancellationError.self) {
        try VMPackage.export(bundle: vm.lib.bundle(for: vm.config.id), config: vm.config,
                             to: dir.appending(path: "x.cove"), progress: { _ in }, isCancelled: { true })
    }
    #expect(isEmptyFolder(dir))
}

@Test func cancelledImportLeavesNothing() throws {
    let pkg = try exported(sourceVM())
    let dest = makeLibrary()
    #expect(throws: CancellationError.self) {
        try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in }, isCancelled: { true })
    }
    #expect(isEmptyFolder(dest.rootURL))
}

@Test func unfinishedVMCannotBeExported() throws {
    let lib = makeLibrary()
    let half = lib.newConfig(name: "half", cpu: 4, memoryGB: 8, diskGB: 64)
    let b = try lib.prepareBundle(for: half, freeGB: 500)
    let dir = tempDir()
    #expect(throws: PocketVMError.installIncomplete) {
        try VMPackage.export(bundle: b, config: half, to: dir.appending(path: "x.cove"), progress: { _ in })
    }
    #expect(isEmptyFolder(dir))
}

// MARK: Byte-exact round trips on awkward disks

private func filesAreIdentical(_ a: URL, _ b: URL) throws -> Bool {
    let x = try FileHandle(forReadingFrom: a), y = try FileHandle(forReadingFrom: b)
    defer { try? x.close(); try? y.close() }
    while true {
        let p = try x.read(upToCount: 8 << 20) ?? Data(), q = try y.read(upToCount: 8 << 20) ?? Data()
        if p != q { return false }
        if p.isEmpty { return true }
    }
}

private let MiB: UInt64 = 1024 * 1024
private let awkwardDisks: [[UInt64]] = [
    [],                                   // nothing but empty space
    [GB - 1],                             // data in the very last byte
    [4 * MiB - 3],                        // data straddling a chunk boundary
    [0, 4 * MiB, 8 * MiB - 1],            // neighbouring chunks
    [GB / 2, GB / 2 + 4096, GB - 4096],
]

@Test(arguments: awkwardDisks)
func roundTripKeepsEveryByte(offsets: [UInt64]) throws {
    let lib = makeLibrary()
    let c = try makeStoppedVM(in: lib, name: "edge", cpu: 2, memoryGB: 4, diskGB: 1)
    for (i, offset) in offsets.enumerated() {
        let room = Int(min(10, GB - offset))
        try write(Data(repeating: UInt8(i + 1), count: room), to: lib.bundle(for: c.id).diskURL, at: offset)
    }
    let pkg = tempDir().appending(path: "edge.cove")
    try VMPackage.export(bundle: lib.bundle(for: c.id), config: c, to: pkg, progress: { _ in })
    let dest = makeLibrary()
    let imported = try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    #expect(try filesAreIdentical(lib.bundle(for: c.id).diskURL, dest.bundle(for: imported.id).diskURL))
}

@Test func exportFailsIfTheDiskChangesMeanwhile() throws {
    let vm = try sourceVM()
    let disk = vm.lib.bundle(for: vm.config.id).diskURL
    let dir = tempDir()
    #expect(throws: PocketVMError.vmChangedDuringExport) {
        try VMPackage.export(bundle: vm.lib.bundle(for: vm.config.id), config: vm.config,
                             to: dir.appending(path: "x.cove"),
                             progress: { _ in try? write(Data("guest wrote this".utf8), to: disk, at: 2 * GB) })
    }
    #expect(isEmptyFolder(dir))
}

// MARK: Damage that must be noticed (a USB stick can flip bits)

private func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

private func crc(_ data: Data, seed: UInt = 0) -> UInt32 {
    data.withUnsafeBytes { UInt32(truncatingIfNeeded: crc32(seed, $0.bindMemory(to: UInt8.self).baseAddress, uInt(data.count))) }
}

private func readLE32(_ data: Data, _ at: Int) -> Int {
    Int(data[at]) | Int(data[at + 1]) << 8 | Int(data[at + 2]) << 16 | Int(data[at + 3]) << 24
}

/// Imports `pkg`, expecting a refusal that leaves nothing behind.
private func expectRefused(_ pkg: URL, sourceLocation: SourceLocation = #_sourceLocation) {
    let dest = makeLibrary()
    #expect(throws: PocketVMError.self, sourceLocation: sourceLocation) {
        try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    }
    #expect(isEmptyFolder(dest.rootURL), sourceLocation: sourceLocation)
}

@Test func trailerThatUnderstatesTheDataIsRejected() throws {
    // The free-space check relies on the trailer; a file must not be able to lie about how much it writes.
    let pkg = try exported(sourceVM())
    var data = try Data(contentsOf: pkg)
    data.replaceSubrange((data.count - 8)..., with: le(UInt64(0)))
    try data.write(to: pkg)
    expectRefused(pkg)
}

@Test func trailerThatOverstatesTheDataIsRejected() throws {
    let pkg = try exported(sourceVM())
    var data = try Data(contentsOf: pkg)
    data.replaceSubrange((data.count - 8)..., with: le(UInt64(64 * 1024 * 1024)))
    try data.write(to: pkg)
    expectRefused(pkg)
}

@Test func damagedSmallFileIsRejected() throws {
    let pkg = try exported(sourceVM())
    var data = try Data(contentsOf: pkg)
    let smallFilesStart = 8 + 4 + readLE32(data, 8) + 4
    data[smallFilesStart + 100] ^= 0x01
    try data.write(to: pkg)
    expectRefused(pkg)
}

@Test func damagedHeaderIsRejected() throws {
    let pkg = try exported(sourceVM())
    var data = try Data(contentsOf: pkg)
    let name = try #require(data.range(of: Data("Fresh Mac".utf8)))
    data[name.lowerBound] = UInt8(ascii: "G") // still valid JSON, different name
    try data.write(to: pkg)
    expectRefused(pkg)
}

@Test func chunkMovedToAnotherPlaceIsRejected() throws {
    let pkg = try exported(sourceVM())
    var data = try Data(contentsOf: pkg)
    let firstRecord = 8 + 4 + readLE32(data, 8) + 4 + (try smallFilesSize(data))
    #expect(data[firstRecord..<(firstRecord + 8)] == le(UInt64(0)))
    data.replaceSubrange(firstRecord..<(firstRecord + 8), with: le(UInt64(1))) // chunk 0 now claims to be chunk 1
    try data.write(to: pkg)
    expectRefused(pkg)
}

private func smallFilesSize(_ package: Data) throws -> Int {
    let headerLength = readLE32(package, 8)
    let json = try JSONSerialization.jsonObject(with: package[12..<(12 + headerLength)]) as! [String: Any]
    return (json["files"] as! [[String: Any]]).reduce(0) { $0 + ($1["size"] as! NSNumber).intValue }
}

// MARK: Hostile files (a .pocketvm from a stranger's USB stick is untrusted input)

private func craftedPackage(magic: String = "PVMPKG2\n", header: [String: Any], body: Data) throws -> URL {
    let json = try JSONSerialization.data(withJSONObject: header)
    var data = Data(magic.utf8)
    data.append(le(UInt32(json.count)))
    data.append(json)
    data.append(le(crc(json)))
    data.append(body)
    let url = tempDir().appending(path: "crafted.cove")
    try data.write(to: url)
    return url
}

private func entry(_ name: String, _ data: Data) -> [String: Any] {
    ["name": name, "size": data.count, "crc": Int(crc(data))]
}

private func record(index: UInt64, raw: Data) -> Data {
    let check = crc(raw, seed: UInt(crc(le(index))))
    var data = le(index)
    data.append(le(UInt32(raw.count)))
    data.append(le(UInt32(raw.count)))
    data.append(le(check))
    data.append(raw)
    return data
}

private func trailer(chunks: UInt64, dataBytes: UInt64) -> Data {
    var data = le(UInt64.max)
    data.append(le(chunks))
    data.append(le(dataBytes))
    return data
}

private let aux = Data(repeating: 0x5A, count: 16)
/// The small files as they sit in a package body, right after the header.
private let smallFiles = macHardwareModel + aux

private func macHeader(files: [[String: Any]]? = nil) -> [String: Any] {
    ["formatVersion": 2, "name": "x", "os": "macOS", "cpuCount": 2, "memoryGB": 4, "diskGB": 1,
     "diskBytes": Int(GB), "chunkSize": 4 * 1024 * 1024,
     "files": files ?? [entry("HardwareModel", macHardwareModel), entry("AuxiliaryStorage", aux)]]
}

@Test func minimalCraftedPackageImports() throws {
    // Proves the crafted-file helpers build valid packages, so the refusals below are for the stated reason.
    let raw = Data(repeating: 7, count: 4096)
    let pkg = try craftedPackage(header: macHeader(),
                                 body: smallFiles + record(index: 3, raw: raw) + trailer(chunks: 1, dataBytes: 4096))
    let dest = makeLibrary()
    let imported = try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    #expect(try read(dest.bundle(for: imported.id).diskURL, at: 3 * 4 * 1024 * 1024, count: 4096) == raw)
}

@Test func hostileFileNameIsRejected() throws {
    let evil = Data("evil".utf8)
    let pkg = try craftedPackage(header: macHeader(files: [entry("../../evil", evil)]),
                                 body: evil + trailer(chunks: 0, dataBytes: 0))
    let dest = makeLibrary()
    #expect(throws: PocketVMError.self) {
        try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    }
    #expect(isEmptyFolder(dest.rootURL))
    #expect(!FileManager.default.fileExists(atPath: dest.rootURL.deletingLastPathComponent().appending(path: "evil").path))
}

@Test func hostileChunkOutsideTheDiskIsRejected() throws {
    let raw = Data(repeating: 7, count: 4096)
    expectRefused(try craftedPackage(header: macHeader(),
                                     body: smallFiles + record(index: 100_000, raw: raw) + trailer(chunks: 1, dataBytes: 4096)))
}

@Test func repeatedChunkIsRejected() throws {
    let raw = Data(repeating: 7, count: 4096)
    var body = smallFiles
    body.append(record(index: 2, raw: raw))
    body.append(record(index: 2, raw: raw))
    body.append(trailer(chunks: 2, dataBytes: 8192))
    expectRefused(try craftedPackage(header: macHeader(), body: body))
}

@Test func endMarkerBeforeTheEndIsRejected() throws {
    var body = smallFiles
    body.append(le(UInt64.max)) // looks like "no more chunks"...
    body.append(Data(count: 12))
    body.append(Data(repeating: 9, count: 500)) // ...but junk follows
    body.append(trailer(chunks: 0, dataBytes: 0))
    expectRefused(try craftedPackage(header: macHeader(), body: body))
}

@Test func packageFromAnotherVersionIsRejected() throws {
    let body = smallFiles + trailer(chunks: 0, dataBytes: 0)
    for pkg in [try craftedPackage(magic: "PVMPKG1\n", header: macHeader(), body: body),
                try craftedPackage(magic: "PVMPKG9\n", header: macHeader(), body: body)] {
        #expect { try VMPackage.readInfo(at: pkg) } throws: { error in
            error.localizedDescription.contains("different version")
        }
    }
}

@Test func nonsenseDiskSizesAreRejected() throws {
    for change in [["diskBytes": 1, "diskGB": 4096], ["diskBytes": Int(GB) + 100, "diskGB": 2],
                   ["diskBytes": Int(GB), "diskGB": 7], ["diskBytes": 3000 * Int(GB), "diskGB": 3000]] {
        var header = macHeader()
        header.merge(change) { $1 }
        expectRefused(try craftedPackage(header: header, body: smallFiles + trailer(chunks: 0, dataBytes: 0)))
    }
}

@Test func emptySmallFileIsRejected() throws {
    expectRefused(try craftedPackage(header: macHeader(files: [entry("HardwareModel", macHardwareModel), entry("AuxiliaryStorage", Data())]),
                                     body: macHardwareModel + trailer(chunks: 0, dataBytes: 0)))
}

@Test func hostileNameIsCleanedUp() throws {
    var header = macHeader()
    header["name"] = "Nice\u{202E}VM\n\n\u{0}" + String(repeating: "A\n", count: 5000)
    let pkg = try craftedPackage(header: header, body: smallFiles + trailer(chunks: 0, dataBytes: 0))
    let imported = try VMPackage.importPackage(at: pkg, into: makeLibrary(), host: bigHost, freeGB: 500, progress: { _ in })
    #expect(imported.name.count <= 80)
    #expect(imported.name.hasPrefix("NiceVM"))
    #expect(imported.name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) })
}

// MARK: macOS packages

@Test func macPackageWithUnusableHardwareModelIsRefusedBeforeAnythingIsWritten() throws {
    let junk = Data(repeating: 0x33, count: 132), aux = Data(repeating: 1, count: 4096)
    let header = macHeader(files: [entry("HardwareModel", junk), entry("AuxiliaryStorage", aux)])
    let pkg = try craftedPackage(header: header, body: junk + aux + trailer(chunks: 0, dataBytes: 0))
    let dest = makeLibrary()
    #expect(throws: PocketVMError.unsupportedMacVM) {
        try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    }
    #expect(isEmptyFolder(dest.rootURL))
    #expect(throws: PocketVMError.unsupportedMacVM) { try VMPackage.readInfo(at: pkg) }
}

@Test func packageForAnotherOperatingSystemIsRefused() throws {
    // PocketVM used to make Linux packages too; one of those (or any other system) must not be imported.
    for (os, files, body) in [("linux", [entry("NVRAM", aux)], aux), ("linux", macHeader()["files"] as! [[String: Any]], smallFiles),
                              ("windows", macHeader()["files"] as! [[String: Any]], smallFiles)] {
        var header = macHeader(files: files)
        header["os"] = os
        expectRefused(try craftedPackage(header: header, body: body + trailer(chunks: 0, dataBytes: 0)))
    }
}

@Test func macPackageRoundTripsWithAFreshMachineIdentifier() throws {
    let lib = makeLibrary()
    var c = lib.newConfig(name: "Fresh Mac", cpu: 4, memoryGB: 8, diskGB: 64)
    let b = try lib.prepareBundle(for: c, freeGB: 500)
    let aux = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    try macHardwareModel.write(to: b.hardwareModelURL)
    try aux.write(to: b.auxiliaryStorageURL)
    try VZMacMachineIdentifier().dataRepresentation.write(to: b.machineIdentifierURL)
    try write(Data("apfs".utf8), to: b.diskURL, at: 40 * GB)
    c.installed = true
    try b.save(c)

    let pkg = tempDir().appending(path: "mac.cove")
    try VMPackage.export(bundle: b, config: c, to: pkg, progress: { _ in })
    #expect(try Data(contentsOf: pkg).range(of: Data(contentsOf: b.machineIdentifierURL)) == nil)

    let dest = makeLibrary()
    let imported = try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in })
    let d = dest.bundle(for: imported.id)
    #expect(imported.os == .macOS && imported.installed && imported.diskGB == 64)
    #expect(try Data(contentsOf: d.hardwareModelURL) == macHardwareModel)
    #expect(try Data(contentsOf: d.auxiliaryStorageURL) == aux)
    let newID = try Data(contentsOf: d.machineIdentifierURL)
    #expect(newID != (try Data(contentsOf: b.machineIdentifierURL)))
    #expect(VZMacMachineIdentifier(dataRepresentation: newID) != nil)
    #expect(try read(d.diskURL, at: 40 * GB, count: 4) == Data("apfs".utf8))
}

// MARK: Reading the disk's hole map (it must never cause data to be skipped)

private let C: UInt64 = 4 * 1024 * 1024
private let lastChunk: UInt64 = GB / C - 1 // 255 on a 1 GB disk

/// An honest filesystem: sorted data extents [start, end).
private func holeMap(_ extents: [(UInt64, UInt64)]) -> (data: (UInt64) -> VMPackage.Seek, hole: (UInt64) -> VMPackage.Seek) {
    let data: (UInt64) -> VMPackage.Seek = { offset in
        for (start, end) in extents where offset < end { return .at(max(offset, start)) }
        return .end
    }
    let hole: (UInt64) -> VMPackage.Seek = { offset in
        for (start, end) in extents where offset >= start && offset < end { return .at(end) }
        return .at(offset)
    }
    return (data, hole)
}

@Test func holeMapBecomesChunkRanges() {
    let map = holeMap([(0, 10), (100, 200), (2 * C + 5, 2 * C + 6), (GB - 1, GB)])
    let ranges = VMPackage.dataChunkRanges(diskBytes: GB, chunk: C, seekData: map.data, seekHole: map.hole)
    #expect(ranges == [0...0, 2...2, lastChunk...lastChunk])
}

@Test func extentSpanningSeveralChunksIsOneRange() {
    let map = holeMap([(C - 1, 3 * C + 1)])
    #expect(VMPackage.dataChunkRanges(diskBytes: GB, chunk: C, seekData: map.data, seekHole: map.hole) == [0...3])
}

@Test func diskWithNoDataHasNoChunks() {
    #expect(VMPackage.dataChunkRanges(diskBytes: GB, chunk: C, seekData: { _ in .end }, seekHole: { .at($0) }).isEmpty)
}

@Test func filesystemWithoutHoleSupportMeansEverythingIsData() {
    let ranges = VMPackage.dataChunkRanges(diskBytes: GB, chunk: C, seekData: { _ in .failed }, seekHole: { _ in .failed })
    #expect(ranges == [0...lastChunk])
}

@Test(arguments: [VMPackage.Seek.at(0), .at(5 * 1024 * 1024), .at(100), .failed, .end])
func nonsenseHoleAnswerNeverDropsData(answer: VMPackage.Seek) {
    // Data starts at 5 MiB. A hole "at or before" the data start makes no sense: keep everything from there on.
    let ranges = VMPackage.dataChunkRanges(diskBytes: GB, chunk: C, seekData: { _ in .at(5 * 1024 * 1024) }, seekHole: { _ in answer })
    #expect(ranges == [1...lastChunk])
}

@Test func dataAnswerBehindTheQuestionNeverDropsData() {
    // After an honest first extent [0, C), the filesystem answers "data at 0" again: keep the rest.
    let ranges = VMPackage.dataChunkRanges(diskBytes: GB, chunk: C, seekData: { _ in .at(0) }, seekHole: { _ in .at(C) })
    #expect(ranges == [0...0, 1...lastChunk])
}

@Test func dataAnswerBeyondTheDiskNeverDropsData() {
    let ranges = VMPackage.dataChunkRanges(diskBytes: GB, chunk: C, seekData: { _ in .at(GB + 4096) }, seekHole: { .at($0) })
    #expect(ranges == [0...lastChunk])
}

// MARK: Saving over an older file, and running out of room

@Test func olderExportSurvivesAFailedExport() throws {
    let vm = try sourceVM()
    let destination = tempDir().appending(path: "Fresh Mac.cove")
    try Data("the older export".utf8).write(to: destination)
    #expect(throws: CancellationError.self) {
        try VMPackage.export(bundle: vm.lib.bundle(for: vm.config.id), config: vm.config, to: destination,
                             progress: { _ in }, isCancelled: { true })
    }
    #expect(try Data(contentsOf: destination) == Data("the older export".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path) == ["Fresh Mac.cove"])
}

@Test func exportReplacesAnOlderFile() throws {
    let vm = try sourceVM()
    let destination = tempDir().appending(path: "Fresh Mac.cove")
    try Data("the older export".utf8).write(to: destination)
    try VMPackage.export(bundle: vm.lib.bundle(for: vm.config.id), config: vm.config, to: destination, progress: { _ in })
    #expect(try VMPackage.readInfo(at: destination).name == "Fresh Mac")
    #expect(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path) == ["Fresh Mac.cove"])
}

@discardableResult private func run(_ tool: String, _ arguments: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

/// A small scratch disk (APFS, so sparse files work) to run out of space on. Nil if it can't be made here.
private func tinyVolume(megabytes: Int) -> URL? {
    let dir = tempDir()
    let image = dir.appending(path: "tiny.dmg"), mount = dir.appending(path: "mnt")
    try? FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
    guard run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "\(megabytes)m", "-fs", "APFS", "-volname", "tiny", image.path]) == 0,
          run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image.path]) == 0 else { return nil }
    return mount
}

private func eject(_ mount: URL) { run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }

/// A VM whose disk holds `megabytes` of incompressible data.
private func bulkyVM(megabytes: Int) throws -> (lib: VMLibrary, config: VMConfig) {
    let lib = makeLibrary()
    let c = try makeStoppedVM(in: lib, name: "Bulky", cpu: 2, memoryGB: 4, diskGB: 1)
    let random = try #require(FileHandle(forReadingAtPath: "/dev/urandom"))
    defer { try? random.close() }
    try write(try #require(try random.read(upToCount: megabytes * 1024 * 1024)), to: lib.bundle(for: c.id).diskURL, at: 0)
    return (lib, c)
}

@Test func exportToAFullDiskSaysSoAndLeavesNothing() throws {
    guard let volume = tinyVolume(megabytes: 40) else { return }
    defer { eject(volume) }
    let vm = try bulkyVM(megabytes: 80)
    #expect(throws: PocketVMError.destinationFull) {
        try VMPackage.export(bundle: vm.lib.bundle(for: vm.config.id), config: vm.config,
                             to: volume.appending(path: "Bulky.cove"), progress: { _ in })
    }
    let left = try FileManager.default.contentsOfDirectory(atPath: volume.path).filter { !$0.hasPrefix(".") }
    #expect(left.isEmpty)
}

@Test func importThatRunsOutOfRoomSaysSoAndLeavesNothing() throws {
    guard let volume = tinyVolume(megabytes: 40) else { return }
    defer { eject(volume) }
    let vm = try bulkyVM(megabytes: 80)
    let pkg = tempDir().appending(path: "Bulky.cove")
    try VMPackage.export(bundle: vm.lib.bundle(for: vm.config.id), config: vm.config, to: pkg, progress: { _ in })
    let dest = VMLibrary(rootURL: volume.appending(path: "VMs"), trash: { try FileManager.default.removeItem(at: $0) })
    // freeGB: 500 stands in for a Mac whose space ran out after the check (another app filled the disk).
    #expect { try VMPackage.importPackage(at: pkg, into: dest, host: bigHost, freeGB: 500, progress: { _ in }) } throws: { error in
        if case PocketVMError.notEnoughDisk = error { return true }
        return false
    }
    #expect(isEmptyFolder(dest.rootURL))
}

@Test func newFailureMessagesArePlainEnglish() {
    for error in [PocketVMError.destinationFull, .destinationFileTooBig, .diskReadFailed] {
        let text = error.errorDescription ?? ""
        #expect(text.count > 40 && !text.contains("couldn’t be completed") && !text.contains("POSIX"))
    }
    #expect(PocketVMError.destinationFileTooBig.errorDescription!.contains("exFAT"))
}
