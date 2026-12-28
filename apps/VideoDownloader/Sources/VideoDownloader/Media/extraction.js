// Script trích xuất video dùng chung cho app iOS và harness Linux.
// App nhúng file này làm resource; harness đọc thẳng cùng file để test đúng thứ app chạy.
//
// Chạy 2 lần trên mỗi trang:
//  - earlyPass (documentStart, mọi frame): chỉ hook fetch/XHR để ghi nhận URL media + headers.
//  - lượt chính (documentEnd): gom ứng viên từ thẻ <video>, script, performance entries…
//    rồi theo dõi thêm tối đa 25 giây (MutationObserver + quét định kỳ) trước khi gửi.
//    Trang phát bằng blob:/MSE chỉ lộ link thật qua các request nên phải theo dõi mới thấy.
(function () {
    var earlyPass = __EARLY_PASS__;

    function sendResult(data) {
        try {
            window.webkit.messageHandlers.videoExtractor.postMessage(data);
        } catch (e) {
            console.error('sendResult error:', e);
        }
    }

    function debugLog(msg) {
        sendResult({ debug: msg });
    }

    // Mỗi frame giữ danh sách ứng viên riêng (giai đoạn 1: hook fetch/XHR chạy ở mọi frame).
    var state = (window.__vdExtractor = window.__vdExtractor || { candidates: {}, headers: {}, headerURL: null, coverURL: null });
    var hasSentResult = false;
    var isMainFrame = (window === window.top);

    function remember(url, meta) {
        if (!url || typeof url !== 'string') return;
        if (url.indexOf('blob:') === 0 || url.indexOf('data:') === 0) return;
        if (url.indexOf('http') !== 0 && url.indexOf('//') !== 0) return;
        var entry = state.candidates[url];
        var isNew = !entry;
        if (!entry) entry = { url: url, fromElement: false };
        if (meta && meta.fromElement) entry.fromElement = true;
        state.candidates[url] = entry;
        // Frame con (player thường nằm trong iframe khác origin): báo về host, vì lượt chính
        // chỉ chạy ở frame chính và không đọc được state của frame con. Bỏ segment rời (.ts/.m4s).
        var path = url.split('?')[0].toLowerCase();
        if (isNew && !isMainFrame && path.slice(-3) !== '.ts' && path.slice(-4) !== '.m4s') {
            try { sendResult({ candidate: url, fromElement: !!(meta && meta.fromElement) }); } catch (e) {}
        }
    }

    function candidateList() {
        return Object.keys(state.candidates).map(function (key) { return state.candidates[key]; });
    }

    // --- Giai đoạn 1: hook fetch/XHR (chạy sớm, mọi frame) ---
    (function installHooks() {
        if (state.hooksInstalled) return;
        state.hooksInstalled = true;

        function isMediaURL(url) {
            var lower = String(url).toLowerCase();
            return lower.indexOf('.mp4') >= 0 || lower.indexOf('.m3u8') >= 0 || lower.indexOf('.mpd') >= 0 ||
                lower.indexOf('.webm') >= 0 || lower.indexOf('mime_type=video') >= 0 || lower.indexOf('get_file') >= 0;
        }

        function recordHeaders(url, headers) {
            if (!isMediaURL(url)) return;
            headers['Referer'] = document.referrer || window.location.href;
            headers['Origin'] = window.location.origin;
            headers['Sec-Fetch-Dest'] = 'video';
            headers['Sec-Fetch-Mode'] = 'no-cors';
            headers['Sec-Fetch-Site'] = 'same-origin';
            headers['Sec-Fetch-User'] = '?1';
            headers['Upgrade-Insecure-Requests'] = '1';
            headers['Accept-Language'] = headers['Accept-Language'] || 'vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7';
            if (!state.headerURL) {
                state.headerURL = url;
                state.headers = headers;
            }
        }

        var originalFetch = window.fetch;
        window.fetch = function (input, init) {
            try {
                var url = typeof input === 'string' ? input : (input && input.url);
                if (isMediaURL(url)) {
                    debugLog('fetch media: ' + url);
                    remember(url);
                    var headers = {};
                    if (init && init.headers) {
                        if (init.headers instanceof Headers) {
                            init.headers.forEach(function (value, key) { headers[key] = value; });
                        } else if (Array.isArray(init.headers)) {
                            init.headers.forEach(function (h) { headers[h[0]] = h[1]; });
                        } else {
                            Object.assign(headers, init.headers);
                        }
                    }
                    recordHeaders(url, headers);
                }
            } catch (e) {}
            var promise = originalFetch.apply(this, arguments);
            // Nhiều player không xin file media trực tiếp mà nhận JSON (config/API) chứa URL
            // trong body → đọc bản sao body và quét chuỗi media.
            try {
                if (promise && promise.then) {
                    promise.then(function (response) {
                        try {
                            var type = (response.headers.get('content-type') || '').toLowerCase();
                            if (type.indexOf('json') < 0 && type.indexOf('text') < 0 && type.indexOf('javascript') < 0) return;
                            response.clone().text().then(function (text) {
                                if (text && text.length < 3000000) scanText(text);
                            }).catch(function () {});
                        } catch (e) {}
                    }).catch(function () {});
                }
            } catch (e) {}
            return promise;
        };

        var originalOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function (method, url) {
            this._vdURL = url;
            if (isMediaURL(url)) {
                debugLog('xhr media: ' + url);
                remember(url);
            }
            return originalOpen.apply(this, arguments);
        };

        var originalSetHeader = XMLHttpRequest.prototype.setRequestHeader;
        XMLHttpRequest.prototype.setRequestHeader = function (header, value) {
            if (this._vdURL) {
                this._vdHeaders = this._vdHeaders || {};
                this._vdHeaders[header] = value;
            }
            return originalSetHeader.apply(this, arguments);
        };

        var originalSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.send = function () {
            if (this._vdURL) recordHeaders(this._vdURL, this._vdHeaders || {});
            try {
                var xhr = this;
                xhr.addEventListener('load', function () {
                    try {
                        var responseType = xhr.responseType;
                        if (responseType === '' || responseType === 'text') {
                            var text = xhr.responseText || '';
                            if (text && text.length < 3000000) scanText(text);
                        } else if (responseType === 'json' && xhr.response) {
                            scanText(JSON.stringify(xhr.response));
                        }
                    } catch (e) {}
                });
            } catch (e) {}
            return originalSend.apply(this, arguments);
        };
    })();

    // Quét chuỗi (JSON/text) tìm URL media; bỏ segment rời và ảnh.
    function scanText(text) {
        var pattern = /https?:\/\/[^\s"'\\<>]+?\.(?:m3u8|mpd|mp4|webm)(?:\?[^\s"'\\<>]*)?/gi;
        var match;
        while ((match = pattern.exec(text)) !== null) {
            var url = match[0];
            var path = url.split('?')[0].toLowerCase();
            if (path.slice(-3) === '.ts' || path.slice(-4) === '.m4s') continue;
            if (path.indexOf('/thumb') >= 0 || path.indexOf('poster') >= 0) continue;
            remember(url.replace(/\\\//g, '/'));
        }
    }

    if (earlyPass) return;  // lượt chính (documentEnd) mới gửi kết quả

    debugLog('extractor started: ' + window.location.hostname);

    // --- Giai đoạn 2: gom ứng viên từ trang ---
    function collectFromDOM() {
        var videos = document.querySelectorAll('video');
        for (var i = 0; i < videos.length; i++) {
            var v = videos[i];
            var srcs = [v.src, v.currentSrc];
            var sources = v.querySelectorAll('source');
            for (var j = 0; j < sources.length; j++) srcs.push(sources[j].src);
            for (var k = 0; k < srcs.length; k++) remember(srcs[k], { fromElement: true });
        }
        var attrs = ['data-video', 'data-src', 'data-url', 'data-hls', 'data-dash'];
        var els = document.querySelectorAll('[data-video], [data-src], [data-url], [data-hls], [data-dash]');
        for (var e = 0; e < els.length; e++) {
            for (var a = 0; a < attrs.length; a++) {
                var val = els[e].getAttribute(attrs[a]);
                if (val && val.indexOf('http') === 0) remember(val);
            }
        }
        var links = document.querySelectorAll('a[href$=".mp4"], a[href$=".m3u8"], a[href$=".mpd"], a[href$=".webm"]');
        for (var l = 0; l < links.length; l++) remember(links[l].href);
    }

    function collectFromScripts() {
        var scripts = document.querySelectorAll('script');
        var pattern = /["'](https?:\/\/[^"']+?\.(?:m3u8|mpd|mp4|webm)(?:\?[^"']*)?)["']/gi;
        for (var i = 0; i < scripts.length; i++) {
            var content = scripts[i].textContent || '';
            if (!content) continue;
            var match;
            while ((match = pattern.exec(content)) !== null) remember(match[1]);
        }
    }

    function collectFromJSON() {
        var nodes = document.querySelectorAll('script[type="application/json"], #__NEXT_DATA__');
        for (var i = 0; i < nodes.length; i++) {
            try {
                var data = JSON.parse(nodes[i].textContent);
                walkJSON(data, 0);
            } catch (e) {}
        }
        // Douyin/TikTok embed data trong window._ROUTER_DATA
        if (window._ROUTER_DATA) {
            try { walkJSON(window._ROUTER_DATA, 0); } catch (e) {}
        }
        if (window.__INITIAL_STATE__) {
            try { walkJSON(window.__INITIAL_STATE__, 0); } catch (e) {}
        }
    }

    function walkJSON(obj, depth) {
        if (!obj || depth > 8) return;
        if (typeof obj === 'string') {
            if (obj.indexOf('http') === 0 && (obj.indexOf('.m3u8') >= 0 || obj.indexOf('.mp4') >= 0 || obj.indexOf('.mpd') >= 0)) remember(obj);
            // Douyin/TikTok: URL trong body JSON (không có extension)
            else if (obj.indexOf('aweme') >= 0 && obj.indexOf('play') >= 0) remember(obj);
            return;
        }
        if (typeof obj !== 'object') return;
        // Douyin: video.play_addr.url_list (mảng URL trong object lồng sâu)
        if (obj.url_list && Array.isArray(obj.url_list)) {
            for (var i = 0; i < obj.url_list.length; i++) remember(obj.url_list[i]);
            // Ảnh bìa (cover) của Douyin/TikTok: URL trong url_list có từ image/cover, không phải video
            if (!state.coverURL) {
                for (var i = 0; i < obj.url_list.length; i++) {
                    var u = String(obj.url_list[i]).toLowerCase();
                    if ((u.indexOf('image') >= 0 || u.indexOf('cover') >= 0) &&
                        u.indexOf('mp4') < 0 && u.indexOf('m3u8') < 0 && u.indexOf('play') < 0) {
                        state.coverURL = obj.url_list[i];
                        break;
                    }
                }
            }
        }
        var keys = Array.isArray(obj) ? obj.map(function (_, i) { return i; }) : Object.keys(obj);
        for (var i = 0; i < keys.length; i++) walkJSON(obj[keys[i]], depth + 1);
    }

    function collectFromPerformance() {
        try {
            var entries = performance.getEntriesByType('resource');
            for (var i = 0; i < entries.length; i++) remember(entries[i].name);
        } catch (e) {}
    }

    function collectAll() {
        collectFromDOM();
        collectFromScripts();
        collectFromJSON();
        collectFromPerformance();
    }

    // --- Giai đoạn 3: theo dõi thêm rồi gửi ---
    var observer = null;
    try {
        observer = new MutationObserver(function () { collectAll(); });
        observer.observe(document.documentElement, { childList: true, subtree: true });
    } catch (e) {}

    // Thử phát video (muted) để player gắn nguồn/MSE và lộ link thật.
    setTimeout(function () {
        var videos = document.querySelectorAll('video');
        for (var i = 0; i < videos.length; i++) {
            try {
                var v = videos[i];
                v.muted = true;
                var p = v.play();
                if (p && p.catch) p.catch(function () {});
            } catch (e) {}
        }
    }, 1000);

    var ticks = 0;
    var interval = setInterval(function () {
        ticks += 1;
        collectAll();
        if (ticks >= 6) {  // quét mỗi 2s trong 12s
            clearInterval(interval);
        }
    }, 2000);

    // 10s: đủ cho hầu hết player gắn nguồn; nếu trang chỉ lộ link muộn hơn, mở lại bằng nút thử lại.
    setTimeout(function () {
        if (observer) observer.disconnect();
        clearInterval(interval);
        collectAll();
        sendOnce(buildResult());
    }, 10000);
    collectAll();

    function classify(url) {
        var lower = String(url).toLowerCase();
        if (lower.indexOf('.m3u8') >= 0 || lower.indexOf('mime_type=video_hls') >= 0) return 3;
        if (lower.indexOf('.mpd') >= 0 || lower.indexOf('mime_type=video_dash') >= 0) return 2;
        if (lower.indexOf('.mp4') >= 0 || lower.indexOf('.webm') >= 0 || lower.indexOf('.mov') >= 0 ||
            lower.indexOf('mime_type=video_mp4') >= 0 || lower.indexOf('get_file') >= 0) return 1;
        // Douyin/TikTok (aweme.snssdk.com / bytedance): URL không có extension, tải thẳng được
        if (lower.indexOf('snssdk.com') >= 0 && lower.indexOf('play') >= 0) return 1;
        if (lower.indexOf('bytedance') >= 0 && lower.indexOf('video') >= 0) return 1;
        return 0;
    }

    function isSegment(url) {
        var path = url.split('?')[0].toLowerCase();
        return path.slice(-3) === '.ts' || path.slice(-4) === '.m4s';
    }

    function looksLikeAd(url) {
        var lower = url.toLowerCase();
        var hints = ['/ads/', 'advert', 'preroll', 'doubleclick', '/vast', 'imas', 'aniview', 'spotx', 'adserver', 'trailer'];
        for (var i = 0; i < hints.length; i++) if (lower.indexOf(hints[i]) >= 0) return true;
        return false;
    }

    function cleanUrl(url) {
        // Douyin: /playwm/ (watermark) → /play/ (không watermark)
        var cleaned = url;
        if (cleaned.indexOf('/playwm/') >= 0) cleaned = cleaned.replace('/playwm/', '/play/');
        return cleaned;
    }

    function buildResult() {
        // Cloudflare: KHÔNG coi script challenge ẩn là chặn (trang đã qua xác minh vẫn chèn
        // /cdn-cgi/challenge-platform). Chỉ khi tiêu đề là trang chặn thật.
        var pageTitle = (document.title || '').toLowerCase();
        if (pageTitle.indexOf('just a moment') >= 0 || pageTitle.indexOf('attention required') >= 0 ||
            pageTitle.indexOf('checking your browser') >= 0) {
            return { error: 'CLOUDFLARE_CHALLENGE: Trang web yêu cầu xác minh trình duyệt' };
        }
        var list = candidateList()
            .filter(function (c) { return !isSegment(c.url) && classify(c.url) > 0; })
            .map(function (c) { return { url: cleanUrl(c.url), fromElement: c.fromElement }; });
        if (!list.length) return { error: 'Khong tim thay video tren trang nay' };
        list.sort(function (a, b) {
            var adA = looksLikeAd(a.url) ? 0 : 1, adB = looksLikeAd(b.url) ? 0 : 1;
            if (adA !== adB) return adB - adA;
            var kA = classify(a.url), kB = classify(b.url);
            if (kA !== kB) return kB - kA;
            if (a.fromElement !== b.fromElement) return a.fromElement ? -1 : 1;
            return 0;
        });
        var best = list[0];
        var videos = document.querySelectorAll('video');
        var element = videos.length ? videos[0] : null;
        debugLog('best candidate: ' + best.url + ' (of ' + list.length + ')');
        return {
            videoURL: best.url,
            title: document.title || '',
            // Ưu tiên poster từ <video>; không thì cover từ JSON Douyin/TikTok
            thumbnail: (element && element.poster) || state.coverURL || '',
            duration: element && isFinite(element.duration) ? element.duration : null
        };
    }

    function sendOnce(data) {
        if (hasSentResult) return;
        hasSentResult = true;
        debugLog('sendOnce: ' + JSON.stringify(data));
        data.capturedHeaders = state.headers || null;
        data.headerURL = state.headerURL || null;
        sendResult(data);
    }
})();
