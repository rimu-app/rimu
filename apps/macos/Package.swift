// swift-tools-version: 5.10
import PackageDescription

// The Rust core is built by ./build-core.sh into ../../target/release.
// For development the app links that dynamic library in place.
let coreLibraryDirectory = "../../target/release"

/// Compiler settings shared by the hand-written Swift targets.
let strictSettings: [SwiftSetting] = [.enableUpcomingFeature("StrictConcurrency")]

let package = Package(
    name: "Shide",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Shide", targets: ["Shide"]),
        .library(name: "ShideCore", targets: ["ShideCore"]),
        .library(name: "ShideUI", targets: ["ShideUI"]),
    ],
    targets: [
        // C module with the UniFFI scaffolding header (generated).
        .target(name: "shide_ffiFFI", path: "Sources/shide_ffiFFI"),
        // Generated Swift bindings plus thin Swift conveniences over them.
        .target(
            name: "ShideCore",
            dependencies: ["shide_ffiFFI"],
            path: "Sources/ShideCore",
            linkerSettings: [
                .unsafeFlags(["-L", coreLibraryDirectory, "-Xlinker", "-rpath", "-Xlinker", coreLibraryDirectory]),
                .linkedLibrary("shide_ffi"),
            ]
        ),
        // Models, views and the web view wrapper of the app; importable by tests.
        .target(name: "ShideUI", dependencies: ["ShideCore"], path: "Sources/ShideUI", swiftSettings: strictSettings),
        // The SwiftUI app entry point; kept tiny.
        .executableTarget(name: "Shide", dependencies: ["ShideUI"], path: "Sources/Shide", swiftSettings: strictSettings),
        .testTarget(name: "ShideCoreTests", dependencies: ["ShideCore"], path: "Tests/ShideCoreTests"),
        .testTarget(
            name: "ShideUITests",
            dependencies: ["ShideUI", "ShideCore"],
            path: "Tests/ShideUITests",
            swiftSettings: strictSettings
        ),
    ]
)
