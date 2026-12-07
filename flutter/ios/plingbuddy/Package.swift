// swift-tools-version: 5.9

import PackageDescription

// For apps with Flutter's Swift Package Manager support on; the others build
// ../plingbuddy.podspec. The SDK by URL, at the plugin's own version, which is
// the only one it's tested with.
let package = Package(
    name: "plingbuddy",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "plingbuddy", targets: ["plingbuddy"])
    ],
    dependencies: [
        .package(url: "https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git", exact: "1.1.0")
    ],
    targets: [
        .target(
            name: "plingbuddy",
            dependencies: [
                .product(name: "PlingBuddySDK", package: "plingbuddy-sdks")
            ]
        )
    ]
)
