// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MuslimAds",
    platforms: [.iOS(.v15), .macOS(.v12), .tvOS(.v15)],
    products: [
        .library(name: "MuslimAds", targets: ["MuslimAds"]),
    ],
    targets: [
        .target(
            name: "MuslimAds",
            path: "Sources/MuslimAds",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "MuslimAdsTests",
            dependencies: ["MuslimAds"],
            path: "Tests/MuslimAdsTests"
        ),
    ]
)
