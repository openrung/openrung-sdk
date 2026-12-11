// swift-tools-version: 5.9
// SPDX-License-Identifier: MPL-2.0

import PackageDescription

// The Swift wrapper of the OpenRung SDK for iOS.
//
// The Go core is not in the repository: run scripts/build-ios.sh first. It
// builds ios/OpenRungCore.xcframework, which the binary target below points
// at. An application then adds this checkout as a local package.
let package = Package(
    name: "OpenRung",
    // The oldest iOS with a per-session proxy configuration that takes
    // credentials and a list of hosts. scripts/build-ios.sh builds the core
    // for the same version.
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "OpenRung", targets: ["OpenRung"]),
    ],
    targets: [
        .binaryTarget(
            name: "OpenRungCore",
            path: "ios/OpenRungCore.xcframework"
        ),
        .target(
            name: "OpenRung",
            dependencies: ["OpenRungCore"],
            path: "ios/Sources/OpenRung",
            // The Go runtime's name resolution uses the system resolver.
            linkerSettings: [.linkedLibrary("resolv")]
        ),
        .testTarget(
            name: "OpenRungTests",
            dependencies: ["OpenRung"],
            path: "ios/Tests/OpenRungTests"
        ),
    ]
)
