// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import PackageDescription

let package = Package(
    name: "solstone-photos-swift",
    platforms: [
        .macOS(.v15),
        .iOS(.v26),
    ],
    products: [
        .library(name: "SolstonePhotosCore", targets: ["SolstonePhotosCore"]),
        .library(name: "SolstonePhotoKit", targets: ["SolstonePhotoKit"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "SolstonePhotosCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "SolstonePhotoKit",
            dependencies: ["SolstonePhotosCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "SolstonePhotosCoreTests",
            dependencies: ["SolstonePhotosCore"],
            resources: [
                .copy("Fixtures/photo-collections.json")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "SolstonePhotoKitTests",
            dependencies: ["SolstonePhotoKit", "SolstonePhotosCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
    ]
)
