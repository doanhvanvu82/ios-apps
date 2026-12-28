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

    /// Tên file: thời gian + hậu tố ngẫu nhiên → không trùng nhau, không phụ thuộc URL
    /// (title video hiển thị riêng trong UI, không cần để tên file "đọc được").
    static func uniqueName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let stamp = formatter.string(from: Date())
        let tail = String(UUID().uuidString.prefix(4).lowercased())
        return "video-\(stamp)-\(tail)"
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

        // Referer phải là trang nguồn thật. Hard-code TikTok khiến CamStreams
        // trả GIF 37 byte thay vì video token-protected.
        var request = URLRequest(url: downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue(item.originalURL.absoluteString, forHTTPHeaderField: "Referer")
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
        
        // taskDescription = id item: background session sống qua lần app bị đóng, task vẫn mang id này
        let task = session.downloadTask(with: request)
        task.taskDescription = item.id.uuidString
        activeDownloads[item.id.uuidString] = item
        task.resume()
    }

    func cancel(itemID: UUID) {
        let key = itemID.uuidString
        removeItem(key)
        session.getAllTasks { tasks in
            tasks.filter { $0.taskDescription == key }.forEach { $0.cancel() }
        }
    }

    func handleEvents(identifier: String, completion: @escaping () -> Void) {
        completionHandlers[identifier] = completion
    }

    private func item(for key: String) -> DownloadItem? {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return activeDownloads[key]
    }

    @discardableResult
    private func removeItem(_ key: String) -> DownloadItem? {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return activeDownloads.removeValue(forKey: key)
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let item = self.item(for: downloadTask.taskDescription ?? "") else { return }

        let progress = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        item.updateProgress(progress, downloaded: totalBytesWritten, total: totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let key = downloadTask.taskDescription ?? ""
        // nil = task của phiên trước: app bị đóng lúc đang tải, iOS mở lại app khi tải xong → vẫn lưu file
        let item = self.item(for: key)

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
            removeItem(key)
            item?.fail(error: NSError(
                domain: "VideoDownloader",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey:
                    "Máy chủ trả về trang web thay vì video (mime: \(mime.isEmpty ? "?" : mime), \(size) byte). Thử lại sau."]
            ))
            return
        }

        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let downloadsDir = documentsURL.appendingPathComponent("VideoDownloader/Downloads", isDirectory: true)

        try? fileManager.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        var baseName = Self.uniqueName()

        let knownVideoExts: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv", "avi"]
        let existingExt = (baseName as NSString).pathExtension.lowercased()
        if !knownVideoExts.contains(existingExt) {
            let ext: String
            if mime.contains("quicktime") {
                ext = "mov"
            } else if mime.contains("webm") {
                ext = "webm"
            } else {
                ext = "mp4"
            }
            if !existingExt.isEmpty, existingExt.count <= 5, mime.contains("octet-stream") == false, existingExt != "html" {
                baseName = (baseName as NSString).deletingPathExtension
            }
            if baseName.isEmpty { baseName = UUID().uuidString }
            baseName += ".\(ext)"
        }
        let destinationURL = downloadsDir.appendingPathComponent(baseName)

        try? fileManager.removeItem(at: destinationURL)

        removeItem(key)
        do {
            try fileManager.moveItem(at: location, to: destinationURL)
            AppLog.info("BackgroundDownloader: Saved file to \(destinationURL.path) (\(size) bytes)")
            if let item {
                item.complete(fileURL: destinationURL)
            } else {
                AppLog.info("BackgroundDownloader: file của lượt tải phiên trước (app đã bị đóng) → đã lưu")
                DispatchQueue.main.async { DownloadManager.shared.refreshDownloadedFiles() }
            }
        } catch {
            AppLog.error("BackgroundDownloader: Failed to move file: \(error)")
            item?.fail(error: error)
        }
    }

    /// Lỗi mạng / huỷ. Thành công đã xử lý trong didFinishDownloadingTo (error == nil).
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let item = removeItem(task.taskDescription ?? "")
        if (error as? URLError)?.code == .cancelled { return }
        AppLog.error("BackgroundDownloader: tải lỗi \(task.originalRequest?.url?.absoluteString ?? "?") — \(error)")
        item?.fail(error: error)
    }

    /// iOS mở app để giao sự kiện của background session: xử lý xong phải gọi completion handler
    /// đã nhận ở AppDelegate, không thì iOS coi app treo và bớt lần đánh thức sau.
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        DispatchQueue.main.async {
            self.completionHandlers.removeValue(forKey: identifier)?()
        }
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

    func cancel(itemID: UUID) {}
    
    func handleEvents(identifier: String, completion: @escaping () -> Void) {
        completion()
    }
}
#endif
