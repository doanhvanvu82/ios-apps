// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MoneyLog",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "MoneyLog",
            targets: ["MoneyLog"]
        ),
    ],
    targets: [
        .target(
            name: "MoneyLog",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ]
)
