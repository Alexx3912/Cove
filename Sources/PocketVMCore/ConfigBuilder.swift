import Foundation
import Virtualization

/// Turns a VM folder + settings into a Virtualization.framework configuration.
public enum ConfigBuilder {
    /// - Parameter macHardwareModel: lets the installer supply the model before `HardwareModel` is read back.
    public static func build(bundle: VMBundle, config: VMConfig,
                             macHardwareModel: VZMacHardwareModel? = nil) throws -> VZVirtualMachineConfiguration {
        let vz = VZVirtualMachineConfiguration()
        vz.cpuCount = config.cpuCount
        vz.memorySize = UInt64(config.memoryGB) * bytesPerGB

        try require(bundle.diskURL)
        let disk = try VZDiskImageStorageDeviceAttachment(url: bundle.diskURL, readOnly: false,
                                                          cachingMode: .automatic, synchronizationMode: .full)
        vz.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: disk)]

        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        if let mac = VZMACAddress(string: config.macAddress) { network.macAddress = mac }
        vz.networkDevices = [network]

        let sound = VZVirtioSoundDeviceConfiguration()
        let output = VZVirtioSoundDeviceOutputStreamConfiguration()
        output.sink = VZHostAudioOutputStreamSink()
        sound.streams = [output]
        vz.audioDevices = [sound]

        vz.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        vz.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        let platform = VZMacPlatformConfiguration()
        if let model = macHardwareModel {
            platform.hardwareModel = model
        } else {
            try require(bundle.hardwareModelURL)
            guard let model = VZMacHardwareModel(dataRepresentation: try Data(contentsOf: bundle.hardwareModelURL)) else {
                throw PocketVMError.missingFile("HardwareModel")
            }
            platform.hardwareModel = model
        }
        try require(bundle.machineIdentifierURL)
        guard let id = VZMacMachineIdentifier(dataRepresentation: try Data(contentsOf: bundle.machineIdentifierURL)) else {
            throw PocketVMError.missingFile("MachineIdentifier")
        }
        platform.machineIdentifier = id
        try require(bundle.auxiliaryStorageURL)
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: bundle.auxiliaryStorageURL)
        vz.platform = platform
        vz.bootLoader = VZMacOSBootLoader()

        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 1920, heightInPixels: 1200, pixelsPerInch: 144)]
        vz.graphicsDevices = [graphics]
        vz.keyboards = [VZMacKeyboardConfiguration()]
        vz.pointingDevices = [VZMacTrackpadConfiguration(), VZUSBScreenCoordinatePointingDeviceConfiguration()]
        return vz
    }

    private static func require(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PocketVMError.missingFile(url.lastPathComponent)
        }
    }
}
