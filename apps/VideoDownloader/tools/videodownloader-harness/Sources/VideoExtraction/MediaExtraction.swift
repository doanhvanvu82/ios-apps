import Foundation

/// Đọc script trích xuất dùng chung: apps/VideoDownloader/Sources/VideoDownloader/Media/extraction.js
/// (file này cũng là resource nhúng vào app iOS) — harness test đúng thứ app chạy.
public enum MediaExtraction {
    /// Đường dẫn tới extraction.js, tính từ vị trí source của harness khi chạy bằng `swift run`
    /// không đáng tin; thử vài vị trí tương đối quanh package rồi tới biến môi trường.
    public static func scriptURL() -> URL? {
        if let env = ProcessInfo.processInfo.environment["VD_EXTRACTION_JS"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("Sources/VideoDownloader/Media/extraction.js")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    public static func raw() -> String {
        guard let url = scriptURL(), let text = try? String(contentsOf: url, encoding: .utf8) else {
            FileHandle.standardError.write(Data("Không tìm thấy extraction.js (đặt VD_EXTRACTION_JS)\n".utf8))
            exit(1)
        }
        return text
    }

    /// Script chạy được: thay __EARLY_PASS__ và handler message WebKit bằng handler của harness.
    public static func script(earlyPass: Bool, messageHandler: String) -> String {
        raw()
            .replacingOccurrences(of: "__EARLY_PASS__", with: earlyPass ? "true" : "false")
            .replacingOccurrences(of: "window.webkit.messageHandlers.videoExtractor.postMessage(data);", with: messageHandler)
    }
}
