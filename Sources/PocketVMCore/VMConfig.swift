import Foundation

/// The operating system a VM runs. PocketVM runs macOS guests only; the value is still written to
/// `config.json` and `.pocketvm` files, so a file that names any other system is refused when read.
public enum GuestOS: String, Codable, Sendable {
    case macOS

    public var displayName: String { "macOS" }
}

/// Everything PocketVM remembers about one VM. Saved as `config.json` in the VM's folder.
public struct VMConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var os: GuestOS
    public var cpuCount: Int
    public var memoryGB: Int
    public var diskGB: Int
    public var macAddress: String
    /// False while a macOS install is still in progress.
    public var installed: Bool
    public var createdAt: Date

    public init(id: UUID, name: String, os: GuestOS = .macOS, cpuCount: Int, memoryGB: Int, diskGB: Int,
                macAddress: String, installed: Bool, createdAt: Date) {
        self.id = id
        self.name = name
        self.os = os
        self.cpuCount = cpuCount
        self.memoryGB = memoryGB
        self.diskGB = diskGB
        self.macAddress = macAddress
        self.installed = installed
        self.createdAt = createdAt
    }
}
