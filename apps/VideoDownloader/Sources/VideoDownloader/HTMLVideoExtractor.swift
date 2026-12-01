import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Lấy link video thẳng từ HTML do server render sẵn, không cần WKWebView.
/// Chạy được khi app ở nền (BGContinuedProcessingTask giữ app chạy, nhưng WebKit hoãn tải
/// trang của webview ẩn lúc app không ở foreground). Không thấy thì caller dùng WebView.
/// Chỉ import Foundation để kiểm tra được trên Linux.
enum HTMLVideoExtractor {
    struct Found: Equatable {
        let videoURL: URL
        let title: String?
        let thumbnail: URL?
    }

    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static func fetch(pageURL: URL) async -> Found? {
        var request = URLRequest(url: pageURL, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status < 400,
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return extract(html: html)
    }

    static func extract(html: String) -> Found? {
        kvsFlashvars(html) ?? openGraphMP4(html)
    }

    /// KVS (kt_player): `var flashvars = { video_url: '…', video_alt_url: '…' }`.
    /// Chỉ lấy đúng key video — flashvars còn `event_reporting*` trỏ tới .mp4 nhưng là beacon GIF 1x1.
    static func kvsFlashvars(_ html: String) -> Found? {
        guard html.contains("flashvars") else { return nil }
        for key in ["video_alt_url3", "video_alt_url2", "video_alt_url", "video_url"] {
            guard let raw = firstMatch(#"\b\#(key)\s*:\s*'(https?://[^']+)'"#, in: html),
                  let url = URL(string: raw) else { continue }
            let title = firstMatch(#"\bvideo_title\s*:\s*'([^']*)'"#, in: html)
            let thumbnail = firstMatch(#"\bpreview_url\s*:\s*'(https?://[^']+)'"#, in: html).flatMap(URL.init(string:))
            return Found(videoURL: url, title: title, thumbnail: thumbnail)
        }
        return nil
    }

    /// `<meta property="og:video" content="….mp4">`. Bỏ qua og:video không phải .mp4 (thường là trang player nhúng).
    static func openGraphMP4(_ html: String) -> Found? {
        let pattern = #"<meta[^>]+property=["']og:video(?::secure_url|:url)?["'][^>]+content=["']([^"']+)["']"#
        guard let raw = firstMatch(pattern, in: html)?.replacingOccurrences(of: "&amp;", with: "&"),
              raw.lowercased().contains(".mp4"),
              let url = URL(string: raw), url.scheme?.hasPrefix("http") == true else { return nil }
        let title = firstMatch(#"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']*)["']"#, in: html)
        let thumbnail = firstMatch(#"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#, in: html)
            .flatMap(URL.init(string:))
        return Found(videoURL: url, title: title, thumbnail: thumbnail)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
