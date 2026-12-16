// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SystemSentinel",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that decides: sampling, detection, policy, safety, killing. No UI.
        .target(name: "SentinelCore"),
        // The menu bar app. Thin: it renders SentinelCore's state and forwards clicks.
        .executableTarget(name: "SystemSentinel", dependencies: ["SentinelCore"]),
        // Proof of concept for fleet metrics (metrics/README.md). Not shipped in the app.
        .executableTarget(name: "MetricsProbe", dependencies: ["SentinelCore"]),
        // MCP server: lets an AI assistant ask this Mac what System Sentinel sees. Read-only.
        // Shipped in the app bundle as Contents/MacOS/sentinel-mcp.
        .executableTarget(name: "SentinelMCP", dependencies: ["SentinelCore"]),
        // Packet capture helper: a root launchd daemon the app registers with SMAppService, approved
        // once by an admin or by MDM. One fixed, headers-only, 60 s capture; nothing else.
        // Shipped as Contents/MacOS/sentinel-capture.
        .executableTarget(name: "SentinelCapture", dependencies: ["SentinelCore"]),
        .testTarget(name: "SentinelCoreTests", dependencies: ["SentinelCore"]),
    ]
)
