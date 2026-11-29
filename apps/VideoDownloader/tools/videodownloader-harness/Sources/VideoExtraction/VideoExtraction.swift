import Foundation

/// VideoExtraction - Foundation-only extraction logic for Linux harness
/// Provides the extraction script and URL analysis without WebKit/UIKit dependencies

/// Kết quả trích xuất
public struct ExtractionResult: Sendable, Codable {
    public let videoURL: URL
    public let hlsURL: URL?
    public let title: String
    public let thumbnailURL: URL?
    public let duration: TimeInterval?

    public static func failure(_ error: String) -> ExtractionResult {
        ExtractionResult(
            videoURL: URL(string: "about:blank")!,
            hlsURL: nil,
            title: error,
            thumbnailURL: nil,
            duration: nil
        )
    }

    public var isSuccess: Bool {
        videoURL.scheme != nil && videoURL.host != nil && videoURL.absoluteString != "about:blank"
    }
    
    /// URL ưu tiên: HLS cho adaptive quality, fallback MP4
    public var preferredURL: URL {
        hlsURL ?? videoURL
    }
}

/// VideoExtractor - chỉ logic trích xuất (Foundation only), dùng cho harness
public final class VideoExtractor: Sendable {
    public static let shared = VideoExtractor()

    private init() {}

