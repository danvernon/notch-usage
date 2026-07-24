// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotchUsage",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ClaudeUsageCore", targets: ["ClaudeUsageCore"]),
        .executable(name: "NotchUsage", targets: ["NotchUsageApp"]),
        .executable(name: "usage-probe", targets: ["UsageProbe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/MrKai77/DynamicNotchKit.git", from: "1.1.0")
    ],
    targets: [
        .target(name: "ClaudeUsageCore"),
        .executableTarget(
            name: "NotchUsageApp",
            dependencies: [
                "ClaudeUsageCore",
                .product(name: "DynamicNotchKit", package: "DynamicNotchKit"),
            ]
        ),
        // Developer tool: decodes the real ~/.claude.json and prints what the
        // app would show. Keeps "does this work on live data?" a one-liner.
        .executableTarget(name: "UsageProbe", dependencies: ["ClaudeUsageCore"]),
        .testTarget(
            name: "ClaudeUsageCoreTests",
            dependencies: ["ClaudeUsageCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
