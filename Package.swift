// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacSweep",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "MacSweepCore", path: "Sources/MacSweepCore"),
        .executableTarget(name: "MacSweep", dependencies: ["MacSweepCore"], path: "Sources/MacSweep"),
        .testTarget(name: "MacSweepCoreTests", dependencies: ["MacSweepCore"], path: "Tests/MacSweepCoreTests"),
    ]
)
