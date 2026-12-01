// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "VideoDownloader",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
    ],
    products: [
        .library(
            name: "VideoDownloader",
            targets: ["VideoDownloader"]
        ),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "VideoDownloader",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ]
)
