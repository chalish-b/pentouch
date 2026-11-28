// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "tablet-gestures",
    platforms: [.macOS(.v15)],
    targets: [
        // Pure parsing and gesture recognition, so it can be tested by replaying recorded tablet input.
        .target(name: "GestureCore"),
        // The command-line tool: reads the tablet over adb and turns gestures into macOS input events.
        .executableTarget(
            name: "tablet-gestures",
            dependencies: ["GestureCore"]
        ),
        .testTarget(
            name: "GestureCoreTests",
            dependencies: ["GestureCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
