// swift-tools-version:6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "PocketVM",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PocketVM", targets: ["PocketVM"]),
        .library(name: "PocketVMCore", targets: ["PocketVMCore"]),
    ],
    targets: [
        .target(name: "PocketVMCore", swiftSettings: v5),
        .executableTarget(name: "PocketVM", dependencies: ["PocketVMCore"], swiftSettings: v5),
        .testTarget(name: "PocketVMCoreTests", dependencies: ["PocketVMCore"], swiftSettings: v5),
        .testTarget(name: "PocketVMAppTests", dependencies: ["PocketVM", "PocketVMCore"], swiftSettings: v5),
    ]
)
