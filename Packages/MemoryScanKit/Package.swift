// swift-tools-version: 6.2
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "MemoryScanKit",
    defaultLocalization: "de",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "MemoryScanCore", targets: ["MemoryScanCore"]),
        .executable(name: "memoryscan-cli", targets: ["memoryscan-cli"]),
    ],
    targets: [
        // Wird von Scripts/build-opencv.sh erzeugt.
        .binaryTarget(name: "opencv2", path: "Vendor/opencv2.xcframework"),
        .target(
            name: "CVBridge",
            dependencies: ["opencv2"],
            linkerSettings: [.linkedFramework("Accelerate"), .linkedLibrary("c++")]
        ),
        .target(
            name: "MemoryScanCore",
            dependencies: ["CVBridge"],
            swiftSettings: swiftSettings,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "memoryscan-cli",
            dependencies: ["MemoryScanCore"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MemoryScanCoreTests",
            dependencies: ["MemoryScanCore"],
            swiftSettings: swiftSettings
        ),
    ],
    cxxLanguageStandard: .cxx17
)
