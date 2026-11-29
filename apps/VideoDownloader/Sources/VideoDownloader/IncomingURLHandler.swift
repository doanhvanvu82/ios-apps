import Foundation

#if os(iOS) || os(macOS)
import UIKit
#endif

/// Xử lý URL đến từ share sheet, universal link, hoặc custom URL scheme
struct IncomingURLHandler {
    static func handle(_ url: URL) {
        AppLog.info("IncomingURLHandler: Received URL: \(url.absoluteString)")
        // Extract video URL from various formats
        if let videoURL = extractVideoURL(from: url) {
            AppLog.info("IncomingURLHandler: Extracted video URL: \(videoURL.absoluteString)")
            DispatchQueue.main.async {
                // Use VideoExtractor to get actual video URL
                Task {
                    await DownloadManager.shared.addDownloadWithExtraction(url: videoURL)
                }
            }
        } else {
            AppLog.warning("IncomingURLHandler: Could not extract URL from: \(url.absoluteString)")
        }
    }

    /// Trích xuất video URL từ các định dạng URL khác nhau
    private static func extractVideoURL(from url: URL) -> URL? {
        // 1. Custom URL scheme: videodownloader://?url=<encoded_url>
        if url.scheme == "videodownloader",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let queryItems = components.queryItems,
           let urlItem = queryItems.first(where: { $0.name == "url" }),
           let videoURLString = urlItem.value,
           let videoURL = URL(string: videoURLString) {
            return videoURL
        }

        // 2. Direct URL (http/https) - assume it's a page URL containing video
        if url.scheme == "http" || url.scheme == "https" {
            return url
        }

        // 3. Shared file URL (from "Open in VideoDownloader")
        // This would be a local file, we don't handle this for video downloading
        return nil
    }
}
