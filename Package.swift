// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AgentAwake",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "AgentAwake", targets: ["AgentAwake"])
    ],
    targets: [
        .executableTarget(
            name: "AgentAwake",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit")
            ]
        )
    ]
)
