import Foundation
import Testing
@testable import PocketVMCore

@Test func configRoundTripsThroughJSON() throws {
    let c = VMConfig(id: UUID(), name: "Test", cpuCount: 2, memoryGB: 4, diskGB: 32,
                     macAddress: "02:00:00:00:00:01", installed: true,
                     createdAt: Date(timeIntervalSince1970: 1_000))
    let data = try JSONEncoder().encode(c)
    #expect(try JSONDecoder().decode(VMConfig.self, from: data) == c)
}

@Test func configForAnotherOperatingSystemIsNotReadable() throws {
    let c = VMConfig(id: UUID(), name: "Old", cpuCount: 2, memoryGB: 4, diskGB: 32,
                     macAddress: "02:00:00:00:00:01", installed: true, createdAt: Date(timeIntervalSince1970: 1_000))
    let json = try #require(String(data: JSONEncoder().encode(c), encoding: .utf8))
    #expect(json.contains("\"os\":\"macOS\""))
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(VMConfig.self, from: Data(json.replacingOccurrences(of: "\"macOS\"", with: "\"linux\"").utf8))
    }
}

@Test func configWrittenByAnOlderVersionStillLoads() throws {
    let old = #"{"cpuCount":4,"createdAt":816211177.6,"diskGB":64,"id":"042DCD92-3DF5-47BF-9428-C47AA69C5219","installed":true,"isoPath":"/tmp/x.iso","macAddress":"aa:e1:8f:f8:65:85","memoryGB":8,"name":"macOS","os":"macOS"}"#
    #expect(try JSONDecoder().decode(VMConfig.self, from: Data(old.utf8)).name == "macOS")
}

@Test func errorsArePlainEnglish() {
    #expect(PocketVMError.tooManyMacVMs.errorDescription!.contains("only 2 macOS desktops"))
    #expect(PocketVMError.notEnoughDisk(neededGB: 40, freeGB: 12).errorDescription!.contains("40 GB"))
}
