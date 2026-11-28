// swift-tools-version:5.9
import PackageDescription

// Chạy server + cấu hình game của app trên Linux để test game bằng WebKit (Playwright).
// Mã của app là symlink tới Sources/GameHub nên không bao giờ lệch với app.
let package = Package(
    name: "gamehub-harness",
    dependencies: [.package(path: "../../Vendor/ZIPFoundation")],
    targets: [
        .executableTarget(
            name: "gamehub-harness",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]
        )
    ]
)
