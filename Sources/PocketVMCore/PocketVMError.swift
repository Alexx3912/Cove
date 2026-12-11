import Foundation

/// Every error PocketVM shows to a person, worded in plain English.
public enum PocketVMError: LocalizedError, Equatable {
    case virtualizationUnsupported
    case notEnoughDisk(neededGB: Int, freeGB: Int)
    case missingFile(String)
    case unsupportedRestoreImage
    case tooManyMacVMs
    case vmIsRunning
    case downloadFailed(String)
    case badPackage(String)
    case installIncomplete
    case unsupportedMacVM
    case vmChangedDuringExport
    case vmBeingExported
    case destinationFull
    case destinationFileTooBig
    case diskReadFailed

    public var errorDescription: String? {
        switch self {
        case .virtualizationUnsupported:
            return "This Mac can't run Cove. Cove needs an Apple Silicon Mac (M1 or newer) running macOS 14 or later."
        case let .notEnoughDisk(needed, free):
            return "Not enough free disk space. You need about \(needed) GB free; you have \(free) GB."
        case let .missingFile(name):
            return "This desktop is damaged: the file \"\(name)\" is missing. Use Show in Finder to check its folder."
        case .unsupportedRestoreImage:
            return "This Mac can't run that macOS version. Try a newer .ipsw file, or use Download latest macOS."
        case .tooManyMacVMs:
            return "macOS allows only 2 macOS desktops running at once. Stop one first."
        case .vmIsRunning:
            return "This desktop is running. Stop it first, then try again."
        case let .downloadFailed(reason):
            return "The macOS download failed: \(reason)"
        case let .badPackage(reason):
            return "This file can't be imported. \(reason)"
        case .unsupportedMacVM:
            return "This macOS desktop can't run on this Mac's version of macOS. Update macOS in System Settings, then import it again."
        case .vmChangedDuringExport:
            return "The desktop changed while it was being exported, so no file was saved. Make sure the desktop is stopped, then export again."
        case .vmBeingExported:
            return "Cove is exporting this desktop right now. Wait for the export to finish, then start it."
        case .destinationFull:
            return "There isn't enough room where you're saving this file, so nothing was saved. Free up space there, or choose another place."
        case .destinationFileTooBig:
            return "The disk you're saving to can't hold a file this big, so nothing was saved. Older FAT32 sticks stop at 4 GB per file. Use a stick formatted as exFAT, or choose another place."
        case .diskReadFailed:
            return "Cove couldn't read this desktop's disk, so nothing was saved. Use Show in Finder to check that the desktop's files are still there."
        case .installIncomplete:
            return "This desktop's install didn't finish, so it can't be used or exported. Delete it and create a new one."
        }
    }
}
