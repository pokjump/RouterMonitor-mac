// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RouterMonitorMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "RouterMonitorCore", targets: ["RouterMonitorCore"]),
        .executable(name: "RouterMonitorApp", targets: ["RouterMonitorApp"]),
        .executable(name: "routermonitor-cli", targets: ["RouterMonitorCLI"]),
    ],
    targets: [
        .systemLibrary(
            name: "CLibXML2",
            path: "Sources/CLibXML2"
        ),
        .target(
            name: "RouterMonitorCore",
            dependencies: ["CLibXML2"],
            path: "Sources/RouterMonitorCore",
            linkerSettings: [
                .linkedLibrary("xml2")
            ]
        ),
        .executableTarget(
            name: "RouterMonitorApp",
            dependencies: ["RouterMonitorCore"],
            path: "Sources/RouterMonitorApp",
            resources: [
                .copy("Resources/index.html")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "RouterMonitorCLI",
            dependencies: ["RouterMonitorCore"],
            path: "Sources/RouterMonitorCLI"
        ),
        .testTarget(
            name: "RouterMonitorCoreTests",
            dependencies: ["RouterMonitorCore"],
            path: "Tests/RouterMonitorCoreTests"
        ),
    ]
)
