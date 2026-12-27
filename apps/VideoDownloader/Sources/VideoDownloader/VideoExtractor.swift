import Foundation

#if os(iOS) || os(macOS)
import WebKit
import Combine
import UIKit
#endif

/// Trích xuất URL video thật từ trang web (TikTok, YouTube, Twitter, Facebook...)
/// Dùng WKWebView ẩn, chèn script trích xuất, đợi kết quả qua message handler.
final class VideoExtractor: NSObject, ObservableObject {
    static let shared = VideoExtractor()

#if os(iOS) || os(macOS)
    @Published private(set) var isExtracting = false
    @Published private(set) var lastError: String?

    private var webView: WKWebView?
    private var currentContinuation: CheckedContinuation<ExtractionResult, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var isProcessing = false
    private var isWebViewReady = false
    
    // Header capture
    private var lastCapturedHeaders: [String: String] = [:]
    private var hasCapturedHeaders = false
    
    // Download-in-WebView session
    private var pendingDownloadContinuation: CheckedContinuation<URL?, Never>?
    private var downloadItem: DownloadItem?
    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDataTask?
    private var downloadData: Data?
    private var expectedContentLength: Int64 = 0
    private var isDownloadingVideo = false
    
    // State persistence for resume after app termination
    private let extractionStateKey = "VideoExtractor.extractionState"
    private var currentExtractionURL: URL?
    private var isExtractingPersisted = false
    private var isExtractingPersistedDownload = false
#endif

