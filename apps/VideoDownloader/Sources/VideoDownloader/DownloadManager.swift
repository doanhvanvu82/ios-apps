import Foundation

#if os(iOS) || os(macOS)
import SwiftUI
import Combine
import UIKit
import AVKit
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
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? nil
        DispatchQueue.main.async {
            self.localFileURL = fileURL
            self.status = .completed
            self.progress = 1
            if let size {
                self.fileSize = size
                self.downloadedBytes = size
            }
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
        guard let fileURL = localFileURL else {
            AppLog.error("DownloadItem: openFile() - localFileURL is nil")
            return
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            AppLog.error("DownloadItem: openFile() - file not found: \(fileURL.path)")
            return
        }
        AppLog.info("DownloadItem: openFile() - \(fileURL.path)")
        let player = AVPlayer(url: fileURL)
        let playerVC = AVPlayerViewController()
        playerVC.player = player
        playerVC.allowsPictureInPicturePlayback = true
        if let topVC = Self.topViewController() {
            topVC.present(playerVC, animated: true) {
                player.play()
            }
        }
        #endif
    }

    /// View controller trên cùng — context menu/sheet có thể đang chiếm rootVC,
    /// present thẳng từ rootVC lúc đó sẽ không hiện gì.
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .first { $0.activationState == .foregroundActive } as? UIWindowScene
        var top = (scene ?? UIApplication.shared.connectedScenes.first as? UIWindowScene)?
            .windows.first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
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
        // Avoid duplicate if same original URL already exists and not failed
        if downloads.contains(where: { $0.originalURL == url && $0.status != .completed && $0.status != .failed("") }) {
            AppLog.info("DownloadManager: Duplicate URL skipped: \(url.absoluteString)")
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
                    
                    // Download trực tiếp bằng background URLSession, dùng cookies + headers
                    // capture được từ webview (Referer/UA/Sec-Fetch do BackgroundDownloader lo).
                    // KHÔNG load lại video URL trong webview: TikTok/ATS huỷ navigation nên
                    // không tải được gì, chỉ tốn 120s chờ rồi mới fallback.
                    AppLog.info("DownloadManager: Using normal background download")
                    await MainActor.run {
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
        // Không gán videoURL = url: url có thể là TRANG web (TikTok short link, trang player…)
        // → phải extract để lấy URL file video thật.
        Task {
            await addDownloadWithExtraction(url: url)
        }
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
                // Không có videoURL nghĩa là chưa extract xong (hoặc bị mất khi lưu):
                // KHÔNG tải originalURL vì đó là trang HTML, không phải video.
                if item.status == .extracting || item.videoURL == nil {
                    AppLog.info("DownloadManager: Resume \(urlString) — extract lại (videoURL nil hoặc đang extract)")
                    item.status = .pending
                    Task {
                        await addDownloadWithExtraction(url: item.originalURL)
                    }
                } else if !isVideoFileURL(item.videoURL!) {
                    // videoURL là trang web (short link TikTok...) chứ không phải file video thật
                    // → extract lại để lấy URL video
                    AppLog.info("DownloadManager: Resume \(urlString) — videoURL là trang web, extract lại")
                    item.status = .pending
                    Task {
                        await addDownloadWithExtraction(url: item.originalURL)
                    }
                } else {
                    item.start()
                }
            }
            // Completed items: validate file still exists
            else if item.status == .completed {
                if let fileURL = item.localFileURL,
                   !FileManager.default.fileExists(atPath: fileURL.path) {
                    AppLog.warning("DownloadManager: Completed file missing, re-extract: \(urlString)")
                    item.status = .pending
                    Task {
                        await addDownloadWithExtraction(url: item.originalURL)
                    }
                }
            }
        }
    }

    private func isVideoFileURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "m4v", "webm", "mkv", "avi", "m3u8"].contains(ext) { return true }
        let query = url.query?.lowercased() ?? ""
        return query.contains("mime_type=video_mp4") || query.contains("mime_type=video_hls") || query.contains("video/mp4") || query.contains("video/hls")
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
