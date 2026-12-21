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

    /// Item còn đang chạy (hiện ở mục "Đang tải")
    var isActive: Bool {
        switch self {
        case .pending, .extracting, .downloading: return true
        case .completed, .failed: return false
        }
    }
}

/// File video đã tải xong — nguồn sự thật là thư mục trên đĩa, không phải UserDefaults.
struct DownloadedFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let createdAt: Date

    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

/// Một lần tải thất bại (hiện trong sheet log)
struct DownloadError: Identifiable, Hashable {
    let id = UUID()
    let date = Date()
    let message: String
    let sourceURL: String
}

/// Model một download item (chỉ tồn tại trong lúc đang tải)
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
    /// Đang chờ người dùng vượt Cloudflare trong WebView có giao diện
    @Published var isWaitingVerification = false

    private var cookies: [HTTPCookie] = []
    private var capturedHeaders: [String: String] = [:]
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    /// Khung tiến trình hệ thống (iOS 26+)
    let activity: DownloadActivity

    init(url: URL) {
        self.originalURL = url
        self.activity = DownloadActivity(itemID: id)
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

        // HLS là nhiều request (playlist + segment) nên không đi qua background URLSession
        // một-URL được: tự tải từng segment rồi ghép/remux. Xem HLSDownloader.
        if let mediaURL = hlsURL ?? videoURL, MediaCandidate.kind(of: mediaURL) == .hls {
            startHLS(playlistURL: mediaURL)
            return
        }

        BackgroundDownloader.shared.startDownload(for: self)
    }

    private var hlsTask: Task<Void, Never>?

    private func startHLS(playlistURL: URL) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let directory = documents.appendingPathComponent("VideoDownloader/Downloads", isDirectory: true)
        let name = Self.fileName(for: originalURL)
        var options = HLSDownloader.Options(headers: getCapturedHeaders(), cookies: getCookies())
        options.referer = originalURL.absoluteString

        hlsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await HLSDownloader.download(itemID: self.id, playlistURL: playlistURL,
                                                              directory: directory, name: name, options: options) { progress in
                    self.updateProgress(progress.fraction, downloaded: progress.downloaded, total: progress.downloaded)
                }
                switch output {
                case .mp4(let url), .raw(let url, _):
                    self.complete(fileURL: url)
                }
            } catch {
                if Task.isCancelled { return }
                self.fail(error: error)
            }
        }
    }

    /// Tên file từ URL gốc của trang (bỏ query, ký tự lạ).
    static func fileName(for url: URL) -> String {
        var base = url.host.map { $0.replacingOccurrences(of: "www.", with: "") } ?? "video"
        if let last = url.pathComponents.last(where: { !$0.isEmpty && $0 != "/" }) {
            base += "-" + last
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        base = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.prefix(80))
        return base.isEmpty ? UUID().uuidString : base
    }

    func cancel() {
        hlsTask?.cancel()
        HLSDownloader.cancel(itemID: id)
        BackgroundDownloader.shared.cancel(itemID: id)
        cleanupBackgroundTask()
    }

    func updateProgress(_ progress: Double, downloaded: Int64, total: Int64) {
        DispatchQueue.main.async {
            self.progress = progress
            self.downloadedBytes = downloaded
            self.fileSize = total
            self.activity.update(downloaded: downloaded, total: total)
        }
    }

    func complete(fileURL: URL) {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? nil
        DispatchQueue.main.async {
            self.localFileURL = fileURL
            self.progress = 1
            if let size {
                self.fileSize = size
                self.downloadedBytes = size
            }
            self.cleanupBackgroundTask()
            self.status = .completed
        }
    }

    func fail(error: Error) {
        DispatchQueue.main.async {
            self.cleanupBackgroundTask()
            self.status = .failed(error.localizedDescription)
        }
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

/// Mở / chia sẻ file video trên đĩa
enum VideoFileActions {
    #if os(iOS) || os(macOS)
    static func open(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            AppLog.error("VideoFileActions: file không tồn tại: \(url.path)")
            return
        }
        AppLog.info("VideoFileActions: mở \(url.lastPathComponent)")
        let player = AVPlayer(url: url)
        let playerVC = AVPlayerViewController()
        playerVC.player = player
        playerVC.allowsPictureInPicturePlayback = true
        if let topVC = topViewController() {
            topVC.present(playerVC, animated: true) { player.play() }
        }
    }

    static func share(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let topVC = topViewController() {
            topVC.present(activityVC, animated: true)
        }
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
    #endif
}

/// Quản lý download: `downloads` chỉ chứa item ĐANG tải; `downloadedFiles` quét từ đĩa.
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    /// Item đang tải — tải xong hoặc lỗi thì biến khỏi danh sách này
    @Published private(set) var downloads: [DownloadItem] = []
    /// File video có thật trong Documents/VideoDownloader/Downloads
    @Published private(set) var downloadedFiles: [DownloadedFile] = []
    /// Lỗi trong phiên này (sheet log)
    @Published private(set) var errors: [DownloadError] = []
    /// Banner lỗi gần nhất dưới ô nhập link
    @Published var lastErrorBanner: String?
    /// Trang cần người dùng xác minh (Cloudflare) — ContentView mở sheet browser
    @Published var pendingVerificationURL: URL?

    private var cancellables = Set<AnyCancellable>()
    private let legacyStateKey = "VideoDownloader.downloads"

    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv", "avi"]

    private init() {
        // Bản cũ lưu item dở dang vào UserDefaults → mở app lại thành "Đang chờ" vĩnh viễn.
        // Giờ đĩa là nguồn sự thật, xoá state cũ một lần.
        UserDefaults.standard.removeObject(forKey: legacyStateKey)
        refreshDownloadedFiles()
    }

    // MARK: - Thư mục

    var downloadsDirectory: URL {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsURL.appendingPathComponent("VideoDownloader/Downloads", isDirectory: true)
    }

    /// Quét lại file video trên đĩa
    func refreshDownloadedFiles() {
        let fm = FileManager.default
        let dir = downloadsDirectory
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []

        var files: [DownloadedFile] = []
        for url in urls {
            guard Self.videoExtensions.contains(url.pathExtension.lowercased()) else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            guard size > 0 else { continue }  // file 0 byte = tải hỏng, không hiện
            let date = values.creationDate ?? values.contentModificationDate ?? Date.distantPast
            files.append(DownloadedFile(url: url, size: size, createdAt: date))
        }

        files.sort { $0.createdAt > $1.createdAt }
        let result = files
        if Thread.isMainThread {
            downloadedFiles = result
        } else {
            DispatchQueue.main.async { self.downloadedFiles = result }
        }
        AppLog.info("DownloadManager: quét đĩa → \(result.count) video")
    }

    func deleteDownloadedFile(_ file: DownloadedFile) {
        do {
            try FileManager.default.removeItem(at: file.url)
            AppLog.info("DownloadManager: xoá file \(file.name)")
        } catch {
            AppLog.error("DownloadManager: xoá file lỗi: \(error)")
            recordError("Không xoá được \(file.name): \(error.localizedDescription)", source: file.name)
        }
        refreshDownloadedFiles()
    }

    func deleteDownloadedFiles(at offsets: IndexSet) {
        for index in offsets where downloadedFiles.indices.contains(index) {
            let file = downloadedFiles[index]
            try? FileManager.default.removeItem(at: file.url)
            AppLog.info("DownloadManager: xoá file \(file.name)")
        }
        refreshDownloadedFiles()
    }

    // MARK: - Thêm download

    /// Thêm download với trích xuất video tự động
    func addDownloadWithExtraction(url: URL) async {
        // Đã có item cùng URL đang chạy → không tạo trùng
        if downloads.contains(where: { $0.originalURL == url }) {
            AppLog.info("DownloadManager: Duplicate URL skipped: \(url.absoluteString)")
            return
        }

        let item = DownloadItem(url: url)
        item.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Khi xong/lỗi → biến khỏi "Đang tải", ghi log lỗi nếu có
        item.$status
            .sink { [weak self] status in
                switch status {
                case .completed:
                    self?.finishActive(item, error: nil)
                case .failed(let message):
                    self?.finishActive(item, error: message)
                default:
                    break
                }
            }
            .store(in: &cancellables)

        await MainActor.run {
            downloads.insert(item, at: 0)
            // Submit ngay lúc bấm tải (app còn foreground) để thoát app vẫn trích xuất + tải tiếp
            item.activity.onExpire = { [weak self] in self?.cancelDownload(id: item.id) }
            item.activity.begin(subtitle: url.host ?? url.absoluteString)
        }

        await MainActor.run { item.status = .extracting }
        AppLog.info("DownloadManager: Starting extraction... \(url.absoluteString)")

        // HTML trước (chạy được ở nền, ~1s). Không dùng cookie/header của WebView ở nhánh này:
        // đó là dữ liệu của lần trích xuất WebView trước, có thể của trang khác.
        if let found = await HTMLVideoExtractor.fetch(pageURL: url) {
            AppLog.info("DownloadManager: lấy link từ HTML (không cần WebView): \(found.videoURL.absoluteString)")
            let title = found.title ?? url.host ?? ""
            await MainActor.run {
                item.videoURL = found.videoURL
                item.title = title
                item.thumbnailURL = found.thumbnail
                item.activity.setTitle(title)
                item.start()
            }
            return
        }

        let result = await VideoExtractor.shared.extract(from: url)

        if !result.isSuccess {
            let message = result.title.isEmpty ? "Không trích xuất được video" : result.title
            if message.hasPrefix("CLOUDFLARE_CHALLENGE") {
                // Giữ item (không đánh failed) để người dùng xác minh xong thì tải tiếp
                AppLog.warning("DownloadManager: Cloudflare challenge tại \(url.absoluteString) — chờ xác minh")
                await MainActor.run {
                    item.isWaitingVerification = true
                    item.activity.setTitle("Cần xác minh trình duyệt")
                    lastErrorBanner = nil
                    pendingVerificationURL = url
                }
                return
            }
            await MainActor.run { item.status = .failed(message) }
            return
        }

        await MainActor.run {
            item.videoURL = result.videoURL
            item.title = result.title
            item.thumbnailURL = result.thumbnailURL
            item.duration = result.duration
            item.activity.setTitle(result.title)
        }

        let cookies = await VideoExtractor.shared.getCookies(for: result.videoURL)
        let capturedHeaders = await VideoExtractor.shared.getLastRequestHeaders()
        if !cookies.isEmpty { item.setCookies(cookies) }
        if !capturedHeaders.isEmpty { item.setCapturedHeaders(capturedHeaders) }

        await MainActor.run { item.start() }
    }

    func addDownloadWithExtractionSync(url: URL) {
        Task { await addDownloadWithExtraction(url: url) }
    }

    /// Thêm download từ URL người dùng dán (có thể là trang web → luôn extract)
    func addDownload(url: URL) {
        Task { await addDownloadWithExtraction(url: url) }
    }

    /// Huỷ một item đang tải
    func cancelDownload(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        let item = downloads[index]
        if item.isWaitingVerification, pendingVerificationURL == item.originalURL {
            pendingVerificationURL = nil
        }
        item.cancel()
        item.activity.finish(success: false)
        downloads.remove(at: index)
        AppLog.info("DownloadManager: huỷ tải \(item.originalURL.absoluteString)")
    }

    // MARK: - Kết thúc item

    private func finishActive(_ item: DownloadItem, error: String?) {
        item.activity.finish(success: error == nil)
        if let error {
            AppLog.error("DownloadManager: tải thất bại \(item.originalURL.absoluteString) — \(error)")
            recordError(error, source: item.originalURL.absoluteString)
            lastErrorBanner = error
        } else {
            AppLog.info("DownloadManager: tải xong \(item.localFileURL?.lastPathComponent ?? "?")")
            // Refresh đĩa trước để mục "Đã tải" đã có file khi row biến mất
            refreshDownloadedFiles()
        }

        // Bỏ khỏi danh sách đang tải (có animation ở UI)
        if let index = downloads.firstIndex(where: { $0.id == item.id }) {
            downloads.remove(at: index)
        }
    }

    private func recordError(_ message: String, source: String) {
        errors.insert(DownloadError(message: message, sourceURL: source), at: 0)
        if errors.count > 50 { errors.removeLast(errors.count - 50) }
    }

    func clearErrors() {
        errors.removeAll()
        lastErrorBanner = nil
    }

    /// Người dùng đã xác minh xong trong WebView có giao diện → thử lại
    func retryAfterVerification() {
        guard let url = pendingVerificationURL else { return }
        pendingVerificationURL = nil
        AppLog.info("DownloadManager: thử lại sau xác minh \(url.absoluteString)")
        // Bỏ item đang chờ: addDownloadWithExtraction chặn URL trùng trong `downloads`
        for item in downloads where item.originalURL == url && item.isWaitingVerification {
            item.activity.finish(success: false)
        }
        downloads.removeAll { $0.originalURL == url && $0.isWaitingVerification }
        Task { await addDownloadWithExtraction(url: url) }
    }

    /// Người dùng bỏ qua xác minh
    func cancelVerification() {
        guard let url = pendingVerificationURL else { return }
        pendingVerificationURL = nil
        for item in downloads where item.originalURL == url && item.isWaitingVerification {
            item.activity.finish(success: false)
            recordError("Đã bỏ qua xác minh trang", source: url.absoluteString)
        }
        downloads.removeAll { $0.originalURL == url && $0.isWaitingVerification }
    }
}
