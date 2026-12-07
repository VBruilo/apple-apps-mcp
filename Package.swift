// swift-tools-version:6.1
import Foundation
import PackageDescription

// Absolute path to the Info.plist that gets embedded into the binary.
// macOS needs the usage descriptions in it before it grants Reminders/Calendar access.
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let infoPlist = "\(packageRoot)/Support/Info.plist"

let package = Package(
    name: "RemindersCalendarMCP",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Pinned exactly so a rebuild never picks up an unexpected SDK change.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")
    ],
    targets: [
        .executableTarget(
            name: "reminders-calendar-mcp",
            dependencies: [.product(name: "MCP", package: "swift-sdk")],
            path: "Sources/RemindersCalendarMCP",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", infoPlist,
                ])
            ]
        )
    ]
)
