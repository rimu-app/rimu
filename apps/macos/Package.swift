// swift-tools-version: 5.10
import PackageDescription

// The Rust core is built by ./build-core.sh into ../../target/release.
// For development the app links that dynamic library in place.
let coreLibraryDirectory = "../../target/release"

/// Compiler settings shared by the hand-written Swift targets.
let strictSettings: [SwiftSetting] = [.enableUpcomingFeature("StrictConcurrency")]

let package = Package(
    name: "Rimu",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Rimu", targets: ["Rimu"]),
        .executable(name: "rimu-legacy-spotlight", targets: ["rimu-legacy-spotlight"]),
        .library(name: "RimuCore", targets: ["RimuCore"]),
        .library(name: "RimuUI", targets: ["RimuUI"]),
    ],
    dependencies: [
        // Updates of the packaged app (the appcast, the download, the install); see docs/architecture.md.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        // C module with the UniFFI scaffolding header (generated).
        .target(name: "rimu_ffiFFI", path: "Sources/rimu_ffiFFI"),
        // Generated Swift bindings plus thin Swift conveniences over them.
        .target(
            name: "RimuCore",
            dependencies: ["rimu_ffiFFI"],
            path: "Sources/RimuCore",
            linkerSettings: [
                .unsafeFlags(["-L", coreLibraryDirectory, "-Xlinker", "-rpath", "-Xlinker", coreLibraryDirectory]),
                .linkedLibrary("rimu_ffi"),
            ]
        ),
        // Models, views and the web view wrapper of the app; importable by tests.
        .target(
            name: "RimuUI",
            dependencies: ["RimuCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/RimuUI",
            swiftSettings: strictSettings
        ),
        // The SwiftUI app entry point; kept tiny.
        .executableTarget(name: "Rimu", dependencies: ["RimuUI"], path: "Sources/Rimu", swiftSettings: strictSettings),
        // Removes the Spotlight entries of the app's former identity; see package.sh.
        .executableTarget(
            name: "rimu-legacy-spotlight", path: "Sources/RimuLegacySpotlight", swiftSettings: strictSettings),
        .testTarget(name: "RimuCoreTests", dependencies: ["RimuCore"], path: "Tests/RimuCoreTests"),
        .testTarget(
            name: "RimuUITests",
            dependencies: ["RimuUI", "RimuCore"],
            path: "Tests/RimuUITests",
            swiftSettings: strictSettings
        ),
    ]
)
