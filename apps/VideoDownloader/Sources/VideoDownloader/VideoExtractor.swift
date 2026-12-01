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
            
            // Inject fetch/XHR intercept script at document start (before page loads)
            let interceptScript = """
            (function() {
                console.log('[INTERCEPT] Script loaded at document start');
                var originalFetch = window.fetch;
                window.fetch = function(url, options) {
                    var urlStr = typeof url === 'string' ? url : (url && url.url);
                    if (urlStr && (urlStr.includes('.mp4') || urlStr.includes('.m3u8') || urlStr.includes('.mpd') || urlStr.includes('get_file') || urlStr.includes('.webm'))) {
                        console.log('[INTERCEPT] fetch intercepted for:', urlStr);
                        var headers = {};
                        if (options && options.headers) {
                            if (options.headers instanceof Headers) {
                                options.headers.forEach(function(value, key) {
                                    headers[key] = value;
                                });
                            } else if (Array.isArray(options.headers)) {
                                options.headers.forEach(function(h) { headers[h[0]] = h[1]; });
                            } else {
                                Object.assign(headers, options.headers);
                            }
                        }
                        headers['Referer'] = document.referrer || window.location.href;
                        headers['Origin'] = window.location.origin;
                        headers['Sec-Fetch-Dest'] = 'video';
                        headers['Sec-Fetch-Mode'] = 'no-cors';
                        headers['Sec-Fetch-Site'] = 'same-origin';
                        headers['Sec-Fetch-User'] = '?1';
                        headers['Upgrade-Insecure-Requests'] = '1';
                        headers['Accept'] = 'video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,audio/*;q=0.6,*/*;q=0.5';
                        headers['Accept-Language'] = 'vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7';
                        headers['Accept-Encoding'] = 'identity;q=1, *;q=0';
                        headers['Range'] = 'bytes=0-';
                        
                        if (!window.__videoHeadersCaptured) {
                            window.__videoHeadersCaptured = true;
                            window.__capturedHeaders = headers;
                            window.__capturedVideoUrl = urlStr;
                            console.log('[INTERCEPT] Captured headers:', headers);
                        }
                    }
                    return originalFetch.apply(this, arguments);
                };
                
                var originalXHROpen = XMLHttpRequest.prototype.open;
                XMLHttpRequest.prototype.open = function(method, url) {
                    if (url && (url.includes('.mp4') || url.includes('.m3u8') || url.includes('.mpd') || url.includes('get_file') || url.includes('.webm'))) {
                        console.log('[INTERCEPT] XHR open for:', url);
                        this._videoUrl = url;
                        this._videoMethod = method;
                    }
                    return originalXHROpen.apply(this, arguments);
                };
                
                var originalXHRSetRequestHeader = XMLHttpRequest.prototype.setRequestHeader;
                XMLHttpRequest.prototype.setRequestHeader = function(header, value) {
                    if (this._videoUrl) {
                        if (!this._capturedHeaders) this._capturedHeaders = {};
                        this._capturedHeaders[header] = value;
                    }
                    return originalXHRSetRequestHeader.apply(this, arguments);
                };
                
                var originalXHRSend = XMLHttpRequest.prototype.send;
                XMLHttpRequest.prototype.send = function() {
                    if (this._videoUrl && this._capturedHeaders) {
                        console.log('[INTERCEPT] XHR send for:', this._videoUrl);
                        var headers = this._capturedHeaders;
                        headers['Referer'] = document.referrer || window.location.href;
                        headers['Origin'] = window.location.origin;
                        headers['Sec-Fetch-Dest'] = 'video';
                        headers['Sec-Fetch-Mode'] = 'no-cors';
                        headers['Sec-Fetch-Site'] = 'same-origin';
                        headers['Sec-Fetch-User'] = '?1';
                        headers['Upgrade-Insecure-Requests'] = '1';
                        headers['Accept'] = headers['Accept'] || 'video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,audio/*;q=0.6,*/*;q=0.5';
                        headers['Accept-Language'] = headers['Accept-Language'] || 'vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7';
                        headers['Accept-Encoding'] = headers['Accept-Encoding'] || 'identity;q=1, *;q=0';
                        headers['Range'] = headers['Range'] || 'bytes=0-';
                        
                        if (!window.__videoHeadersCaptured) {
                            window.__videoHeadersCaptured = true;
                            window.__capturedHeaders = headers;
                            window.__capturedVideoUrl = this._videoUrl;
                            console.log('[INTERCEPT] Captured XHR headers:', headers);
                        }
                    }
                    return originalXHRSend.apply(this, arguments);
                };
            })();
            """
            
            let userScript = WKUserScript(source: interceptScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            config.userContentController.addUserScript(userScript)
            config.userContentController.addUserScript(WKUserScript(source: extractionScript(earlyPass: true), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            AppLog.info("VideoExtractor: WKWebViewConfiguration created with intercept script")
            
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

    /// JavaScript trích xuất video cho các trang phổ biến
    /// earlyPass: chạy lúc DOMContentLoaded (trang nhiều quảng cáo có thể mất >30s mới didFinish);
    /// lượt này chỉ báo khi tìm thấy video, lỗi để lượt sau didFinish quyết định.
    private func extractionScript(earlyPass: Bool) -> String {
        """
        (function() {
            var earlyPass = \(earlyPass);
            // Gui ket qua ve app qua message handler
            function sendResult(data) {
                try {
                    window.webkit.messageHandlers.videoExtractor.postMessage(data);
                } catch (e) {
                    console.error('sendResult error:', e);
                }
            }

            // Debug log
            function debugLog(msg) {
                sendResult({ debug: msg });
            }

            // Da gui ket qua chua (tranh gui trung)
            var hasSentResult = false;
            function sendOnce(data) {
                if (earlyPass && data.error) {
                    debugLog('Early pass bo qua loi: ' + data.error);
                    return;
                }
                if (!hasSentResult) {
                    hasSentResult = true;
                    debugLog('sendOnce: ' + JSON.stringify(data));
                    sendResult(data);
                }
            }

            debugLog('Extractor script started, hostname: ' + window.location.hostname);

            // Thu cac extractor theo domain
            var hostname = window.location.hostname.replace('www.', '');

            // TikTok
            if (hostname.includes('tiktok.com')) {
                debugLog('Running TikTok extractor');
                extractTikTok();
            }
            // YouTube
            else if (hostname.includes('youtube.com') || hostname.includes('youtu.be')) {
                extractYouTube();
            }
            // Twitter / X
            else if (hostname.includes('twitter.com') || hostname.includes('x.com')) {
                extractTwitter();
            }
            // Facebook
            else if (hostname.includes('facebook.com') || hostname.includes('fb.watch')) {
                extractFacebook();
            }
            // Instagram
            else if (hostname.includes('instagram.com')) {
                extractInstagram();
            }
            // Generic: tim <video> tag
            else {
                extractGeneric();
            }

            // --- TikTok (cai tien: doi video element, tim __NEXT_DATA__, mutation observer) ---
            function extractTikTok() {
                debugLog('extractTikTok called');

                // 1. Thu ngay: tim <video> da co
                var video = document.querySelector('video');
                debugLog('Initial video element: ' + (video ? 'found, src=' + video.src : 'not found'));
                // TikTok video URL format: https://v16-webapp-prime.tiktok.com/video/tos/.../?mime_type=video_mp4&...
                var isVideoUrl = video && video.src && (
                    video.src.includes('.mp4') || 
                    video.src.includes('.m3u8') || 
                    video.src.includes('.mpd') || 
                    video.src.includes('.webm') ||
                    video.src.includes('blob:') ||
                    video.src.includes('mime_type=video_mp4') ||
                    video.src.includes('mime_type=video_hls') ||
                    video.src.includes('video/') && (video.src.includes('tiktok.com') || video.src.includes('facebook.com') || video.src.includes('instagram.com') || video.src.includes('twitter.com') || video.src.includes('x.com'))
                );
                if (isVideoUrl) {
                    debugLog('Found video URL: ' + video.src);
                    sendOnce({
                        videoURL: video.src,
                        title: document.title,
                        thumbnail: video.poster || '',
                        duration: video.duration
                    });
                    return;
                }

                // 2. Thu tim trong __NEXT_DATA__ (Next.js data)
                var nextDataScript = document.querySelector('#__NEXT_DATA__');
                debugLog('__NEXT_DATA__ script: ' + (nextDataScript ? 'found' : 'not found'));
                if (nextDataScript) {
                    try {
                        var data = JSON.parse(nextDataScript.textContent);
                        debugLog('Parsed __NEXT_DATA__, keys: ' + Object.keys(data).join(', '));
                        var videoUrl = findVideoInObject(data);
                        if (videoUrl) {
                            debugLog('Found video in __NEXT_DATA__: ' + videoUrl);
                            sendOnce({
                                videoURL: videoUrl,
                                title: document.title,
                                thumbnail: '',
                                duration: null
                            });
                            return;
                        } else {
                            debugLog('No video URL found in __NEXT_DATA__');
                        }
                    } catch (e) {
                        debugLog('Error parsing __NEXT_DATA__: ' + e);
                    }
                }

                // 3. Tim trong tat ca script[type="application/json"]
                var jsonScripts = document.querySelectorAll('script[type="application/json"]');
                debugLog('Found ' + jsonScripts.length + ' application/json scripts');
                for (var i = 0; i < jsonScripts.length; i++) {
                    var s = jsonScripts[i];
                    try {
                        var data = JSON.parse(s.textContent);
                        var videoUrl = findVideoInObject(data);
                        if (videoUrl) {
                            debugLog('Found video in json script #' + i + ': ' + videoUrl);
                            sendOnce({
                                videoURL: videoUrl,
                                title: document.title,
                                thumbnail: '',
                                duration: null
                            });
                            return;
                        }
                    } catch (e) {
                        debugLog('Error parsing json script #' + i + ': ' + e);
                    }
                }

                // 4. Tim trong window.__INITIAL_STATE__ hoac cac global khac
                if (window.__INITIAL_STATE__) {
                    debugLog('Found window.__INITIAL_STATE__');
                    var videoUrl = findVideoInObject(window.__INITIAL_STATE__);
                    if (videoUrl) {
                        debugLog('Found video in __INITIAL_STATE__: ' + videoUrl);
                        sendOnce({
                            videoURL: videoUrl,
                            title: document.title,
                            thumbnail: '',
                            duration: null
                        });
                        return;
                    }
                }

                // 5. MutationObserver: doi <video> xuat hien (TikTok render sau)
                debugLog('Starting MutationObserver for video element');
                var observer = new MutationObserver(function(mutations) {
                    var video = document.querySelector('video');
                    var isVideoUrl = video && video.src && (
                        video.src.includes('.mp4') || 
                        video.src.includes('.m3u8') || 
                        video.src.includes('.mpd') || 
                        video.src.includes('.webm') ||
                        video.src.includes('blob:') ||
                        video.src.includes('mime_type=video_mp4') ||
                        video.src.includes('mime_type=video_hls') ||
                        video.src.includes('video/') && (video.src.includes('tiktok.com') || video.src.includes('facebook.com') || video.src.includes('instagram.com') || video.src.includes('twitter.com') || video.src.includes('x.com'))
                    );
                    if (isVideoUrl) {
                        debugLog('MutationObserver found video: ' + video.src);
                        observer.disconnect();
                        sendOnce({
                            videoURL: video.src,
                            title: document.title,
                            thumbnail: video.poster || '',
                            duration: video.duration
                        });
                    }
                });
                observer.observe(document.documentElement, { childList: true, subtree: true });

                // Timeout 15s neu khong thay video
                setTimeout(function() {
                    debugLog('MutationObserver timeout');
                    observer.disconnect();
                    if (!hasSentResult) {
                        sendOnce({ error: 'Khong tim thay video TikTok sau 15s' });
                    }
                }, 15000);
            }

            // --- YouTube ---
            function extractYouTube() {
                sendOnce({
                    error: 'YouTube khong ho tro tai truc tiep. Dung yt-dlp hoac app khac.'
                });
            }

            // --- Twitter / X ---
            function extractTwitter() {
                var videos = document.querySelectorAll('video');
                for (var v of videos) {
                    if (v.src && v.src.includes('.mp4')) {
                        sendOnce({
                            videoURL: v.src,
                            title: document.title,
                            thumbnail: v.poster || '',
                            duration: v.duration
                        });
                        return;
                    }
                }

                var player = document.querySelector('[data-testid="videoPlayer"] video');
                if (player && player.src) {
                    sendOnce({
                        videoURL: player.src,
                        title: document.title,
                        thumbnail: player.poster || '',
                        duration: player.duration
                    });
                    return;
                }

                sendOnce({ error: 'Khong tim thay video Twitter/X' });
            }

            // --- Facebook ---
            function extractFacebook() {
                var video = document.querySelector('video');
                if (video && video.src) {
                    sendOnce({
                        videoURL: video.src,
                        title: document.title,
                        thumbnail: video.poster || '',
                        duration: video.duration
                    });
                    return;
                }

                sendOnce({ error: 'Khong tim thay video Facebook' });
            }

            // --- Instagram ---
            function extractInstagram() {
                var video = document.querySelector('video');
                if (video && video.src) {
                    sendOnce({
                        videoURL: video.src,
                        title: document.title,
                        thumbnail: video.poster || '',
                        duration: video.duration
                    });
                    return;
                }

                sendOnce({ error: 'Khong tim thay video Instagram' });
            }

            // --- Generic ---
            function extractGeneric() {
                debugLog('Running generic extractor');

                // Cloudflare trả trang challenge thay cho player. Báo riêng để app
                // mở WebView có giao diện cho người dùng xác minh một lần.
                var pageText = (document.documentElement && document.documentElement.innerHTML || '').toLowerCase();
                var pageTitle = (document.title || '').toLowerCase();
                if (pageText.includes('cdn-cgi/challenge-platform') ||
                    pageText.includes('cf-chl-') ||
                    pageTitle.includes('just a moment') ||
                    pageTitle.includes('attention required')) {
                    sendOnce({ error: 'CLOUDFLARE_CHALLENGE: Trang web yêu cầu xác minh trình duyệt' });
                    return;
                }

                // 1. Tim <video> voi src hoac <source> ben trong
                var videos = document.querySelectorAll('video');
                for (var v of videos) {
                    // Check video.src
                    var isVideoUrl = v.src && (
                        v.src.includes('.mp4') || 
                        v.src.includes('.m3u8') || 
                        v.src.includes('.mpd') || 
                        v.src.includes('.webm') ||
                        v.src.includes('blob:') ||
                        v.src.includes('mime_type=video_mp4') ||
                        v.src.includes('mime_type=video_hls') ||
                        v.src.includes('video/') && (v.src.includes('tiktok.com') || v.src.includes('facebook.com') || v.src.includes('instagram.com') || v.src.includes('twitter.com') || v.src.includes('x.com'))
                    );
                    if (isVideoUrl) {
                        debugLog('Found video.src: ' + v.src);
                        sendOnce({
                            videoURL: v.src,
                            title: document.title,
                            thumbnail: v.poster || '',
                            duration: v.duration
                        });
                        return;
                    }

                    // Check <source> tags inside video
                    var sources = v.querySelectorAll('source');
                    for (var s of sources) {
                        if (s.src && (s.src.includes('.mp4') || s.src.includes('.m3u8') || s.src.includes('.mpd') || s.src.includes('.webm') || s.src.includes('blob:'))) {
                            debugLog('Found source.src: ' + s.src);
                            sendOnce({
                                videoURL: s.src,
                                title: document.title,
                                thumbnail: v.poster || '',
                                duration: v.duration
                            });
                            return;
                        }
                    }
                }

                // KVS player (kt_player): flashvars con chua event_reporting*.mp4 la beacon tra GIF 1x1,
                // nen phai lay video_url/video_alt_url* truoc khi quet regex .mp4 trong script.
                var fv = window.flashvars;
                if (fv && typeof fv === 'object') {
                    var kvsKeys = ['video_alt_url3', 'video_alt_url2', 'video_alt_url', 'video_url'];
                    for (var key of kvsKeys) {
                        var kvsUrl = fv[key];
                        if (typeof kvsUrl === 'string' && kvsUrl.indexOf('http') === 0) {
                            debugLog('Found KVS flashvars.' + key + ': ' + kvsUrl);
                            sendOnce({
                                videoURL: kvsUrl,
                                title: fv.video_title || document.title,
                                thumbnail: fv.preview_url || '',
                                duration: null
                            });
                            return;
                        }
                    }
                }

                // 2. Tim HLS stream trong scripts (hls.js, video.js, etc.)
                var scripts = document.querySelectorAll('script');
                for (var s of scripts) {
                    var content = s.textContent || s.innerText || '';
                    // Look for m3u8 URLs in JS
                    var m3u8Regex = new RegExp('[\"\\'](https?:\\/\\/[^\"\\']+\\.m3u8[^\"\\']*)[\"\\']', 'gi');
                    var m3u8Matches = content.match(m3u8Regex);
                    if (m3u8Matches) {
                        for (var match of m3u8Matches) {
                            var url = match.replace(/^[\"\\']|[\"\\']$/g, '');
                            debugLog('Found HLS in script: ' + url);
                            sendOnce({
                                videoURL: url,
                                title: document.title,
                                thumbnail: '',
                                duration: null
                            });
                            return;
                        }
                    }
                    
                    // Look for mp4 URLs in JS
                    var mp4Regex = new RegExp('[\"\\'](https?:\\/\\/[^\"\\']+\\.mp4[^\"\\']*)[\"\\']', 'gi');
                    var mp4Matches = content.match(mp4Regex);
                    if (mp4Matches) {
                        for (var match of mp4Matches) {
                            var url = match.replace(/^[\"\\']|[\"\\']$/g, '');
                            debugLog('Found MP4 in script: ' + url);
                            sendOnce({
                                videoURL: url,
                                title: document.title,
                                thumbnail: '',
                                duration: null
                            });
                            return;
                        }
                    }
                }

                // 3. Tim iframe chua video
                var iframes = document.querySelectorAll('iframe');
                for (var iframe of iframes) {
                    try {
                        var iframeDoc = iframe.contentDocument || iframe.contentWindow.document;
                        if (iframeDoc) {
                            var iframeVideos = iframeDoc.querySelectorAll('video');
                            for (var v of iframeVideos) {
                                if (v.src && (v.src.includes('.mp4') || v.src.includes('.m3u8') || v.src.includes('.mpd') || v.src.includes('.webm') || v.src.includes('blob:'))) {
                                    debugLog('Found video in iframe: ' + v.src);
                                    sendOnce({
                                        videoURL: v.src,
                                        title: document.title,
                                        thumbnail: v.poster || '',
                                        duration: v.duration
                                    });
                                    return;
                                }
                            }
                        }
                    } catch (e) {
                        // Cross-origin iframe, can't access
                    }
                }

                // 4. Tim link tai truc tiep
                var links = document.querySelectorAll('a[href$=".mp4"], a[href$=".m3u8"], a[href$=".mpd"], a[href$=".webm"]');
                if (links.length > 0) {
                    debugLog('Found direct link: ' + links[0].href);
                    sendOnce({
                        videoURL: links[0].href,
                        title: document.title,
                        thumbnail: '',
                        duration: null
                    });
                    return;
                }

                // 5. Tim data attributes thuong dung cho video
                var videoElements = document.querySelectorAll('[data-video], [data-src], [data-url], [data-hls], [data-dash]');
                for (var el of videoElements) {
                    var attrs = ['data-video', 'data-src', 'data-url', 'data-hls', 'data-dash'];
                    for (var attr of attrs) {
                        var val = el.getAttribute(attr);
                        if (val && (val.includes('.mp4') || val.includes('.m3u8') || val.includes('.mpd') || val.includes('.webm') || val.includes('blob:'))) {
                            debugLog('Found video in ' + attr + ': ' + val);
                            sendOnce({
                                videoURL: val,
                                title: document.title,
                                thumbnail: '',
                                duration: null
                            });
                            return;
                        }
                    }
                }

                // 6. Check captured headers from fetch/XHR intercept
                if (window.__videoHeadersCaptured && window.__capturedVideoUrl) {
                    debugLog('Using captured video URL from fetch/XHR intercept');
                    sendOnce({
                        videoURL: window.__capturedVideoUrl,
                        title: document.title,
                        thumbnail: '',
                        duration: null
                    });
                    return;
                }

                debugLog('Generic extractor: no video found');
                sendOnce({ error: 'Khong tim thay video tren trang nay' });
            }

            // Helper: tim video URL trong object long nhau
            function findVideoInObject(obj, depth = 0) {
                if (!obj || depth > 6) return null;
                if (typeof obj === 'string') {
                    // Mo rong pattern: .mp4, .m3u8, video/, playAddr, downloadAddr, videoUrl, playUrl
                    if (obj.includes('.mp4') || obj.includes('.m3u8') || 
                        obj.includes('video/') || obj.includes('playAddr') || 
                        obj.includes('downloadAddr') || obj.includes('playUrl') ||
                        obj.includes('videoUrl')) {
                        return obj;
                    }
                    return null;
                }
                if (Array.isArray(obj)) {
                    for (var item of obj) {
                        var result = findVideoInObject(item, depth + 1);
                        if (result) return result;
                    }
                    return null;
                }
                for (var key in obj) {
                    var lowerKey = key.toLowerCase();
                    if (lowerKey.includes('video') || lowerKey.includes('url') || 
                        lowerKey.includes('src') || lowerKey.includes('play') ||
                        lowerKey.includes('addr') || lowerKey.includes('download')) {
                        var result = findVideoInObject(obj[key], depth + 1);
                        if (result) return result;
                    }
                }
                return null;
            }
        })();
        """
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

        // Handle captured headers from fetch/XHR intercept
        if let capturedHeaders = body["capturedHeaders"] as? [String: String],
           let videoUrl = body["videoUrl"] as? String {
            AppLog.info("VideoExtractor: Captured fetch headers for \(videoUrl): \(capturedHeaders)")
            lastCapturedHeaders = capturedHeaders
            hasCapturedHeaders = true
            return
        }

        // Skip debug messages (they have "debug" key but not "videoURL"/"error" at top level)
        if body["debug"] != nil && body["videoURL"] == nil && body["error"] == nil {
            AppLog.info("VideoExtractor: Debug message: \(body["debug"] ?? "")")
            return
        }

        AppLog.info("VideoExtractor: Received result message: \(body)")

        if let error = body["error"] as? String {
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
        
        let hlsURLString = body["hlsURL"] as? String
        let hlsURL = hlsURLString.flatMap(URL.init)
        
        // Use HLS URL if available (adaptive quality), fallback to MP4
        let finalURL = hlsURL ?? videoURL
        
        finish(with: ExtractionResult(videoURL: videoURL, hlsURL: hlsURL, title: title, thumbnailURL: thumbnail, duration: duration))
    }
}

// MARK: - WKNavigationDelegate
extension VideoExtractor: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let urlString = navigationAction.request.url?.absoluteString ?? ""
        let isVideoNav = isVideoNavigation(urlString)
        AppLog.info("VideoExtractor: decidePolicyFor: \(urlString), isDownloadingVideo: \(isDownloadingVideo), isVideoNav: \(isVideoNav)")
        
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

