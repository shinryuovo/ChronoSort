// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PhotosSortFixApp",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "PhotosSortCore",
            targets: ["PhotosSortCore"]
        ),
        .executable(
            name: "PhotosSortFix",
            targets: ["PhotosSortApp"]
        )
    ],
    targets: [
        .target(
            name: "PhotosSortCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Photos"),
                .linkedFramework("Security"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "PhotosSortApp",
            dependencies: ["PhotosSortCore"],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("Photos")
            ]
        ),
        .testTarget(
            name: "PhotosSortCoreTests",
            dependencies: ["PhotosSortCore"]
        )
    ]
)
