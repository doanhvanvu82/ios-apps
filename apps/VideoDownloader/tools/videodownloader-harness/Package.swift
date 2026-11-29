// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "videodownloader-harness",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "videodownloader-harness", targets: ["videodownloader-harness"]),
        .library(name: "VideoExtraction", targets: ["VideoExtraction"])
    ],
    targets: [
        .target(
            name: "VideoExtraction",
            path: "Sources/VideoExtraction",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "videodownloader-harness",
            dependencies: ["VideoExtraction"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
