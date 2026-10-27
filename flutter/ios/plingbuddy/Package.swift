// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// Flutter's Swift Package Manager integration builds this package. CocoaPods
// builds the same sources through ../plingbuddy.podspec.
let package = Package(
    name: "plingbuddy",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        // Flutter refers to a plugin's library by the plugin's name, with any
        // underscores as hyphens.
        .library(name: "plingbuddy", targets: ["plingbuddy"]),
        // For the app's Notification Service Extension, which can't link Flutter.
        .library(name: "plingbuddy-extension", targets: ["plingbuddy_extension"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "plingbuddy",
            // The plugin writes the state the extension reads through the same code.
            dependencies: ["plingbuddy_extension"],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ],
            // Tells the plugin to import the extension's module. CocoaPods
            // compiles those sources into the plugin instead.
            swiftSettings: [
                .define("PLINGBUDDY_EXTENSION_MODULE")
            ]
        ),
        .target(
            name: "plingbuddy_extension",
            dependencies: [],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        ),
    ]
)
