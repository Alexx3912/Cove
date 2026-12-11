import Foundation
import Testing
@testable import PocketVMCore

@Test func macDefaultsOnBigHost() {
    #expect(HostInfo.defaults(host: .init(cpuCount: 10, memoryGB: 24)) == (4, 8, 64))
}

@Test func macDefaultsClampOn8GBAir() {
    #expect(HostInfo.defaults(host: .init(cpuCount: 8, memoryGB: 8)).memoryGB == 4)
}

@Test func cpuDefaultNeverExceedsHost() {
    #expect(HostInfo.defaults(host: .init(cpuCount: 2, memoryGB: 16)).cpu == 2)
}

@Test func ranges() {
    #expect(HostInfo.memoryRange(host: .init(cpuCount: 8, memoryGB: 24)) == 2...20)
    #expect(HostInfo.memoryRange(host: .init(cpuCount: 8, memoryGB: 4)) == 2...2)
    #expect(HostInfo.cpuRange(host: .init(cpuCount: 8, memoryGB: 24)) == 1...8)
    #expect(HostInfo.diskRange == 40...2000)
}

@Test func requiredFreeSpace() {
    #expect(HostInfo.requiredFreeGB == 40)
}

@Test func freeSpaceCheck() throws {
    try HostInfo.ensureFreeSpace(neededGB: 40, freeGB: 41)
    #expect(throws: PocketVMError.notEnoughDisk(neededGB: 40, freeGB: 12)) {
        try HostInfo.ensureFreeSpace(neededGB: 40, freeGB: 12)
    }
}

@Test func currentHostIsSane() {
    let h = HostInfo.current
    #expect(h.cpuCount >= 1)
    #expect(h.memoryGB >= 1)
    #expect(HostInfo.freeDiskGB(at: FileManager.default.temporaryDirectory) > 0)
}