    private override init() {
        super.init()
        AppLog.info("VideoExtractor: init() called")
        
#if os(iOS) || os(macOS)
        // Check for persisted extraction state to resume
        if let persistedURL = checkPersistedExtractionState() {
            AppLog.info("VideoExtractor: Found persisted extraction state, will auto-resume on next extract call")
        }
        
        // Check for persisted download state
        if let persistedURL = checkPersistedDownloadState() {
            AppLog.info("VideoExtractor: Found persisted download state, will auto-resume on next download")
        }
#endif
        
        AppLog.info("VideoExtractor: init() completed")
    }
    
#if os(iOS) || os(macOS)
    private func ensureWebView() {
        if isWebViewReady { return }
        AppLog.info("VideoExtractor: ensureWebView() creating WKWebView on MainActor")
        // Must create WKWebView on MainActor
        DispatchQueue.main.sync {
            let config = WKWebViewConfiguration()
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            config.userContentController.add(self, name: "videoExtractor")
            config.userContentController.add(self, name: "videoDownloader")

            // Một script duy nhất (Media/extraction.js) cho cả 2 lượt: documentStart ở mọi frame
            // (hook fetch/XHR, player thường nằm trong iframe khác origin) và documentEnd ở frame chính
            // (gom ứng viên + theo dõi rồi gửi).
            let earlyScript = ExtractionScript.source(earlyPass: true)
            let mainScript = ExtractionScript.source(earlyPass: false)
            config.userContentController.addUserScript(WKUserScript(source: earlyScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            config.userContentController.addUserScript(WKUserScript(source: mainScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            AppLog.info("VideoExtractor: WKWebViewConfiguration created with extraction script")
            
            // 1×1 gần trong suốt thay vì isHidden: WebKit coi view ẩn / ngoài cửa sổ là không hiển thị
            // và hoãn tải trang (xem attachToWindow).
            self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
            AppLog.info("VideoExtractor: WKWebView created")
            self.webView?.alpha = 0.01
            self.webView?.isUserInteractionEnabled = false
            self.webView?.navigationDelegate = self
            self.isWebViewReady = true
            AppLog.info("VideoExtractor: ensureWebView() completed")
        }
    }
    
    /// Webview phải nằm trong cửa sổ thì WebKit mới tải trang bình thường; ngoài cửa sổ nó hoãn tải
    /// (AGENTS.md › WKWebView chưa gắn vào cửa sổ). Cửa sổ vẫn tồn tại khi app ở nền.
    @MainActor
    private func attachToWindow(_ webView: WKWebView) {
        guard webView.window == nil else { return }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else {
            AppLog.warning("VideoExtractor: không có cửa sổ để gắn webview")
            return
        }
        window.insertSubview(webView, at: 0)
        AppLog.info("VideoExtractor: đã gắn webview vào cửa sổ")
    }

    /// Lấy headers đã capture từ WebView
    func getLastRequestHeaders() async -> [String: String] {
        return lastCapturedHeaders
    }
    
    /// Lấy cookies từ WebView cho domain
    func getCookies(for url: URL) async -> [HTTPCookie] {
        guard let webView = webView else { return [] }
        let domain = url.host ?? ""
        return await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let filtered = cookies.filter { $0.domain.contains(domain) || domain.contains($0.domain) }
                continuation.resume(returning: filtered)
            }
        }
    }
    
    /// Setup request capture trước khi load page
    func setupRequestCapture() {
        lastCapturedHeaders = [:]
        hasCapturedHeaders = false
        frameCandidates = []
    }

    /// Ứng viên do frame con báo (iframe player khác origin).
    private var frameCandidates: [MediaCandidate] = []

    private func rememberFrameCandidate(_ urlString: String, fromElement: Bool) {
        guard let url = URL(string: urlString), !frameCandidates.contains(where: { $0.url == url }) else { return }
        frameCandidates.append(MediaCandidate(url: url, fromElement: fromElement))
    }
    
    /// Trích xuất video URL từ link
    /// - Parameter url: URL trang chứa video (TikTok, YouTube, Twitter, Facebook, Instagram...)
    /// - Returns: ExtractionResult chứa video URL, title, thumbnail
    func extract(from url: URL) async -> ExtractionResult {
        // Prevent concurrent extractions - simple flag check
        if isProcessing {
            AppLog.warning("VideoExtractor: Already extracting, returning failure")
            return .failure("Dang trich xuat video khac, vui long doi")
        }
        
        // Check for persisted extraction state (app was terminated during extraction)
        if let persistedState = loadPersistedExtractionState(),
           let persistedURL = persistedState["url"] as? String,
           persistedURL == url.absoluteString {
            AppLog.info("VideoExtractor: Found persisted extraction state for \(url.absoluteString), resuming...")
            currentExtractionURL = url
            isExtractingPersisted = true
        } else {
            isExtractingPersisted = false
        }
        
        isProcessing = true
        isExtracting = true
        lastError = nil
        currentExtractionURL = url
        
        // Save initial state
        saveExtractionState(url: url.absoluteString, stage: "started")
        
        AppLog.info("VideoExtractor: Bat dau extract tu \(url.absoluteString)")
        
        // Ensure webView is created (on MainActor)
        ensureWebView()
        
        // Setup request capture BEFORE loading page
        setupRequestCapture()
        
        return await withCheckedContinuation { continuation in
            AppLog.info("VideoExtractor: Setting up continuation")
            self.currentContinuation = continuation
            
            // Timeout 30s
            AppLog.info("VideoExtractor: Starting timeout task")
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !Task.isCancelled, let cont = self.currentContinuation {
                    self.currentContinuation = nil
                    self.isProcessing = false
                    self.isExtracting = false
                    self.isExtractingPersisted = false
                    self.clearPersistedExtractionState()
                    // appState 0 = active, 1 = inactive, 2 = background
                    let appState = await MainActor.run { UIApplication.shared.applicationState.rawValue }
                    AppLog.error("VideoExtractor: Timeout sau 30s, appState=\(appState)")
                    cont.resume(returning: .failure("Timeout: Khong trich xuat duoc video trong 30s"))
                }
            }
            
            // WKWebView.load must be called on main actor
            AppLog.info("VideoExtractor: About to load request on MainActor")
            Task { @MainActor in
                guard let webView = self.webView else {
                    AppLog.error("VideoExtractor: webView is nil!")
                    self.finish(with: .failure("WebView not initialized"))
                    return
                }
                self.attachToWindow(webView)
                let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                AppLog.info("VideoExtractor: Load request \(url.absoluteString), appState=\(UIApplication.shared.applicationState.rawValue)")
                webView.load(request)
                AppLog.info("VideoExtractor: webView.load() called")
            }
            
            // Save state after load started
            saveExtractionState(url: url.absoluteString, stage: "loading")
            AppLog.info("VideoExtractor: extract() setup completed")
        }
    }
    
    /// Download video in WebView session (uses WebView's cookies/headers/token)
    /// Returns local file URL
    func downloadVideoInWebView(item: DownloadItem) async -> URL? {
        AppLog.info("VideoExtractor: Starting WebView session download for \(item.videoURL?.absoluteString ?? "nil")")
        guard let videoURL = item.videoURL else { return nil }
        guard let webView = webView else { return nil }
        
        // Save download state for resume
        saveDownloadState(videoURL: videoURL.absoluteString)
        
        // Load video URL in WebView to trigger fetch/XHR with fresh token
        hasCapturedHeaders = false
        lastCapturedHeaders = [:]
        isDownloadingVideo = true
        
        return await withCheckedContinuation { continuation in
            self.pendingDownloadContinuation = continuation
            self.downloadItem = item
            self.downloadData = Data()
            self.expectedContentLength = 0
            
            Task { @MainActor in
                let request = URLRequest(url: videoURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
                webView.load(request)
                AppLog.info("VideoExtractor: Loading video URL in WebView to download in session")
            }
            
            // Timeout 120s for download
            Task {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                if let cont = self.pendingDownloadContinuation {
                    self.pendingDownloadContinuation = nil
                    self.isDownloadingVideo = false
                    AppLog.error("VideoExtractor: WebView download timeout")
                    cont.resume(returning: nil)
                }
            }
        }
    }
    
    /// Save download state for resume
    private func saveDownloadState(videoURL: String) {
        let state = [
            "videoURL": videoURL,
            "timestamp": Date().timeIntervalSince1970
        ] as [String: Any]
        UserDefaults.standard.set(state, forKey: "VideoExtractor.downloadState")
    }
    
    /// Check for persisted download state
    func checkPersistedDownloadState() -> URL? {
        guard let state = UserDefaults.standard.dictionary(forKey: "VideoExtractor.downloadState"),
              let videoURL = state["videoURL"] as? String,
              let timestamp = state["timestamp"] as? TimeInterval else {
            return nil
        }
        
        // Only resume if state is recent (within 5 minutes)
        let age = Date().timeIntervalSince1970 - timestamp
        if age > 300 {
            clearDownloadState()
            return nil
        }
        
        AppLog.info("VideoExtractor: Found persisted download state - URL: \(videoURL), age: \(Int(age))s")
        return URL(string: videoURL)
    }
    
    private func clearDownloadState() {
        UserDefaults.standard.removeObject(forKey: "VideoExtractor.downloadState")
    }
    
    private func resetDownloadState() {
        isDownloadingVideo = false
        pendingDownloadContinuation = nil
        downloadItem = nil
        downloadData = nil
        expectedContentLength = 0
    }
    
    /// Save extraction state for resume after app termination
    private func saveExtractionState(url: String, stage: String) {
        let state = [
            "url": url,
            "stage": stage,
            "timestamp": Date().timeIntervalSince1970
        ] as [String: Any]
        UserDefaults.standard.set(state, forKey: extractionStateKey)
    }
    
    /// Load persisted extraction state
    private func loadPersistedExtractionState() -> [String: Any]? {
        guard let state = UserDefaults.standard.dictionary(forKey: extractionStateKey),
              let url = state["url"] as? String,
              let stage = state["stage"] as? String,
              let timestamp = state["timestamp"] as? TimeInterval else {
            return nil
        }
        
        // Only resume if state is recent (within 5 minutes)
        let age = Date().timeIntervalSince1970 - timestamp
        if age > 300 {
            AppLog.info("VideoExtractor: Persisted extraction state expired (age: \(Int(age))s)")
            clearPersistedExtractionState()
            return nil
        }
        
        AppLog.info("VideoExtractor: Found persisted state - URL: \(url), stage: \(stage), age: \(Int(age))s")
        return state
    }
    
    /// Check for persisted extraction state
    private func checkPersistedExtractionState() -> URL? {
        guard let state = UserDefaults.standard.dictionary(forKey: extractionStateKey),
              let url = state["url"] as? String,
              let timestamp = state["timestamp"] as? TimeInterval else {
            return nil
        }
        
        // Only resume if state is recent (within 5 minutes)
        let age = Date().timeIntervalSince1970 - timestamp
        if age > 300 {
            AppLog.info("VideoExtractor: Persisted extraction state expired (age: \(Int(age))s)")
            clearPersistedExtractionState()
            return nil
        }
        
        AppLog.info("VideoExtractor: Found persisted extraction state - URL: \(url), age: \(Int(age))s")
        return URL(string: url)
    }
    
    /// Clear persisted extraction state
    private func clearPersistedExtractionState() {
        UserDefaults.standard.removeObject(forKey: extractionStateKey)
    }
    
    private func finish(with result: ExtractionResult) {
        timeoutTask?.cancel()
        timeoutTask = nil
        AppLog.info("VideoExtractor: Ket qua \(result.isSuccess ? "thanh cong" : "that bai") - \(result.videoURL.absoluteString)")
        // Clear persisted state on completion (success or failure)
        clearPersistedExtractionState()
        isExtractingPersisted = false
        if let cont = currentContinuation {
            currentContinuation = nil
            isProcessing = false
            isExtracting = false
            cont.resume(returning: result)
        }
    }

    /// Script trích xuất dùng chung với harness Linux: Media/extraction.js.
    /// earlyPass: inject lúc documentStart (mọi frame, chỉ hook request);
    /// false: inject lúc documentEnd ở frame chính (gom ứng viên, theo dõi, gửi kết quả).
    private func extractionScript(earlyPass: Bool) -> String {
        ExtractionScript.source(earlyPass: earlyPass)
    }
#endif
}

#if os(iOS) || os(macOS)
// MARK: - WKScriptMessageHandler
extension VideoExtractor: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "videoExtractor",
              let body = message.body as? [String: Any] else { 
            AppLog.warning("VideoExtractor: Received unexpected message: \(message.body)")
            return 
        }

        // Headers/cookies của request media bắt được (gửi kèm kết quả hoặc message riêng)
        if let capturedHeaders = body["capturedHeaders"] as? [String: String] {
            lastCapturedHeaders = capturedHeaders
            hasCapturedHeaders = true
            AppLog.info("VideoExtractor: captured headers for \(body["headerURL"] ?? "?"): \(capturedHeaders)")
        }

        // Frame con (iframe player khác origin) báo ứng viên: giữ lại để frame chính chọn.
        // Script của frame chính không đọc được state của frame con.
        if let candidate = body["candidate"] as? String {
            AppLog.info("VideoExtractor: frame con báo ứng viên \(candidate)")
            rememberFrameCandidate(candidate, fromElement: body["fromElement"] as? Bool ?? false)
            return
        }

        // Skip debug messages (they have "debug" key but not "videoURL"/"error" at top level)
        if body["debug"] != nil && body["videoURL"] == nil && body["error"] == nil {
            AppLog.info("VideoExtractor: Debug message: \(body["debug"] ?? "")")
            return
        }

        AppLog.info("VideoExtractor: Received result message: \(body)")

        if let error = body["error"] as? String {
            // Frame chính không thấy video nhưng frame con đã báo ứng viên → dùng cái tốt nhất
            if !error.hasPrefix("CLOUDFLARE_CHALLENGE"), let best = MediaCandidate.best(from: frameCandidates) {
                AppLog.info("VideoExtractor: dùng ứng viên từ frame con \(best.url.absoluteString)")
                finish(with: ExtractionResult(videoURL: best.url, hlsURL: best.kind == .hls ? best.url : nil,
                                              title: "", thumbnailURL: nil, duration: nil))
                return
            }
            AppLog.error("VideoExtractor: Extraction error: \(error)")
            finish(with: .failure(error))
            return
        }

        guard let videoURLString = body["videoURL"] as? String,
              let videoURL = URL(string: videoURLString) else {
            AppLog.error("VideoExtractor: No videoURL in result: \(body)")
            finish(with: .failure("Khong tim thay video URL trong ket qua"))
            return
        }

        let title = body["title"] as? String ?? ""
        let thumbnail = (body["thumbnail"] as? String).flatMap(URL.init)
        var duration = body["duration"] as? TimeInterval
        // Handle NaN from TikTok
        if let d = duration, d.isNaN {
            duration = nil
        }
        
        let hlsURL = MediaCandidate.kind(of: videoURL) == .hls ? videoURL : nil
        finish(with: ExtractionResult(videoURL: videoURL, hlsURL: hlsURL, title: title, thumbnailURL: thumbnail, duration: duration))
    }
}

