// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MultiMouse",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Shared"),
        .target(name: "VirtualDisplay", linkerSettings: [.linkedFramework("CoreGraphics")]),
        // Named MultiMouseApp because "MultiMouse" and "multimouse" collide on a case-insensitive disk.
        .executableTarget(name: "MultiMouseApp", dependencies: ["Shared", "VirtualDisplay"]),
        .executableTarget(name: "multimouse", dependencies: ["Shared"]),
    ]
)
