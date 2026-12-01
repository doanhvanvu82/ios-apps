import Foundation

/// Nơi giữ part đã tải xong chờ ghép (ổn định qua các lần mở app).
enum DownloadStaging {
    static var dir: URL { AppPaths.support.appendingPathComponent("MyDrive.dl", isDirectory: true) }

    /// FNV-1a 64 bit: ổn định giữa các lần chạy (String.hashValue thì không).
    private static func fnv(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    static func url(path: String, partIndex: Int) -> URL {
        dir.appendingPathComponent("\(fnv(path))-\(partIndex)")
    }
}

/// Tải part nền THẬT qua URLSession background: daemon nsurlsessiond tải hộ,
/// app đóng/suspend vẫn chạy tiếp, xong iOS đánh thức app. Trước đây việc tải
/// về chạy trong tiến trình app nên app thoát là dừng (log 27/11: mỗi lần mở
/// chỉ tải thêm vài chục file).
///
/// Part xong được dời vào DownloadStaging; SyncEngine ghép thành file khi đủ part.
/// Lưu ý: nếu người dùng vuốt đóng hẳn app, iOS có thể huỷ transfer nền — khi
/// đó job biến mất và lần sync sau tự giao lại.
final class BackgroundDownloader: NSObject {
    static let shared = BackgroundDownloader()

    struct Job: Codable {
        var email: String
        var path: String
        var partIndex: Int
        var partSize: Int64
        var driveFileId: String
        var taskID: Int
    }

    private static let prefix = "vn.vudv.mydrive.download."

    private var sessions: [String: URLSession] = [:]
    private var jobs: [String: Job] = [:]        // key = "path|partIndex"
    private let jobsFile: URL
    private let queue = DispatchQueue(label: "vn.vudv.mydrive.bgdownload")
    private var pendingCompletions: [String: () -> Void] = [:]
    private var persistScheduled = false

    private override init() {
        jobsFile = AppPaths.meta.appendingPathComponent("bg-downloads.json")
        super.init()
        if let data = try? Data(contentsOf: jobsFile),
           let list = try? JSONDecoder().decode([Job].self, from: data) {
            for j in list { jobs["\(j.path)|\(j.partIndex)"] = j }
        }
    }

    // MARK: - Session theo account

    /// Gọi trong queue.
    private func sessionLocked(for email: String) -> URLSession {
        if let s = sessions[email] { return s }
        let cfg = URLSessionConfiguration.background(withIdentifier: Self.prefix + email)
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForResource = 24 * 3600
        // Chỉ chạy trên Wi-Fi, không tốn 4G; giảm kết nối/host để không nghẽn
        // YouTube/TikTok khi đang tải nền.
        cfg.allowsCellularAccess = false
        cfg.allowsExpensiveNetworkAccess = false
        cfg.allowsConstrainedNetworkAccess = false
        cfg.httpMaximumConnectionsPerHost = 2
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        sessions[email] = s
        // Job đã lưu mà iOS không còn task tương ứng (bị huỷ do force-quit...) → bỏ,
        // vòng sync sau sẽ giao lại.
        s.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let live = Set(tasks.map(\.taskIdentifier))
            self.queue.async {
                let dead = self.jobs.filter { $0.value.email == email && !live.contains($0.value.taskID) }
                for (k, _) in dead { self.jobs.removeValue(forKey: k) }
                if !dead.isEmpty {
                    AppLog.log("bgdl", "🧹 Bỏ \(dead.count) job tải nền không còn task (\(email))")
                    self.persistLocked()
                }
            }
        }
        return s
    }

    // MARK: - Giao việc

    var count: Int { queue.sync { jobs.count } }

    func hasActiveJob(path: String, partIndex: Int) -> Bool {
        queue.sync { jobs["\(path)|\(partIndex)"] != nil }
    }

