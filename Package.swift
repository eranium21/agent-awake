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

// Usage observations: a separate command line tool that the app does not depend on.
package.products.append(.executable(name: "agent-awake-usage", targets: ["agent-awake-usage"]))
package.targets += [
    .target(name: "AgentAwakeUsage"),
    .executableTarget(name: "agent-awake-usage", dependencies: ["AgentAwakeUsage"]),
    .testTarget(name: "AgentAwakeUsageTests", dependencies: ["AgentAwakeUsage"])
]
