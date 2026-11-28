import Foundation
import UIKit

/// Upload nền THẬT qua **URLSession background** — daemon `nsurlsessiond` của
/// iOS giữ luồng đẩy dữ liệu: kill app vẫn tiếp tục, mất mạng tự resume, xong
/// hệ thống đánh thức app để ghi kết quả vào index. Đây là cách app
/// Google Drive/Photos upload thật (không phải hack âm thanh/vị trí).
///
/// Chia việc: DriveClient chuẩn bị (đặt placement, tạo cây thư mục, mở resumable
/// session lấy upload URL) rồi giao **file part** cho uploader. Trạng thái job
/// persist trong MyDrive.meta/bg-jobs.json — sống qua kill app/reboot.
///
/// **Resume đúng chỗ**: job lưu `offset` (byte server đã nhận). Lần chạy sau,
/// `resume()` hỏi lại `Range` server còn giữ (session resumable sống ~7 ngày)
/// rồi chỉ giao phần còn lại — không đẩy lại từ 0 (bản cũ mất offset → mỗi lần
/// app mở là upload lại toàn bộ part → 1135 part bị nhân đôi trên Drive).
final class BackgroundUploader: NSObject {
    static let shared = BackgroundUploader()

    /// Một nhiệm vụ upload nền (persist JSON).
    struct Job: Codable {
        var email: String              // account upload
        var path: String               // path logic trong mirror (vd "Ảnh/a.jpg")
        var partIndex: Int
        var partSize: Int64
        var remoteName: String
        var uploadURL: String          // URL session resumable đã mở sẵn
        var fileURL: String            // file part trên đĩa (tmp, ổn định)
        var createdAt: Date
        /// Số byte server đã nhận (Content-Range offset). Cập nhật mỗi lần giao
        /// nền; lần chạy sau chỉ đẩy phần còn lại.
        var offset: Int64 = 0
    }

    @Published private(set) var activeCount: Int = 0

    private var session: URLSession!
    /// taskIdentifier (ổn định qua các lần chạy của cùng session) → job.
    private var jobs: [Int: Job] = [:]
    /// Buffer gom response JSON của Drive cho từng task (background data delegate).
    private var buffers: [Int: Data] = [:]
    private let jobsFile: URL
    private let queue = DispatchQueue(label: "vn.vudv.mydrive.bgupload")
    /// Chống gọi finishJob 2 lần cho cùng task (didCompleteWithError + finalize).
    private var finishing: Set<Int> = []

    private override init() {
        jobsFile = AppPaths.meta.appendingPathComponent("bg-jobs.json")
        super.init()
        let cfg = URLSessionConfiguration.background(withIdentifier: "vn.vudv.mydrive.upload")
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true     // iOS đánh thức app khi có sự kiện
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForResource = 24 * 3600
        cfg.allowsCellularAccess = false
        cfg.allowsExpensiveNetworkAccess = false
        cfg.allowsConstrainedNetworkAccess = false
        cfg.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        loadJobs()
    }

    // MARK: - Giao việc

    /// Bắt đầu upload 1 part nền. Trả true nếu đã giao (job mới hoặc đang có sẵn).
    @discardableResult
    func start(job: Job) -> Bool {
        queue.sync { [weak self] in
            guard let self else { return false }
            // Trùng (path, partIndex) đang chạy → bỏ qua (requeue có thể gọi lại).
            if self.jobs.values.contains(where: { $0.path == job.path && $0.partIndex == job.partIndex }) {
                AppLog.log("bgup", "⏭️ Đã có job nền cho \(job.remoteName) — bỏ qua")
                return true
            }
            guard self.dispatchLocked(job) else { return false }
            return true
        }
    }

    /// Giao 1 job (đã có trong jobs) — tạo uploadTask từ `offset`.
    /// Trả false nếu file part không còn (job bị bỏ).
    @discardableResult
    private func dispatchLocked(_ job: Job) -> Bool {
        guard FileManager.default.fileExists(atPath: job.fileURL) else {
            AppLog.log("bgup", "🧹 Job \(job.remoteName): file part không còn — bỏ")
            return false
        }
        var req = URLRequest(url: URL(string: job.uploadURL)!)
        req.httpMethod = "PUT"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let offset = max(0, min(job.offset, job.partSize))
        if offset >= job.partSize {
            // Server đã nhận hết nhưng chưa chốt — hỏi lại trạng thái.
            finalize(taskID: -1, job: job)
            return true
        }
        req.setValue("bytes \(offset)-\(job.partSize - 1)/\(job.partSize)", forHTTPHeaderField: "Content-Range")
        let task = self.session.uploadTask(with: req, fromFile: URL(fileURLWithPath: job.fileURL))
        self.jobs[task.taskIdentifier] = job
        self.persistLocked()
        self.refreshActiveCountLocked()
        task.resume()
        AppLog.log("bgup", "🚀 Nền: \(job.remoteName) (\(ByteFmt.string(job.partSize))) từ byte \(offset) → \(job.email) [task \(task.taskIdentifier)]")
        return true
    }

