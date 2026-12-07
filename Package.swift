// swift-tools-version: 5.9

import PackageDescription

// The iOS SDK. Swift Package Manager reads a manifest only at the repository
// root, so its targets point into ios/. CocoaPods builds the same sources
// through PlingBuddySDK.podspec and PlingBuddyExtension.podspec, also at the root.
let package = Package(
    name: "PlingBuddySDK",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "PlingBuddySDK", targets: ["PlingBuddySDK"]),
        // For the app's Notification Service Extension, which links only this,
        // because of the extension's memory limit.
        .library(name: "PlingBuddyExtension", targets: ["PlingBuddyExtension"]),
    ],
    targets: [
        .target(
            name: "PlingBuddyExtension",
            path: "ios/Sources/PlingBuddyExtension",
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
        .target(
            name: "PlingBuddySDK",
            dependencies: ["PlingBuddyExtension"],
            path: "ios/Sources/PlingBuddySDK",
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "PlingBuddySDKTests",
            dependencies: ["PlingBuddySDK", "PlingBuddyExtension"],
            path: "ios/Tests/PlingBuddySDKTests"
        ),
    ]
)
