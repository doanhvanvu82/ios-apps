import Foundation

#if os(iOS) || os(macOS)
import SwiftUI
import Combine
import UIKit
#endif

/// Trạng thái download
enum DownloadStatus: Equatable {
    case pending
    case extracting
    case downloading
    case completed
    case failed(String)

    static func == (lhs: DownloadStatus, rhs: DownloadStatus) -> Bool {
        switch (lhs, rhs) {
        case (.pending, .pending), (.extracting, .extracting), (.downloading, .downloading), (.completed, .completed):
            return true
        case (.failed(let lhsErr), .failed(let rhsErr)):
            return lhsErr == rhsErr
        default:
            return false
        }
    }
}

/// Model một download item
final class DownloadItem: Identifiable, ObservableObject {
    let id = UUID()
    let originalURL: URL  // URL gốc (trang web)
    var videoURL: URL?    // URL video thật sau khi extract (MP4)
    var hlsURL: URL?      // URL HLS cho adaptive quality
    let createdAt = Date()

    @Published var title: String = ""
    @Published var progress: Double = 0
    @Published var status: DownloadStatus = .pending
    @Published var localFileURL: URL?
    @Published var fileSize: Int64 = 0
    @Published var downloadedBytes: Int64 = 0
    @Published var thumbnailURL: URL?
    @Published var duration: TimeInterval?
    
    private var cookies: [HTTPCookie] = []
    private var capturedHeaders: [String: String] = [:]
    private var task: URLSessionDownloadTask?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    init(url: URL) {
        self.originalURL = url
    }
    
    func setCookies(_ cookies: [HTTPCookie]) {
        self.cookies = cookies
    }
    
    func getCookies() -> [HTTPCookie] {
        return cookies
    }
    
    func setCapturedHeaders(_ headers: [String: String]) {
        self.capturedHeaders = headers
    }
    
    func getCapturedHeaders() -> [String: String] {
        return capturedHeaders
    }

    func start() {
        guard status == .pending || status == .extracting else { return }
        status = .downloading

        // Request background execution time (iOS only)
        #if os(iOS) || os(macOS)
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "download-\(id)") {
            self.cleanupBackgroundTask()
        }
        #endif

        BackgroundDownloader.shared.startDownload(for: self)
    }

    func cancel() {
        task?.cancel()
        task = nil
        status = .failed("Da huy")
        cleanupBackgroundTask()
        // Delete partial file if exists
        if let fileURL = localFileURL {
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: fileURL.path) {
                try? fileManager.removeItem(at: fileURL)
                AppLog.info("Deleted partial file: \(fileURL.lastPathComponent)")
            }
        }
    }

    func updateProgress(_ progress: Double, downloaded: Int64, total: Int64) {
        DispatchQueue.main.async {
            self.progress = progress
            self.downloadedBytes = downloaded
            self.fileSize = total
        }
    }

    func complete(fileURL: URL) {
        DispatchQueue.main.async {
            self.localFileURL = fileURL
            self.status = .completed
            self.progress = 1
            self.cleanupBackgroundTask()
        }
    }

    func fail(error: Error) {
        DispatchQueue.main.async {
            self.status = .failed(error.localizedDescription)
            self.cleanupBackgroundTask()
        }
    }

    func openFile() {
        #if os(iOS) || os(macOS)
        guard let fileURL = localFileURL else { return }
        let controller = UIDocumentInteractionController(url: fileURL)
        controller.presentPreview(animated: true)
        #endif
    }
    
    func shareFile() {
        #if os(iOS) || os(macOS)
        guard let fileURL = localFileURL else { return }
        let activityVC = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = windowScene.windows.first?.rootViewController {
            rootVC.present(activityVC, animated: true)
        }
        #endif
    }
    
    private func cleanupBackgroundTask() {
        #if os(iOS) || os(macOS)
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
        #endif
    }
}