    /// Có job nền đang chạy cho (path, partIndex)?
    func hasActiveJob(path: String, partIndex: Int) -> Bool {
        queue.sync { jobs.values.contains { $0.path == path && $0.partIndex == partIndex } }
    }

    /// Tổng số job đang chạy (UI hiển thị).
    var count: Int { queue.sync { jobs.count } }

    // MARK: - Resume sau khi app mở lại

    /// Hỏi server resumable session còn sống không và đã nhận tới đâu; cập nhật
    /// offset + giao lại phần còn thiếu. Gọi khi app mở lại (foreground) — token
    /// có thể đã đổi nên phải hỏi lại, không dùng lại offset cũ một cách mù quáng.
    func resumePending() {
        let pending = queue.sync { Array(jobs.values) }
        guard !pending.isEmpty else { return }
        AppLog.log("bgup", "🔄 Kiểm tra \(pending.count) job nền còn dở…")
        Task { [weak self] in
            guard let self else { return }
            for job in pending {
                await self.resumeOne(job)
            }
        }
    }

    private func resumeOne(_ job: Job) async {
        guard let client = AccountStore.shared.client(for: job.email) else {
            AppLog.log("bgup", "⚠️ Job \(job.remoteName): account \(job.email) không còn — bỏ")
            queue.sync { self.jobs = self.jobs.filter { $0.value.path != job.path || $0.value.partIndex != job.partIndex } }
            return
        }
        do {
            let acked = try await client.resumableAcked(uploadURL: job.uploadURL, totalSize: job.partSize)
            if acked < 0 {
                // Server đã nhận đủ + chốt (200/201 kèm file JSON) — lấy id.
                let file = try await client.resumableStatus(uploadURL: job.uploadURL, totalSize: job.partSize)
                queue.sync {
                    self.finishJob(taskID: nil, jobID: (job.path, job.partIndex), fileID: file.id, error: nil)
                }
                return
            }
            var updated = job
            updated.offset = acked
            queue.sync {
                if self.jobs.values.contains(where: { $0.path == job.path && $0.partIndex == job.partIndex }) {
                    // Đang chạy — chỉ cập nhật offset (task hiện tại đã cầm offset cũ).
                    for (k, v) in self.jobs where v.path == job.path && v.partIndex == job.partIndex {
                        var copy = v
                        copy.offset = max(v.offset, acked)
                        self.jobs[k] = copy
                    }
                    self.persistLocked()
                } else {
                    _ = self.dispatchLocked(updated)
                }
            }
        } catch {
            AppLog.log("bgup", "⚠️ Không hỏi được trạng thái \(job.remoteName): \(error.localizedDescription) — giữ job, thử lần sau")
        }
    }

    // MARK: - Persist

    private func loadJobs() {
        guard let data = try? Data(contentsOf: jobsFile),
              let list = try? JSONDecoder().decode([Job].self, from: data) else { return }
        for j in list {
            // Job cũ chưa có task (app chết trước khi start) — file part còn thì
            // giao lại nền, không còn thì bỏ (requeue của engine sẽ mở lại).
            if FileManager.default.fileExists(atPath: j.fileURL) {
                _ = dispatchLocked(j)
            }
        }
        if !list.isEmpty {
            AppLog.log("bgup", "📂 Xử lý \(list.count) job nền từ phiên trước")
        }
    }

