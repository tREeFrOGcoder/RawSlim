// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RawSlimCore",
    platforms: [.iOS("27.3"), .macOS(.v15)],
    products: [.library(name: "RawSlimCore", targets: ["RawSlimCore"])],
    targets: [
        .target(name: "RawSlimCore"),
        .testTarget(name: "RawSlimCoreTests", dependencies: ["RawSlimCore"]),
    ]
)
