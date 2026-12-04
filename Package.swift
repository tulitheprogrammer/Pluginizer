// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PluginScannerEngine",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "PluginFileManager",
            path: "Sources/PluginFileManager"
        ),
        .target(
            name: "PluginRegistry",
            dependencies: ["PluginFileManager"],
            path: "Sources/PluginRegistry"
        ),
        .executableTarget(
            name: "PluginScannerEngine",
            dependencies: ["PluginFileManager", "PluginRegistry"],
            path: "Sources/PluginScannerEngine"
        ),
        .executableTarget(
            name: "PluginizerApp",
            dependencies: ["PluginFileManager", "PluginRegistry"],
            path: "Sources/PluginizerApp",
            exclude: ["PluginizerApp.entitlements"]
        ),

        .testTarget(
            name: "PluginizerAppTests",
            dependencies: ["PluginizerApp"],
            path: "Tests/PluginizerAppTests"
        ),

        .testTarget(
            name: "PluginFileManagerTests",
            dependencies: ["PluginFileManager"],
            path: "Tests/PluginFileManagerTests"
        ),

        .testTarget(
            name: "PluginRegistryTests",
            dependencies: ["PluginRegistry"],
            path: "Tests/PluginRegistryTests"
        ),
    ]
)
