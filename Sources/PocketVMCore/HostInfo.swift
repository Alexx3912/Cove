import Foundation
import Virtualization

/// The parts of the host Mac that limit VM settings.
public struct HostLimits: Equatable, Sendable {
    public var cpuCount: Int
    public var memoryGB: Int

    public init(cpuCount: Int, memoryGB: Int) {
        self.cpuCount = cpuCount
        self.memoryGB = memoryGB
    }
}

/// Host checks, setting ranges and sensible defaults.
public enum HostInfo {
    public static var current: HostLimits {
        let info = ProcessInfo.processInfo
        return HostLimits(cpuCount: info.activeProcessorCount,
                          memoryGB: Int(info.physicalMemory / 1_073_741_824))
    }

    public static var isVirtualizationSupported: Bool { VZVirtualMachine.isSupported }

    /// Free space (GB) on the volume holding `url`, counting space macOS can purge for important data.
    public static func freeDiskGB(at url: URL) -> Int {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let bytes = values?.volumeAvailableCapacityForImportantUsage ?? 0
        return Int(bytes / 1_073_741_824)
    }

    public static func cpuRange(host: HostLimits) -> ClosedRange<Int> {
        1...max(1, host.cpuCount)
    }

    /// Leaves at least 4 GB for the host Mac.
    public static func memoryRange(host: HostLimits) -> ClosedRange<Int> {
        2...max(2, host.memoryGB - 4)
    }

    public static let diskRange = 40...2000

    public static func defaults(host: HostLimits) -> (cpu: Int, memoryGB: Int, diskGB: Int) {
        (cpu: clamp(4, cpuRange(host: host)),
         memoryGB: clamp(8, memoryRange(host: host)),
         diskGB: clamp(64, diskRange))
    }

    /// Free space needed before creating a VM (not counting a downloaded macOS installer).
    public static let requiredFreeGB = 40

    /// Free space needed before downloading macOS: the installer (~25 GB) plus room to install it.
    public static let requiredFreeGBForMacDownload = 70

    public static func ensureFreeSpace(neededGB: Int, freeGB: Int) throws {
        if freeGB < neededGB {
            throw PocketVMError.notEnoughDisk(neededGB: neededGB, freeGB: freeGB)
        }
    }

    static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
