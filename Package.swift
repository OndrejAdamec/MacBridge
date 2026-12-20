// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MacBridge",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacBridge", targets: ["MacBridge"]),
        .library(name: "MacBridgeCore", targets: ["MacBridgeCore"]),
    ],
    targets: [
        // Čistá logika bez UI a bez systémových vstupů – testovatelná.
        .target(name: "MacBridgeCore"),
        // Menu bar aplikace: SwiftUI, CoreBluetooth, CGEventTap, CGEvent.
        .executableTarget(
            name: "MacBridge",
            dependencies: ["MacBridgeCore"],
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
            ]
        ),
        .testTarget(name: "MacBridgeCoreTests", dependencies: ["MacBridgeCore"]),
    ]
)
