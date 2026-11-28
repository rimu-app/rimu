// swift-tools-version: 5.10
import PackageDescription

// The Rust core is built by ./build-core.sh into ../../target/release.
// For development the app links that dynamic library in place.
let coreLibraryDirectory = "../../target/release"

let package = Package(
    name: "Shide",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Shide", targets: ["Shide"]),
        .library(name: "ShideCore", targets: ["ShideCore"]),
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
        // The SwiftUI app.
        .executableTarget(name: "Shide", dependencies: ["ShideCore"], path: "Sources/Shide"),
        .testTarget(name: "ShideCoreTests", dependencies: ["ShideCore"], path: "Tests/ShideCoreTests"),
    ]
)
