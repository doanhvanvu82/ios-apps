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
        .library(
            name: "VideoDownloaderShareExtension",
            targets: ["VideoDownloaderShareExtension"]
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
        .target(
            name: "VideoDownloaderShareExtension",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-u", "-Xlinker", "_OBJC_CLASS_$_ShareExtensionHandler"]),
            ]
        ),
    ]
)