/// Quản lý tất cả download
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var downloads: [DownloadItem] = []

    private let downloadsKey = "VideoDownloader.downloads"
    private var cancellables = Set<AnyCancellable>()

    private init() {
        loadPersistedDownloads()
    }

    /// Thêm download với trích xuất video tự động
    func addDownloadWithExtraction(url: URL) async {
        AppLog.info("DownloadManager: addDownloadWithExtraction for \(url.absoluteString)")
        // Check if already downloading this URL
        if downloads.contains(where: { $0.originalURL == url && $0.status != .completed && $0.status != .failed("") }) {
            AppLog.info("DownloadManager: Already downloading, skipping")
            return
        }

        let item = DownloadItem(url: url)
        item.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Thêm vào list ngay (trạng thái pending)
        await MainActor.run {
            downloads.insert(item, at: 0)
            persistDownloads()
        }

        // Bắt đầu extract
        await MainActor.run { item.status = .extracting }
        AppLog.info("DownloadManager: Starting extraction...")
        let result = await VideoExtractor.shared.extract(from: url)

        await MainActor.run {
            AppLog.info("DownloadManager: Extraction result: \(result.isSuccess ? "success" : "failed") - \(result.videoURL.absoluteString)")
            if result.isSuccess {
                item.videoURL = result.videoURL
                item.title = result.title
                item.thumbnailURL = result.thumbnailURL
                item.duration = result.duration
            } else {
                item.status = .failed(result.title.isEmpty ? "Khong trich xuat duoc video" : result.title)
            }
            persistDownloads()
        }
        
        // Start download AFTER setting videoURL
        if result.isSuccess {
            await MainActor.run {
                // Get cookies and captured headers from VideoExtractor
                Task {
                    let cookies = await VideoExtractor.shared.getCookies(for: result.videoURL)
                    let capturedHeaders = await VideoExtractor.shared.getLastRequestHeaders()
                    
                    if !cookies.isEmpty {
                        AppLog.info("DownloadManager: Got \(cookies.count) cookies for video download")
                        item.setCookies(cookies)
                    }
                    if !capturedHeaders.isEmpty {
                        AppLog.info("DownloadManager: Got captured headers: \(capturedHeaders.keys.joined(separator: ", "))")
                        item.setCapturedHeaders(capturedHeaders)
                    }
                    
                    // For sites with token single-use, download in WebView session
                    // Check if video URL has token-like pattern
                    let videoURLString = result.videoURL.absoluteString
                    let needsWebViewDownload = videoURLString.contains("v-acctoken") || 
                        videoURLString.contains("token") || 
                        videoURLString.contains("signature") ||
                        videoURLString.contains("expires") ||
                        videoURLString.contains("auth")
                    
                    if needsWebViewDownload {
                        AppLog.info("DownloadManager: Using WebView session download for token-protected video")
                        // Download in WebView session (uses fresh token/cookies from page session)
                        if let localURL = await VideoExtractor.shared.downloadVideoInWebView(item: item) {
                            AppLog.info("DownloadManager: WebView session download completed: \(localURL)")
                            await MainActor.run {
                                item.complete(fileURL: localURL)
                            }
                        } else {
                            AppLog.error("DownloadManager: WebView session download failed, falling back to background download")
                            await MainActor.run {
                                // Fallback to background download with captured headers
                                item.start()
                            }
                        }
                    } else {
                        // Normal background download
                        AppLog.info("DownloadManager: Using normal background download")
                        item.start()
                    }
                }
            }
        }
    }
    
    // Non-async version for ShareExtension callback
    func addDownloadWithExtractionSync(url: URL) {
        Task {
            await addDownloadWithExtraction(url: url)
        }
    }

    /// Thêm download trực tiếp (URL video đã biết)
    func addDownload(url: URL) {
        if downloads.contains(where: { $0.originalURL == url && $0.status != .completed && $0.status != .failed("") }) {
            return
        }

        let item = DownloadItem(url: url)
        item.videoURL = url
        item.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        downloads.insert(item, at: 0)
        persistDownloads()
        item.start()
    }

    func removeDownload(id: UUID) {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            let item = downloads[index]
            item.cancel()
            downloads.remove(at: index)
            persistDownloads()
        }
    }

    func removeDownloads(at offsets: IndexSet) {
        for index in offsets {
            let item = downloads[index]
            item.cancel()
        }
        downloads.remove(atOffsets: offsets)
        persistDownloads()
    }

    func clearCompleted() {
        downloads.removeAll { $0.status == .completed }
        persistDownloads()
    }

    private func persistDownloads() {
        // Only persist metadata, not the actual files
        let data = downloads.compactMap { item -> [String: Any]? in
            guard item.status == .completed || item.status == .downloading || item.status == .pending || item.status == .extracting else { return nil }
            return [
                "id": item.id.uuidString,
                "originalURL": item.originalURL.absoluteString,
                "videoURL": item.videoURL?.absoluteString ?? "",
                "title": item.title,
                "progress": item.progress,
                "status": statusToString(item.status),
                "fileSize": item.fileSize,
                "downloadedBytes": item.downloadedBytes,
                "localFilePath": item.localFileURL?.path ?? "",
                "thumbnailURL": item.thumbnailURL?.absoluteString ?? "",
                "duration": item.duration ?? 0,
                "createdAt": item.createdAt.timeIntervalSince1970
            ]
        }

        UserDefaults.standard.set(data, forKey: downloadsKey)
    }

    private func loadPersistedDownloads() {
        guard let data = UserDefaults.standard.array(forKey: downloadsKey) as? [[String: Any]] else { return }

        for dict in data {
            guard let urlString = dict["originalURL"] as? String,
                  let url = URL(string: urlString),
                  let idString = dict["id"] as? String,
                  let _ = UUID(uuidString: idString) else { continue }

            let item = DownloadItem(url: url)
            item.title = dict["title"] as? String ?? ""
            item.progress = dict["progress"] as? Double ?? 0
            item.fileSize = dict["fileSize"] as? Int64 ?? 0
            item.downloadedBytes = dict["downloadedBytes"] as? Int64 ?? 0
            item.videoURL = (dict["videoURL"] as? String).flatMap(URL.init)
            item.thumbnailURL = (dict["thumbnailURL"] as? String).flatMap(URL.init)
            item.duration = dict["duration"] as? TimeInterval

            if let statusString = dict["status"] as? String {
                item.status = stringToStatus(statusString)
            }

            if let filePath = dict["localFilePath"] as? String, !filePath.isEmpty {
                item.localFileURL = URL(fileURLWithPath: filePath)
            }

            item.objectWillChange
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)

            downloads.append(item)

            // Resume incomplete downloads
            if item.status == .downloading || item.status == .pending || item.status == .extracting {
                if item.status == .extracting {
                    // Re-extract
                    Task {
                        await addDownloadWithExtraction(url: item.originalURL)
                    }
                } else {
                    item.start()
                }
            }
        }
    }

    private func statusToString(_ status: DownloadStatus) -> String {
        switch status {
        case .pending: return "pending"
        case .extracting: return "extracting"
        case .downloading: return "downloading"
        case .completed: return "completed"
        case .failed(let err): return "failed:\(err)"
        }
    }

    private func stringToStatus(_ string: String) -> DownloadStatus {
        if string == "pending" { return .pending }
        if string == "extracting" { return .extracting }
        if string == "downloading" { return .downloading }
        if string == "completed" { return .completed }
        if string.hasPrefix("failed:") {
            let err = String(string.dropFirst("failed:".count))
            return .failed(err)
        }
        return .pending
    }
}