    /// Gọi trong queue.sync.
    private func persistLocked() {
        let list = Array(jobs.values)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: jobsFile, options: .atomic)
        }
    }

    private func refreshActiveCountLocked() {
        let n = jobs.count
        DispatchQueue.main.async { [weak self] in
            self?.activeCount = n
        }
    }

    // MARK: - Kết thúc job

    /// Kết thúc 1 task (có taskID) hoặc 1 job (path, partIndex).
    private func finishJob(taskID: Int?, jobID: (path: String, partIndex: Int)?, fileID: String?, error: String?) {
        queue.sync {
            var job: Job?
            if let taskID, !self.finishing.contains(taskID) {
                self.finishing.insert(taskID)
                job = self.jobs.removeValue(forKey: taskID)
                self.buffers[taskID] = nil
            } else if let jobID {
                // Dọn mọi task đang chạy của job này (resume lúc đang chạy).
                for (k, v) in self.jobs where v.path == jobID.path && v.partIndex == jobID.partIndex {
                    self.jobs.removeValue(forKey: k)
                    self.buffers[k] = nil
                    self.finishing.insert(k)
                    job = v
                }
            }
            guard let job else { return }
            self.persistLocked()
            self.refreshActiveCountLocked()
            if let fileID {
                AppLog.log("bgup", "✅ Nền xong: \(job.remoteName) → \(fileID)")
                IndexStore.shared.updatePart(
                    path: job.path, partIndex: job.partIndex,
                    accountEmail: job.email, driveFileId: fileID
                )
                // Part cuối của file xong → hoàn tất op upload tương ứng trong
                // journal (nếu còn — op có thể đã bị complete vì lý do khác).
                IndexStore.shared.withNode(at: job.path) { node in
                    guard let parts = node.parts, !parts.isEmpty else { return }
                    let allDone = parts.allSatisfy { $0.driveFileId != nil }
                    guard allDone else { return }
                    // Tất cả part có ID → op upload path này coi như xong.
                    Journal.shared.completeUpload(path: job.path)
                }
            } else {
                AppLog.log("bgup", "❌ Nền lỗi: \(job.remoteName) — \(error ?? "?")")
            }
            try? FileManager.default.removeItem(atPath: job.fileURL)
            // Engine quét lại (mirror index, hoàn tất node nếu đủ part).
            SyncEngine.triggerSyncPublic()
        }
    }

    /// Chốt job khi server đã nhận đủ (offset >= partSize) mà chưa có task.
    private func finalize(taskID: Int, job: Job) {
        guard let client = AccountStore.shared.client(for: job.email) else { return }
        Task {
            do {
                let file = try await client.resumableStatus(uploadURL: job.uploadURL, totalSize: job.partSize)
                queue.sync { self.finishJob(taskID: nil, jobID: (job.path, job.partIndex), fileID: file.id, error: nil) }
            } catch {
                AppLog.log("bgup", "⚠️ Chốt \(job.remoteName) lỗi: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - URLSessionDataDelegate (background session)

extension BackgroundUploader: URLSessionDataDelegate {
    /// iOS đánh thức app (kể cả cold start) khi có sự kiện nền: app phải dựng lại
    /// session (init của singleton tự làm) rồi BÁO LẠI qua completion handler.
    static var pendingCompletion: (() -> Void)?

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        let http = task.response as? HTTPURLResponse
        let body = queue.sync { buffers[taskID] } ?? Data()

        if let error {
            // Cancelled (không phải fail thật) — iOS sẽ tự nối lại khi app sống lại.
            if (error as NSError).code == NSURLErrorCancelled { return }
            finishJob(taskID: taskID, jobID: nil, fileID: nil, error: error.localizedDescription)
            return
        }
        switch http?.statusCode ?? 0 {
        case 200, 201:
            // Đủ bytes: server trả metadata file JSON → lấy id.
            let fileID = body.count > 0
                ? (try? JSONDecoder().decode(DriveFile.self, from: body))?.id
                : nil
            finishJob(taskID: taskID, jobID: nil, fileID: fileID, error: fileID == nil ? "200 nhưng không đọc được id" : nil)
        case 401:
            // Token hết hạn giữa chừng — engine tự xếp lại (part vẫn unfinished).
            finishJob(taskID: taskID, jobID: nil, fileID: nil, error: "Token hết hạn (401) — sẽ thử lại")
        default:
            finishJob(taskID: taskID, jobID: nil, fileID: nil, error: "HTTP \(http?.statusCode ?? 0): \(String(decoding: body.prefix(200), as: UTF8.self))")
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        queue.async { [weak self] in
            self?.buffers[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    /// Cuộc đánh thức nền kết thúc — phải gọi completion iOS đã trao cho
    /// AppDelegate.application(_:handleEventsForBackgroundURLSession:).
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // Như downloader: giao lô upload kế tiếp + ghi index TRƯỚC khi báo iOS
        // "xong", nếu không app bị đóng băng và lô sau không được giao.
        let completion = BackgroundUploader.pendingCompletion
        BackgroundUploader.pendingCompletion = nil
        guard let completion else { return }
        SyncEngine.syncThenComplete(completion)
    }
}
