// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AgentDock",
    platforms: [.macOS(.v14)],
    targets: [
        // Finds running claude processes and the terminals they're on. Shared by the app and the hook.
        .target(name: "ClaudeProcess", path: "Sources/ClaudeProcess"),
        // The sidebar app (menu-bar-less, lives on the left screen edge).
        .executableTarget(name: "AgentDock", dependencies: ["ClaudeProcess"], path: "Sources/AgentDock"),
        // Tiny helper Claude Code runs on each hook event; appends one line to the event log.
        .executableTarget(name: "agent-dock-hook", dependencies: ["ClaudeProcess"], path: "Sources/AgentDockHook"),
        // Swift Testing. Run with scripts/tests.sh (plain `swift test` needs Xcode for the macros).
        .testTarget(name: "AgentDockTests", dependencies: ["AgentDock", "agent-dock-hook", "ClaudeProcess"],
                    path: "Tests/AgentDockTests"),
    ]
)
