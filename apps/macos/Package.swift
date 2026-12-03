// swift-tools-version: 5.10
import PackageDescription

// The Rust core is built by ./build-core.sh into ../../target/release.
// For development the app links that dynamic library in place.
let coreLibraryDirectory = "../../target/release"

/// Compiler settings shared by the hand-written Swift targets.
let strictSettings: [SwiftSetting] = [.enableUpcomingFeature("StrictConcurrency")]

let package = Package(
    name: "Kitte",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kitte", targets: ["Kitte"]),
        .executable(name: "kitte-legacy-spotlight", targets: ["kitte-legacy-spotlight"]),
        .library(name: "KitteCore", targets: ["KitteCore"]),
        .library(name: "KitteUI", targets: ["KitteUI"]),
    ],
    targets: [
        // C module with the UniFFI scaffolding header (generated).
        .target(name: "kitte_ffiFFI", path: "Sources/kitte_ffiFFI"),
        // Generated Swift bindings plus thin Swift conveniences over them.
        .target(
            name: "KitteCore",
            dependencies: ["kitte_ffiFFI"],
            path: "Sources/KitteCore",
            linkerSettings: [
                .unsafeFlags(["-L", coreLibraryDirectory, "-Xlinker", "-rpath", "-Xlinker", coreLibraryDirectory]),
                .linkedLibrary("kitte_ffi"),
            ]
        ),
        // Models, views and the web view wrapper of the app; importable by tests.
        .target(name: "KitteUI", dependencies: ["KitteCore"], path: "Sources/KitteUI", swiftSettings: strictSettings),
        // The SwiftUI app entry point; kept tiny.
        .executableTarget(name: "Kitte", dependencies: ["KitteUI"], path: "Sources/Kitte", swiftSettings: strictSettings),
        // Removes the Spotlight entries of the app's former identity; see package.sh.
        .executableTarget(
            name: "kitte-legacy-spotlight", path: "Sources/KitteLegacySpotlight", swiftSettings: strictSettings),
        .testTarget(name: "KitteCoreTests", dependencies: ["KitteCore"], path: "Tests/KitteCoreTests"),
        .testTarget(
            name: "KitteUITests",
            dependencies: ["KitteUI", "KitteCore"],
            path: "Tests/KitteUITests",
            swiftSettings: strictSettings
        ),
    ]
)
