import Foundation

#if os(iOS) || os(macOS)
import AVFoundation
import Combine
import UIKit

/// Quản lý background URLSession download
final class BackgroundDownloader: NSObject, URLSessionDownloadDelegate {
    static let shared = BackgroundDownloader()

    private var session: URLSession!
    private var completionHandlers: [String: () -> Void] = [:]
    private var activeDownloads: [String: DownloadItem] = [:]
    private let sessionLock = NSLock()

    private override init() {
        super.init()
    }

    func configure() {
        let config = URLSessionConfiguration.background(withIdentifier: "vn.vudv.videodownloader.background")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.networkServiceType = .video
        config.allowsCellularAccess = true
        config.waitsForConnectivity = true

        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func startDownload(for item: DownloadItem) {
        sessionLock.lock()
        defer { sessionLock.unlock() }

        // Use preferred URL (HLS for adaptive quality, fallback to MP4)
        let downloadURL = item.hlsURL ?? item.videoURL ?? item.originalURL
        let isHLS = downloadURL.pathExtension.lowercased() == "m3u8" || downloadURL.absoluteString.contains("mime_type=video_hls")
        
        // Create request with proper headers for video hosting sites
        var request = URLRequest(url: downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.tiktok.com/", forHTTPHeaderField: "Referer")
        request.setValue(isHLS ? "application/vnd.apple.mpegurl,video/*" : "video/mp4,video/*,*/*;q=0.9", forHTTPHeaderField: "Accept")
        
        // Add cookies from item
        let cookies = item.getCookies()
        if !cookies.isEmpty {
            let cookieHeader = HTTPCookie.requestHeaderFields(with: cookies)
            for (key, value) in cookieHeader {
                request.setValue(value, forHTTPHeaderField: key)
            }
            AppLog.info("BackgroundDownloader: Added \(cookies.count) cookies to request")
        }
        
        // Use captured headers from WebView (highest priority)
        let capturedHeaders = item.getCapturedHeaders()
        if !capturedHeaders.isEmpty {
            for (key, value) in capturedHeaders {
                request.setValue(value, forHTTPHeaderField: key)
            }
            AppLog.info("BackgroundDownloader: Using \(capturedHeaders.count) captured headers from WebView")
        } else {
            // Fallback: Add extra browser headers for video sites
            let host = downloadURL.host?.lowercased() ?? ""
            if host.contains("camstreams") || host.contains("stream") {
                request.setValue("https://camstreams.tv", forHTTPHeaderField: "Origin")
                request.setValue("video", forHTTPHeaderField: "Sec-Fetch-Dest")
                request.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode")
                request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
                request.setValue("?1", forHTTPHeaderField: "Sec-Fetch-User")
                request.setValue("1", forHTTPHeaderField: "Upgrade-Insecure-Requests")
                request.setValue("video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,audio/*;q=0.6,*/*;q=0.5", forHTTPHeaderField: "Accept")
                request.setValue("identity;q=1, *;q=0", forHTTPHeaderField: "Accept-Encoding")
                request.setValue("bytes=0-", forHTTPHeaderField: "Range")
                AppLog.info("BackgroundDownloader: Added video-specific headers for \(host)")
            }
        }
        
        let task = session.downloadTask(with: request)
        activeDownloads[task.taskDescription ?? task.originalRequest?.url?.absoluteString ?? UUID().uuidString] = item
        task.resume()
    }

    func handleEvents(identifier: String, completion: @escaping () -> Void) {
        completionHandlers[identifier] = completion
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let key = downloadTask.taskDescription ?? downloadTask.originalRequest?.url?.absoluteString ?? ""
        guard let item = activeDownloads[key] else { return }

        let progress = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        item.updateProgress(progress, downloaded: totalBytesWritten, total: totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let key = downloadTask.taskDescription ?? downloadTask.originalRequest?.url?.absoluteString ?? ""
        guard let item = activeDownloads[key] else { return }

        // Trang web (HTML) cũng "tải xong" nhưng không phải video: TikTok short link,
        // trang chặn, trang đăng nhập… Kiểm tra MIME + dung lượng trước khi nhận.
        let response = downloadTask.response as? HTTPURLResponse
        let mime = (response?.mimeType ?? "").lowercased()
        let expected = downloadTask.countOfBytesExpectedToReceive
        let received = downloadTask.countOfBytesReceived
        let status = response?.statusCode ?? 0

        let fileManager = FileManager.default
        let actualSize = (try? fileManager.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? nil
        let size = actualSize ?? received

        let looksHTML = mime.contains("html") || mime.contains("json") || mime.contains("text/plain")
        let tooSmall = size < 50_000

        if looksHTML || tooSmall || status >= 400 {
            AppLog.error("BackgroundDownloader: Không phải video (mime=\(mime), status=\(status), size=\(size), expected=\(expected)) — bỏ file")
            activeDownloads.removeValue(forKey: key)
            item.fail(error: NSError(
                domain: "VideoDownloader",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey:
                    "Máy chủ trả về trang web thay vì video (mime: \(mime.isEmpty ? "?" : mime), \(size) byte). Thử lại sau."]
            ))
            return
        }

        // Move file to permanent location
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let downloadsDir = documentsURL.appendingPathComponent("VideoDownloader/Downloads", isDirectory: true)

        try? fileManager.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        // Generate proper filename with a video extension. URL tải về thường là
        // ".../ogBIREBXC8V..." (không có đuôi) nên iOS không nhận ra là video:
        // không mở được trong trình phát, không share sang app khác.
        let url = downloadTask.originalRequest?.url
        var baseName = url?.lastPathComponent ?? UUID().uuidString
        if baseName.isEmpty { baseName = UUID().uuidString }

        let knownVideoExts: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv", "avi"]
        let existingExt = (baseName as NSString).pathExtension.lowercased()
        if !knownVideoExts.contains(existingExt) {
            // Chọn đuôi theo MIME thật của response
            let ext: String
            if mime.contains("quicktime") {
                ext = "mov"
            } else if mime.contains("webm") {
                ext = "webm"
            } else {
                ext = "mp4"
            }
            // Bỏ đuôi rác (nếu có) rồi thêm đuôi đúng
            if !existingExt.isEmpty, existingExt.count <= 5, mime.contains("octet-stream") == false, existingExt != "html" {
                baseName = (baseName as NSString).deletingPathExtension
            }
            if baseName.isEmpty { baseName = UUID().uuidString }
            baseName += ".\(ext)"
        }
        let destinationURL = downloadsDir.appendingPathComponent(baseName)

        // Remove existing file if any
        try? fileManager.removeItem(at: destinationURL)

        do {
            try fileManager.moveItem(at: location, to: destinationURL)
            AppLog.info("BackgroundDownloader: Saved file to \(destinationURL.path) (\(size) bytes)")
            item.complete(fileURL: destinationURL)
        } catch {
            AppLog.error("BackgroundDownloader: Failed to move file: \(error)")
            item.fail(error: error)
        }
        
        activeDownloads.removeValue(forKey: key)
    }
}
#else
// Linux stub - minimal implementation for build
final class BackgroundDownloader: NSObject {
    static let shared = BackgroundDownloader()
    
    func configure() {
        // No-op on Linux
    }
    
    func startDownload(for item: DownloadItem) {
        // No-op on Linux
    }
    
    func handleEvents(identifier: String, completion: @escaping () -> Void) {
        completion()
    }
}
#endif
