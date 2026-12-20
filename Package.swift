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
            dependencies: ["MacBridgeCore", "Sparkle"],
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
            ]
        ),
        // Sparkle 2.10.1 – oficiální předsestavený univerzální XCFramework z GitHub Release projektu Sparkle.
        // Připnuto URL + SHA-256 (SwiftPM kontrolní součet ověří při stažení).
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
        ),
        .testTarget(name: "MacBridgeCoreTests", dependencies: ["MacBridgeCore"],
                    resources: [.copy("Fixtures")]),
    ]
)
