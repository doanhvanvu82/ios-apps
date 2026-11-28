import Foundation

/// Log của mã app → stderr (stdout dành cho dòng JSON gửi bộ chạy Playwright).
enum AppLog {
    static func info(_ msg: String) { write("ℹ️", msg) }
    static func ok(_ msg: String) { write("✅", msg) }
    static func warn(_ msg: String) { write("⚠️", msg) }
    static func error(_ msg: String) { write("❌", msg) }

    private static func write(_ icon: String, _ msg: String) {
        FileHandle.standardError.write(Data("\(icon) \(msg)\n".utf8))
    }
}

extension Bundle {
    /// Thay `Bundle.module` của app: thư mục Resources của app (Runtime/, Cheat/).
    static let module: Bundle = {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../../Sources/GameHub/Resources")
            .standardizedFileURL
        guard let bundle = Bundle(url: resources) else { fatalError("Không mở được \(resources.path)") }
        return bundle
    }()
}
