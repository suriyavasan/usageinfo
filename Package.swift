// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UsageInfo",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "UsageInfoCore", targets: ["UsageInfoCore"]),
        .executable(name: "UsageInfoApp", targets: ["UsageInfoApp"]),
        .executable(name: "usageinfo", targets: ["UsageInfoCLI"])
    ],
    targets: [
        .target(
            name: "UsageInfoCore",
            path: "Sources/UsageInfoCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "UsageInfoApp",
            dependencies: ["UsageInfoCore"],
            path: "Sources/UsageInfoApp"
        ),
        .executableTarget(
            name: "UsageInfoCLI",
            dependencies: ["UsageInfoCore"],
            path: "Sources/UsageInfoCLI"
        ),
        .testTarget(
            name: "UsageInfoCoreTests",
            dependencies: ["UsageInfoCore"],
            path: "Tests/UsageInfoCoreTests"
        )
    ]
)
