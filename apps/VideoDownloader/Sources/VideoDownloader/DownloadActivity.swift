import Foundation

#if os(iOS)
import BackgroundTasks

/// Khung tiến trình hệ thống (đầu màn hình / Dynamic Island) cho một lượt tải, dùng
/// `BGContinuedProcessingTask` (iOS 26+): app được chạy tiếp sau khi người dùng thoát,
/// nên cả bước trích xuất (WKWebView) lẫn tải đều không dừng. Phải `begin` lúc app đang
/// foreground — tức ngay khi người dùng bấm tải. iOS < 26: không làm gì.
/// Chỉ gọi trên main thread.
final class DownloadActivity {
    private let identifier: String
    /// BGContinuedProcessingTask (stored property không gắn @available được)
    private var task: AnyObject?
    private var title = "Đang tải video"
    private var subtitle = ""
    private var downloaded: Int64 = 0
    private var total: Int64 = 0
    private var lastSubtitleUpdate = Date.distantPast
    private var finished = false
    /// Người dùng bấm dừng trên khung hệ thống, hoặc iOS thu hồi task
    var onExpire: (() -> Void)?

    init(itemID: UUID) {
        identifier = "vn.vudv.videodownloader.download.\(itemID.uuidString)"
    }

    func begin(subtitle: String) {
        guard #available(iOS 26.0, *) else { return }
        self.subtitle = subtitle
        // Identifier duy nhất theo item: đăng ký trùng identifier sẽ ném exception.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] bgTask in
            guard let self, let task = bgTask as? BGContinuedProcessingTask else {
                bgTask.setTaskCompleted(success: false)
                return
            }
            self.attach(task)
        }
        guard registered else {
            AppLog.error("DownloadActivity: register thất bại \(identifier)")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            AppLog.info("DownloadActivity: submit \(identifier)")
        } catch {
            AppLog.error("DownloadActivity: submit lỗi \(error)")
        }
    }

    func setTitle(_ newTitle: String) {
        guard !newTitle.isEmpty else { return }
        title = newTitle
        pushTitle()
    }

    func update(downloaded: Int64, total: Int64) {
        self.downloaded = downloaded
        self.total = total
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else { return }
        applyProgress(to: task)
        // didWriteData gọi rất dày; đổi subtitle tối đa 1 lần/giây
        if Date().timeIntervalSince(lastSubtitleUpdate) >= 1 {
            lastSubtitleUpdate = Date()
            subtitle = Self.progressText(downloaded: downloaded, total: total)
            pushTitle()
        }
    }

    func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        guard #available(iOS 26.0, *) else { return }
        if let task = task as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: success)
        } else {
            // Còn nằm trong hàng đợi, chưa chạy
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        AppLog.info("DownloadActivity: kết thúc \(identifier) success=\(success)")
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGContinuedProcessingTask) {
        AppLog.info("DownloadActivity: task bắt đầu chạy \(identifier)")
        if finished {
            task.setTaskCompleted(success: true)
            return
        }
        self.task = task
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                AppLog.info("DownloadActivity: hết hạn / người dùng dừng")
                self?.onExpire?()
            }
        }
        applyProgress(to: task)
        pushTitle()
    }

    @available(iOS 26.0, *)
    private func applyProgress(to task: BGContinuedProcessingTask) {
        // Chưa biết dung lượng (đang trích xuất / server không gửi độ dài) → tiến trình không xác định
        task.progress.totalUnitCount = total > 0 ? total : 0
        task.progress.completedUnitCount = total > 0 ? min(downloaded, total) : 0
    }

    private func pushTitle() {
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else { return }
        task.updateTitle(title, subtitle: subtitle)
    }

    static func progressText(downloaded: Int64, total: Int64) -> String {
        let mb = { (bytes: Int64) in String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        guard total > 0 else { return mb(downloaded) }
        let percent = Int(Double(downloaded) / Double(total) * 100)
        return "\(mb(downloaded)) / \(mb(total)) (\(percent)%)"
    }
}
#else
final class DownloadActivity {
    var onExpire: (() -> Void)?
    init(itemID: UUID) {}
    func begin(subtitle: String) {}
    func setTitle(_ newTitle: String) {}
    func update(downloaded: Int64, total: Int64) {}
    func finish(success: Bool) {}
    static func progressText(downloaded: Int64, total: Int64) -> String { "" }
}
#endif
