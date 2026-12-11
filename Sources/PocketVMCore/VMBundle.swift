import Foundation

let bytesPerGB: UInt64 = 1_073_741_824

/// The folder on disk that holds one VM.
public struct VMBundle: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public var configURL: URL { url.appending(path: "config.json") }
    public var diskURL: URL { url.appending(path: "disk.img") }
    public var machineIdentifierURL: URL { url.appending(path: "MachineIdentifier") }
    public var hardwareModelURL: URL { url.appending(path: "HardwareModel") }
    public var auxiliaryStorageURL: URL { url.appending(path: "AuxiliaryStorage") }

    public func loadConfig() throws -> VMConfig {
        try JSONDecoder().decode(VMConfig.self, from: Data(contentsOf: configURL))
    }

    public func save(_ config: VMConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: configURL, options: .atomic)
    }

    /// Creates (or grows) a sparse raw disk image. Never shrinks.
    public func createDisk(sizeGB: Int) throws {
        if !FileManager.default.fileExists(atPath: diskURL.path) {
            FileManager.default.createFile(atPath: diskURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: diskURL)
        defer { try? handle.close() }
        let target = UInt64(sizeGB) * bytesPerGB
        if try handle.seekToEnd() < target {
            try handle.truncate(atOffset: target)
        }
    }
}
