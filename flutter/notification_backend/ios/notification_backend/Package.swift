// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// Flutter's Swift Package Manager integration builds this package. CocoaPods
// builds the same sources through ../notification_backend.podspec.
let package = Package(
    name: "notification_backend",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        // Flutter refers to plugin libraries by their hyphenated name.
        .library(name: "notification-backend", targets: ["notification_backend"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "notification_backend",
            dependencies: [],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        )
    ]
)
