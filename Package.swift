// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Documents",
    platforms: [.macOS(.v15)],
    targets: [
        // The shelf file, shared by the app and the connector program.
        .target(
            name: "DocumentsCore",
            path: "Sources/DocumentsCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "DocumentsApp",
            dependencies: ["DocumentsCore"],
            path: "Sources/DocumentsApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The Claude connector: an MCP server Claude starts and talks to.
        .executableTarget(
            name: "documents-mcp",
            dependencies: ["DocumentsCore"],
            path: "Sources/documents-mcp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DocumentsTests",
            dependencies: ["DocumentsCore", "DocumentsApp"],
            path: "Tests/DocumentsTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
