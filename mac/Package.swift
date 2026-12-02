// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "tablet-bridge",
    platforms: [.macOS(.v15)],
    targets: [
        // Pure logic: the wire protocol, gesture recognition and pen mapping. Tested by replaying
        // recorded tablet input.
        .target(name: "TabletCore"),
        // Turns gestures and pen samples into macOS input events.
        .target(
            name: "MacInput",
            dependencies: ["TabletCore"]
        ),
        // The menu bar app: runs the Android app over adb and drives the pen and gestures.
        .executableTarget(
            name: "TabletBridge",
            dependencies: ["TabletCore", "MacInput"]
        ),
        // The finger gestures alone, read with `getevent` over adb, to use beside VirtualTablet.
        .executableTarget(
            name: "tablet-gestures",
            dependencies: ["TabletCore", "MacInput"]
        ),
        .testTarget(
            name: "TabletCoreTests",
            dependencies: ["TabletCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "MacInputTests",
            dependencies: ["MacInput"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
