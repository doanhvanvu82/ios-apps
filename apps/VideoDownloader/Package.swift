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
            resources: [
                // Script trích xuất dùng chung với harness Linux (tools/videodownloader-harness đọc
                // thẳng file này) — một nguồn duy nhất, không còn bản sao lệch nhau.
                .copy("Media/extraction.js"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ]
)
