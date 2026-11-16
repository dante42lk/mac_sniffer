// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacSniffer",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SnifferCore", targets: ["SnifferCore"]),
        .executable(name: "MacSniffer", targets: ["MacSniffer"]),
    ],
    targets: [
        .target(name: "SnifferCore"),
        .executableTarget(name: "MacSniffer", dependencies: ["SnifferCore"]),
        .testTarget(name: "SnifferCoreTests", dependencies: ["SnifferCore"]),
        .testTarget(name: "MacSnifferTests", dependencies: ["MacSniffer"]),
    ],
    swiftLanguageModes: [.v6]
)
