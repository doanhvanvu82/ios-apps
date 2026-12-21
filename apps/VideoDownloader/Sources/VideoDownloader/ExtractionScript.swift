import Foundation

/// Script trích xuất (Media/extraction.js) nhúng trong app. Harness Linux đọc
/// thẳng cùng file đó để test đúng thứ app chạy.
enum ExtractionScript {
    /// Script tự chạy cả ở chế độ intercept (documentStart) lẫn chế độ chờ kết quả
    /// (documentEnd). Thay handler message của WebKit bằng handler của harness khi test.
    static func source(earlyPass: Bool, messageHandler: String = "window.webkit.messageHandlers.videoExtractor.postMessage(data);") -> String {
        let script = raw
            .replacingOccurrences(of: "__EARLY_PASS__", with: earlyPass ? "true" : "false")
            .replacingOccurrences(of: "window.webkit.messageHandlers.videoExtractor.postMessage(data);", with: messageHandler)
        return script
    }

    static let raw: String = {
        guard let url = Bundle.module.url(forResource: "extraction", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            AppLog.error("ExtractionScript: không đọc được Media/extraction.js")
            return ""
        }
        return text
    }()
}
