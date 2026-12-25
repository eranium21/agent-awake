// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AgentAwake",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "agent-awake-usage", targets: ["agent-awake-usage"]),
        .executable(name: "AgentAwake", targets: ["AgentAwake"])
    ],
    targets: [
        .target(name: "AgentAwakeUsage"),
        .executableTarget(
            name: "agent-awake-usage",
            dependencies: ["AgentAwakeUsage"]
        ),
        .testTarget(
            name: "AgentAwakeUsageTests",
            dependencies: ["AgentAwakeUsage"]
        ),
        .executableTarget(
            name: "AgentAwake",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit")
            ]
        )
    ]
)
