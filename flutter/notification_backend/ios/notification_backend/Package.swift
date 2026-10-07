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
        .library(name: "notification-backend", targets: ["notification_backend"]),
        // For the app's Notification Service Extension, which can't link Flutter.
        .library(name: "notification-backend-extension", targets: ["notification_backend_extension"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "notification_backend",
            // The plugin writes the state the extension reads through the same code.
            dependencies: ["notification_backend_extension"],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ],
            // Tells the plugin to import the extension's module. CocoaPods
            // compiles those sources into the plugin instead.
            swiftSettings: [
                .define("NOTIFICATION_BACKEND_EXTENSION_MODULE")
            ]
        ),
        .target(
            name: "notification_backend_extension",
            dependencies: [],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        ),
    ]
)