    /// JavaScript trích xuất video cho các trang phổ biến
    /// Đây là script extraction CHÍNH dùng chung cho app iOS và harness Linux
    public var extractionScript: String {
        """
        (function() {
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
            // CamStreams
            else if (hostname.includes('camstreams.tv')) {
                extractCamStreams();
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
                    // Try to construct HLS URL for adaptive quality (works on iPhone with proper session)
                    var hlsUrl = video.src;
                    if (hlsUrl.includes('mime_type=video_mp4')) {
                        hlsUrl = hlsUrl.replace('mime_type=video_mp4', 'mime_type=video_hls');
                    }
                    sendOnce({
                        videoURL: video.src,
                        hlsURL: hlsUrl,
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

            // --- CamStreams ---
            function extractCamStreams() {
                debugLog('extractCamStreams called');
                
                // If on main page (/videos/...), redirect to embed page to avoid player crash
                if (window.location.pathname.includes('/videos/') && !window.location.pathname.includes('/embed/')) {
                    var videoIdMatch = window.location.pathname.match(new RegExp('/videos/(\\d+)'));
                    if (videoIdMatch) {
                        var videoId = videoIdMatch[1];
                        var embedUrl = window.location.origin + '/embed/' + videoId;
                        debugLog('On main page, redirecting to embed: ' + embedUrl);
                        window.location.href = embedUrl;
                        return;
                    }
                }
                
                // 1. Check for embed iframe first
                var iframes = document.querySelectorAll('iframe[src*="/embed/"]');
                for (var iframe of iframes) {
                    var embedSrc = iframe.src;
                    debugLog('Found embed iframe: ' + embedSrc);
                    // Try to load embed page and extract from there
                    // For now, just try to construct video URL from embed
                    var videoId = embedSrc.match(new RegExp('/embed/(\\d+)'));
                    if (videoId) {
                        debugLog('Found video ID from embed: ' + videoId[1]);
                    }
                }
                
                // 2. Look for kt_player flashvars in scripts (contains video URLs)
                var scripts = document.querySelectorAll('script');
                for (var s of scripts) {
                    var content = s.textContent || s.innerText || '';
                    
                    // Look for flashvars with video_url - use template literal to avoid quote escaping issues
                    var flashvarsRegex = new RegExp(`flashvars\\s*=\\s*\\{[\\s\\S]*?video_url\\s*:\\s*['"]([^'"]+)['"]`, "i");
                    var flashvarsMatch = content.match(flashvarsRegex);
                    if (flashvarsMatch) {
                        var videoUrl = flashvarsMatch[1];
                        debugLog('Found video_url in flashvars: ' + videoUrl);
                        sendOnce({
                            videoURL: videoUrl,
                            title: document.title,
                            thumbnail: '',
                            duration: null
                        });
                        return;
                    }
                    
                    // Look for video_alt_url (HD)
                    var altUrlRegex = new RegExp(`video_alt_url\\s*:\\s*['"]([^'"]+)['"]`, "i");
                    var altUrlMatch = content.match(altUrlRegex);
                    if (altUrlMatch) {
                        var videoUrl = altUrlMatch[1];
                        debugLog('Found video_alt_url in flashvars: ' + videoUrl);
                        sendOnce({
                            videoURL: videoUrl,
                            title: document.title,
                            thumbnail: '',
                            duration: null
                        });
                        return;
                    }
                    
                    // Look for any get_file URLs
                    var getFileRegex = new RegExp(`['"](https?:\\/\\/[^'"]*get_file[^'"]*)['"]`, "gi");
                    var getFileMatches = content.match(getFileRegex);
                    if (getFileMatches) {
                        for (var match of getFileMatches) {
                            var url = match.replace(/^['"]|['"]$/g, '');
                            debugLog('Found get_file URL: ' + url);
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
                
                // 3. Try to find embed page and extract from there
                // Check if we're already on embed page
                if (window.location.pathname.includes('/embed/')) {
                    debugLog('On embed page, extracting flashvars');
                    // The flashvars should be in the page
                    var embedScripts = document.querySelectorAll('script');
                    for (var s of embedScripts) {
                        var content = s.textContent || s.innerText || '';
                        var flashvarsMatch = content.match(flashvarsRegex);
                        if (flashvarsMatch) {
                            var videoUrl = flashvarsMatch[1];
                            debugLog('Found video_url in embed flashvars: ' + videoUrl);
                            sendOnce({
                                videoURL: videoUrl,
                                title: document.title,
                                thumbnail: '',
                                duration: null
                            });
                            return;
                        }
                        
                        // Also check video_alt_url
                        var altUrlMatch = content.match(altUrlRegex);
                        if (altUrlMatch) {
                            var videoUrl = altUrlMatch[1];
                            debugLog('Found video_alt_url in embed flashvars: ' + videoUrl);
                            sendOnce({
                                videoURL: videoUrl,
                                title: document.title,
                                thumbnail: '',
                                duration: null
                            });
                            return;
                        }
                    }
                }
                
                // 4. Fallback: try generic extraction
                debugLog('CamStreams specific extraction failed, trying generic');
                extractGeneric();
            }

            // --- Generic ---
            function extractGeneric() {
                debugLog('Running generic extractor');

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

                // 2. Tim HLS stream trong scripts (hls.js, video.js, etc.)
                var scripts = document.querySelectorAll('script');
                for (var s of scripts) {
                    var content = s.textContent || s.innerText || '';
                    // Look for m3u8 URLs in JS
                    var m3u8Regex = new RegExp(`['"](https?:\\/\\/[^'"]+\\.m3u8[^'"]*)['"]`, "gi");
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
                    var mp4Regex = new RegExp(`['"](https?:\\/\\/[^'"]+\\.mp4[^'"]*)['"]`, "gi");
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

                sendOnce({ error: 'Khong tim thay video (generic)' });
            }

            // --- Helpers ---
            function findVideoInObject(obj, path) {
                if (!obj || typeof obj !== 'object') return null;
                if (!path) path = '';
                if (Array.isArray(obj)) {
                    for (var i = 0; i < obj.length; i++) {
                        var found = findVideoInObject(obj[i], path + '[' + i + ']');
                        if (found) return found;
                    }
                    return null;
                }
                for (var key in obj) {
                    if (!obj.hasOwnProperty(key)) continue;
                    var val = obj[key];
                    var currentPath = path + '.' + key;
                    
                    // Check if value is a video URL string
                    if (typeof val === 'string' && isVideoUrlString(val)) {
                        debugLog('Found video URL at ' + currentPath + ': ' + val);
                        return val;
                    }
                    
                    // Recurse into objects/arrays
                    if (val && typeof val === 'object') {
                        var found = findVideoInObject(val, currentPath);
                        if (found) return found;
                    }
                }
                return null;
            }

            function isVideoUrlString(str) {
                var lower = str.toLowerCase();
                return lower.includes('.mp4') || lower.includes('.m3u8') || lower.includes('.mpd') || 
                       lower.includes('.webm') || lower.includes('blob:') ||
                       lower.includes('mime_type=video_mp4') || lower.includes('mime_type=video_hls') ||
                       lower.includes('video/') && (lower.includes('tiktok.com') || lower.includes('facebook.com') || lower.includes('instagram.com') || lower.includes('twitter.com') || lower.includes('x.com'));
            }
        })();
        """
    }

    /// Phân tích URL để xác định extractor nào sẽ được dùng
    public func analyzeURL(_ url: URL) -> (extractor: String, hostname: String) {
        let hostname = url.host?.replacingOccurrences(of: "www.", with: "") ?? ""
        var selectedExtractor = "generic"
        if hostname.contains("tiktok.com") { selectedExtractor = "tiktok" }
        else if hostname.contains("youtube.com") || hostname.contains("youtu.be") { selectedExtractor = "youtube" }
        else if hostname.contains("twitter.com") || hostname.contains("x.com") { selectedExtractor = "twitter" }
        else if hostname.contains("facebook.com") || hostname.contains("fb.watch") { selectedExtractor = "facebook" }
        else if hostname.contains("instagram.com") { selectedExtractor = "instagram" }
        else if hostname.contains("camstreams.tv") { selectedExtractor = "camstreams" }
        return (selectedExtractor, hostname)
    }
}