// MARK: - WKNavigationDelegate
extension VideoExtractor: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let urlString = navigationAction.request.url?.absoluteString ?? ""
        let isVideoNav = isVideoNavigation(urlString)
        AppLog.info("VideoExtractor: decidePolicyFor: \(urlString), isDownloadingVideo: \(isDownloadingVideo), isVideoNav: \(isVideoNav)")

        // Trang chia sẻ (Douyin/TikTok…) tự chuyển hướng sang URL scheme riêng (vd snssdk1128://)
        // để mở app → WKWebView lỗi -1002 "URL không được hỗ trợ" và bỏ luôn trang gốc.
        // Chặn: giữ webview ở trang HTML, nơi script đọc được _ROUTER_DATA (URL video).
        if let scheme = navigationAction.request.url?.scheme?.lowercased(), !scheme.isEmpty,
           scheme != "http", scheme != "https", scheme != "about" {
            AppLog.info("VideoExtractor: chặn URL scheme \(scheme) — giữ trang gốc")
            decisionHandler(.cancel)
            return
        }
        
        // Capture headers when navigating to video files
        let request = navigationAction.request
        if let url = request.url,
           let ext = url.pathExtension.lowercased().isEmpty ? nil : url.pathExtension.lowercased(),
           ["mp4", "m3u8", "webm", "mpd", "mkv", "mov"].contains(ext) || url.absoluteString.contains("get_file") || url.absoluteString.contains("mime_type=video") {
            
            var headers: [String: String] = [:]
            if let allHTTPHeaderFields = request.allHTTPHeaderFields {
                headers = allHTTPHeaderFields
            }
            
            // Add missing critical headers from navigationAction
            headers["Referer"] = webView.url?.absoluteString ?? ""
            headers["Origin"] = "\(webView.url?.scheme ?? "https")://\(webView.url?.host ?? "")"
            
            // Add Sec-Fetch headers
            headers["Sec-Fetch-Dest"] = "video"
            headers["Sec-Fetch-Mode"] = "no-cors"
            headers["Sec-Fetch-Site"] = "same-origin"
            headers["Sec-Fetch-User"] = "?1"
            headers["Upgrade-Insecure-Requests"] = "1"
            headers["Accept"] = "video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,audio/*;q=0.6,*/*;q=0.5"
            headers["Accept-Language"] = "vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7"
            headers["Accept-Encoding"] = "identity;q=1, *;q=0"
            headers["Range"] = "bytes=0-"
            
            if !hasCapturedHeaders {
                hasCapturedHeaders = true
                lastCapturedHeaders = headers
                AppLog.info("VideoExtractor: Captured request headers: \(headers)")
            }
            
            // If we're downloading video in WebView session, cancel navigation and use captured headers for background download
            if isDownloadingVideo {
                AppLog.info("VideoExtractor: Canceling video navigation, using captured headers for background download")
                isDownloadingVideo = false
                if let cont = pendingDownloadContinuation {
                    pendingDownloadContinuation = nil
                    // Trả nil: caller (DownloadManager) chuyển sang background download dùng headers vừa capture
                    cont.resume(returning: nil)
                }
                decisionHandler(.cancel)
                return
            }
        }
        
        // Also cancel if navigating to video URL while downloading (in case isDownloadingVideo was reset)
        if isDownloadingVideo && isVideoNavigation(urlString) {
            AppLog.info("VideoExtractor: Canceling navigation to video URL (fallback check)")
            // Resume continuation here too - capture headers if not yet captured
            if !hasCapturedHeaders, let url = request.url {
                var headers: [String: String] = [:]
                if let allHTTPHeaderFields = request.allHTTPHeaderFields {
                    headers = allHTTPHeaderFields
                }
                headers["Referer"] = webView.url?.absoluteString ?? ""
                headers["Origin"] = "\(webView.url?.scheme ?? "https")://\(webView.url?.host ?? "")"
                headers["Sec-Fetch-Dest"] = "video"
                headers["Sec-Fetch-Mode"] = "no-cors"
                headers["Sec-Fetch-Site"] = "same-origin"
                headers["Sec-Fetch-User"] = "?1"
                headers["Upgrade-Insecure-Requests"] = "1"
                headers["Accept"] = "video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,audio/*;q=0.6,*/*;q=0.5"
                headers["Accept-Language"] = "vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7"
                headers["Accept-Encoding"] = "identity;q=1, *;q=0"
                headers["Range"] = "bytes=0-"
                hasCapturedHeaders = true
                lastCapturedHeaders = headers
                AppLog.info("VideoExtractor: Captured request headers (fallback): \(headers)")
            }
            if let cont = pendingDownloadContinuation {
                pendingDownloadContinuation = nil
                isDownloadingVideo = false
                AppLog.info("VideoExtractor: Resumed continuation from fallback")
                cont.resume(returning: nil)
            }
            decisionHandler(.cancel)
            return
        }
        
        decisionHandler(.allow)
    }
    
    private func isVideoNavigation(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        // Chỉ detect file video THỰC (có extension hoặc pattern API video TUYỆT ĐỐI),
        // KHÔNG detect trang web có "/video/" trong path (vd TikTok: .../video/12345 là TRANG HTML).
        // File video thực: .mp4, .m3u8, .webm, .mpd, .mkv, .mov, get_file, mime_type=video_mp4, video/hls
        return lower.contains(".mp4") || lower.contains(".m3u8") || lower.contains(".webm") || 
               lower.contains(".mpd") || lower.contains(".mkv") || lower.contains(".mov") ||
               lower.contains("get_file") ||
               lower.contains("mime_type=video_mp4") || lower.contains("mime_type=video_hls") ||
               lower.contains("video/hls") || lower.contains("video/dash")
        // LOẠI BỎ fallback "contains video nhưng không phải /video/" - quá rộng, bắt nhầm trang TikTok
    }
    
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let urlString = webView.url?.absoluteString ?? "unknown"
        let isVideoNav = isVideoNavigation(urlString)
        AppLog.info("VideoExtractor: WebView didFinish navigation for \(urlString), isDownloadingVideo: \(isDownloadingVideo), isVideoNav: \(isVideoNav)")
        
        // If we're in video download mode (either flag or URL pattern), don't inject extraction script
        if isDownloadingVideo || isVideoNav {
            AppLog.info("VideoExtractor: Video download page loaded, not injecting extraction script")
            // Navigation was cancelled in decidePolicyFor, headers captured
            // The background download will use these headers
            AppLog.info("VideoExtractor: Video download navigation completed/cancelled, headers captured for background download")
            resetDownloadState()
            return
        }
        
        // Chen script trich xuat sau khi trang load xong
        injectExtractionScript()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        AppLog.error("VideoExtractor: WebView didFail navigation: \(error)")
        finish(with: .failure("Loi tai trang: \(error.localizedDescription)"))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        AppLog.error("VideoExtractor: WebView didFailProvisionalNavigation: \(error)")
        finish(with: .failure("Loi tai trang: \(error.localizedDescription)"))
    }

    private func injectExtractionScript() {
        guard let webView = self.webView else {
            AppLog.error("VideoExtractor: injectExtractionScript - webView is nil")
            finish(with: .failure("WebView not available"))
            return
        }
        AppLog.info("VideoExtractor: Injecting extraction script")
        let script = extractionScript(earlyPass: false)
        webView.evaluateJavaScript(script) { result, error in
            if let error = error {
                AppLog.error("VideoExtractor: evaluateJavaScript failed: \(error)")
                self.finish(with: .failure("Loi chay script trich xuat: \(error.localizedDescription)"))
            } else {
                AppLog.info("VideoExtractor: Script injected, result: \(String(describing: result))")
            }
        }
    }
}
#endif

/// Kết quả trích xuất
struct ExtractionResult {
    let videoURL: URL
    let hlsURL: URL?
    let title: String
    let thumbnailURL: URL?
    let duration: TimeInterval?

    static func failure(_ error: String) -> ExtractionResult {
        ExtractionResult(videoURL: URL(string: "about:blank")!, hlsURL: nil, title: error, thumbnailURL: nil, duration: nil)
    }

    var isSuccess: Bool {
        videoURL.scheme != nil && videoURL.host != nil && videoURL.absoluteString != "about:blank"
    }
    
    /// URL ưu tiên: HLS cho adaptive quality, fallback MP4
    var preferredURL: URL {
        hlsURL ?? videoURL
    }
}

