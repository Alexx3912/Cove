import Foundation
import Virtualization

/// All VMs stored in one folder: list, create, update, clone, delete.
public final class VMLibrary: @unchecked Sendable {
    public let rootURL: URL
    private let trash: (URL) throws -> Void

    public init(rootURL: URL,
                trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.rootURL = rootURL
        self.trash = trash
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Cove/Desktops", directoryHint: .isDirectory)
    }

    /// Earlier versions kept everything in "PocketVM/VMs". Moves it to `defaultRoot` once, if nothing is there yet.
    public static func moveOldDefaultRoot() {
        let fm = FileManager.default
        let root = defaultRoot
        let old = root.deletingLastPathComponent().deletingLastPathComponent().appending(path: "PocketVM/VMs", directoryHint: .isDirectory)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: root.path) else { return }
        try? fm.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? fm.moveItem(at: old, to: root)) != nil else { return }
        let parent = old.deletingLastPathComponent()
        if let left = try? fm.contentsOfDirectory(atPath: parent.path), left.allSatisfy({ $0 == ".DS_Store" }) {
            try? fm.removeItem(at: parent)
        }
    }

    /// Every readable VM, oldest first. Folders without a valid config, or whose folder name
    /// doesn't match the config's id (e.g. a Finder "copy"), are skipped.
    public func list() -> [VMConfig] {
        validBundles().map(\.config).sorted { $0.createdAt < $1.createdAt }
    }

    /// Permanently removes VMs whose macOS install never finished (the app quit or crashed mid-install).
    /// Call only at launch, when no install can be running. Returns the removed ids.
    @discardableResult
    public func removeIncompleteBundles() -> [UUID] {
        let incomplete = validBundles().filter { !$0.config.installed }.map(\.config.id)
        incomplete.forEach(removeBundle(id:))
        return incomplete
    }

    private func validBundles() -> [(url: URL, config: VMConfig)] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
        return entries.compactMap { url in
            guard let config = try? VMBundle(url: url).loadConfig(),
                  url.lastPathComponent == config.id.uuidString else { return nil }
            return (url, config)
        }
    }

    public func bundle(for id: UUID) -> VMBundle {
        VMBundle(url: rootURL.appending(path: id.uuidString, directoryHint: .isDirectory))
    }

    public func newConfig(name: String, cpu: Int, memoryGB: Int, diskGB: Int) -> VMConfig {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return VMConfig(id: UUID(), name: trimmed.isEmpty ? "macOS desktop" : trimmed,
                        cpuCount: cpu, memoryGB: memoryGB, diskGB: diskGB,
                        macAddress: VZMACAddress.randomLocallyAdministered().string,
                        installed: false, createdAt: Date())
    }

    /// Checks free space, then creates the VM folder, its config and sparse disk.
    /// `freeGB: nil` measures the real volume. `neededGB: nil` uses the usual amount for a new install.
    public func prepareBundle(for config: VMConfig, freeGB: Int?, neededGB: Int? = nil) throws -> VMBundle {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let free = freeGB ?? HostInfo.freeDiskGB(at: rootURL)
        try HostInfo.ensureFreeSpace(neededGB: neededGB ?? HostInfo.requiredFreeGB, freeGB: free)
        let b = bundle(for: config.id)
        do {
            try FileManager.default.createDirectory(at: b.url, withIntermediateDirectories: false)
            try b.save(config)
            try b.createDisk(sizeGB: config.diskGB)
        } catch {
            removeBundle(id: config.id)
            throw error
        }
        return b
    }

    /// Saves new settings. A bigger `diskGB` grows the disk image.
    public func update(_ config: VMConfig) throws {
        let b = bundle(for: config.id)
        let old = try b.loadConfig()
        if config.diskGB > old.diskGB {
            try b.createDisk(sizeGB: config.diskGB)
        }
        try b.save(config)
    }

    /// Instant APFS copy with a fresh id, name, MAC address and machine identifier.
    public func clone(id: UUID) throws -> VMConfig {
        let source = bundle(for: id)
        var config = try source.loadConfig()
        config.id = UUID()
        config.name = "\(config.name) copy"
        config.macAddress = VZMACAddress.randomLocallyAdministered().string
        config.createdAt = Date()
        let dest = bundle(for: config.id)
        do {
            try FileManager.default.copyItem(at: source.url, to: dest.url)
            try VZMacMachineIdentifier().dataRepresentation.write(to: dest.machineIdentifierURL)
            try dest.save(config)
        } catch {
            removeBundle(id: config.id)
            throw error
        }
        return config
    }

    /// Moves the VM folder to the Trash.
    public func delete(id: UUID) throws {
        try trash(bundle(for: id).url)
    }

    /// Permanently removes a VM folder. Only for cleaning up a failed create.
    public func removeBundle(id: UUID) {
        try? FileManager.default.removeItem(at: bundle(for: id).url)
    }
}
