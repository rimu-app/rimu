// swift-tools-version: 5.10
import PackageDescription

// The Rust core is built by ./build-core.sh into ../../target/release.
// For development the app links that dynamic library in place.
let coreLibraryDirectory = "../../target/release"

/// Whether this is the App Store build (RIMU_APP_STORE=1, see package.sh). The
/// App Store updates its apps itself, so Sparkle is not linked and the code
/// that uses it is left out.
let appStore: Bool = Context.environment["RIMU_APP_STORE"] == "1"

/// Compiler settings shared by the hand-written Swift targets.
let strictSettings: [SwiftSetting] =
    [.enableUpcomingFeature("StrictConcurrency")] + (appStore ? [.define("APP_STORE")] : [])

/// Sparkle, for the builds that update themselves.
let updaterDependencies: [Target.Dependency] = appStore ? [] : [.product(name: "Sparkle", package: "Sparkle")]

let package = Package(
    name: "Rimu",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Rimu", targets: ["Rimu"]),
        .library(name: "RimuCore", targets: ["RimuCore"]),
        .library(name: "RimuUI", targets: ["RimuUI"]),
    ],
    dependencies: [
        // Updates of the packaged app (the appcast, the download, the install); see docs/architecture.md.
        // Listed in the App Store build too, so that Package.resolved stays the same.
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
            dependencies: ["RimuCore"] + updaterDependencies,
            path: "Sources/RimuUI",
            swiftSettings: strictSettings
        ),
        // The SwiftUI app entry point; kept tiny.
        .executableTarget(name: "Rimu", dependencies: ["RimuUI"], path: "Sources/Rimu", swiftSettings: strictSettings),
        .testTarget(name: "RimuCoreTests", dependencies: ["RimuCore"], path: "Tests/RimuCoreTests"),
        .testTarget(
            name: "RimuUITests",
            dependencies: ["RimuUI", "RimuCore"],
            path: "Tests/RimuUITests",
            swiftSettings: strictSettings
        ),
    ]
)