    /// Giao 1 part cho daemon. Trả true nếu đã có/ đã giao job.
    @discardableResult
    func start(email: String, path: String, partIndex: Int, partSize: Int64, driveFileId: String) async -> Bool {
        if hasActiveJob(path: path, partIndex: partIndex) { return true }
        guard let client = AccountStore.shared.client(for: email) else { return false }
        let token: String
        do { token = try await client.currentAccessToken() } catch {
            AppLog.log("bgdl", "⚠️ Không lấy được token \(email): \(error.localizedDescription)")
            return false
        }
        var comps = URLComponents(string: "\(DriveClient.apiBase)/files/\(driveFileId)")!
        comps.queryItems = [URLQueryItem(name: "alt", value: "media")]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return queue.sync {
            let key = "\(path)|\(partIndex)"
            if jobs[key] != nil { return true }
            let task = sessionLocked(for: email).downloadTask(with: req)
            jobs[key] = Job(email: email, path: path, partIndex: partIndex, partSize: partSize,
                            driveFileId: driveFileId, taskID: task.taskIdentifier)
            persistLocked()
            task.resume()
            return true
        }
    }

    /// Gom ghi tối đa 1 lần/giây: giao/hoàn tất hàng nghìn job mà ghi lại cả file
    /// mỗi lần là O(n²). Trước lúc app có thể bị treo (giao lô xong, ra nền) gọi `flush()`.
    private func persistLocked() {
        guard !persistScheduled else { return }
        persistScheduled = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.writeJobsLocked()
        }
    }

    private func writeJobsLocked() {
        persistScheduled = false
        if let data = try? JSONEncoder().encode(Array(jobs.values)) {
            try? data.write(to: jobsFile, options: .atomic)
        }
    }

    /// Ghi job xuống đĩa ngay. Job không nằm trong file mà iOS vẫn tải xong (app bị
    /// đóng trước khi ghi) thì file tải về bị bỏ và vòng sau tải lại.
    func flush() {
        queue.sync { writeJobsLocked() }
    }

    private func jobKey(email: String, taskID: Int) -> String? {
        jobs.first { $0.value.email == email && $0.value.taskID == taskID }?.key
    }

    private func email(of session: URLSession) -> String? {
        guard let id = session.configuration.identifier, id.hasPrefix(Self.prefix) else { return nil }
        return String(id.dropFirst(Self.prefix.count))
    }

    // MARK: - Đánh thức nền

    /// AppDelegate gọi khi iOS đánh thức app vì session tải nền có sự kiện.
    /// Trả false nếu identifier không phải của downloader.
    func handleEvents(identifier: String, completion: @escaping () -> Void) -> Bool {
        guard identifier.hasPrefix(Self.prefix) else { return false }
        let email = String(identifier.dropFirst(Self.prefix.count))
        queue.sync {
            pendingCompletions[identifier] = completion
            _ = sessionLocked(for: email)
        }
        return true
    }
}

extension BackgroundDownloader: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let email = email(of: session) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        queue.sync {
            guard let key = jobKey(email: email, taskID: downloadTask.taskIdentifier),
                  let job = jobs.removeValue(forKey: key) else { return }
            persistLocked()
            guard status == 200 else {
                let hint = status == 401 ? " (token hết hạn khi tới lượt — vòng sync sau giao lại)" : ""
                AppLog.log("bgdl", "❌ HTTP \(status): \(job.path) part \(job.partIndex)\(hint)")
                return
            }
            // `location` chỉ sống trong callback → dời ngay vào staging.
            let fm = FileManager.default
            let dest = DownloadStaging.url(path: job.path, partIndex: job.partIndex)
            do {
                try fm.createDirectory(at: DownloadStaging.dir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: location, to: dest)
                AppLog.log("bgdl", "✅ Tải xong: \(job.path) part \(job.partIndex)")
            } catch {
                AppLog.log("bgdl", "❌ Không dời được \(job.path): \(error.localizedDescription)")
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let email = email(of: session) else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        queue.sync {
            guard let key = jobKey(email: email, taskID: task.taskIdentifier),
                  let job = jobs.removeValue(forKey: key) else { return }
            persistLocked()
            AppLog.log("bgdl", "❌ Tải lỗi: \(job.path) part \(job.partIndex) — \(error.localizedDescription)")
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let id = session.configuration.identifier ?? ""
        // iOS đánh thức app: ghép file vừa tải xong + giao lại job lỗi (401…) TRƯỚC
        // khi báo "xong". Báo sớm thì iOS đóng băng app ngay, không kịp ghép.
        let completion = queue.sync { pendingCompletions.removeValue(forKey: id) }
        guard let completion else { return }
        SyncEngine.syncThenComplete(completion)
    }
}
