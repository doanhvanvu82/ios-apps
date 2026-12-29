import SwiftUI
import WebKit

/// Giữ tham chiếu `WKWebView` đang chạy — dùng để bắn phím từ bên ngoài.
///
/// ⚠️ Vì sao không dùng `@State var webView: WKWebView?` trong view cha?
/// `onWebViewReady` được gọi **bên trong `makeUIView`**, tức là giữa chừng
/// quá trình update của SwiftUI. Gán `@State` ở thời điểm đó bị SwiftUI bỏ
/// qua → `webView` vẫn là `nil` → bấm nút ảo báo "WebView chưa sẵn sàng".
///
/// Holder là **class** (reference type) nên gán ở bất kỳ lúc nào cũng có hiệu
/// lực, không phụ thuộc thời điểm update.
final class WebViewHolder: ObservableObject {
    @Published private(set) var webView: WKWebView?

    func attach(_ wv: WKWebView) {
        webView = wv
    }

    func detach() {
        webView = nil
    }
}

/// WebView full màn hình, load game qua LocalWebServer.
///
/// Kèm hệ **phím ảo**: `fireKey(code:key:down:)` bắn `KeyboardEvent` thật vào
/// trang (tập trung vào phần tử đang focus, fallback `document.body`) — game
/// web (RPG Maker, Godot, Ren'Py, Ruffle…) nhận như bàn phím vật lý.
struct GameWebView: UIViewRepresentable {
    let url: URL
    /// Engine của game đang mở — quyết định polyfill JS cần inject
    /// (vd: TyranoBuilder cần stub `require('fs')` vì configSave=file).
    var engine: EngineKind = .unknown
    /// Game Tyrano có `clickdetect()` trong functions.ks (xem GameLaunch).
    var tyranoClickdetect: Bool = false
    /// Được gọi 1 lần sau khi WebView tạo xong (để GamePlayView giữ tham chiếu bắn phím).
    var onWebViewReady: ((WKWebView) -> Void)?
    /// Trang chính load xong (`didFinish`) — GamePlayView ẩn màn khởi động.
    var onPageLoaded: (() -> Void)?
    /// WebKit giết tiến trình web (hết RAM) rồi tự nạp lại trang — báo cho
    /// GamePlayView để giữ trạng thái đang chơi (không coi như mở game mới).
    var onWebProcessTerminated: (() -> Void)?

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []  // autoplay audio/video (game cần)
        for script in PageScripts.all(engine: engine, tyranoClickdetect: tyranoClickdetect) {
            config.userContentController.addUserScript(WKUserScript(
                source: script.source, injectionTime: .atDocumentStart, forMainFrameOnly: script.mainFrameOnly))
        }
        config.userContentController.add(context.coordinator, name: "jsLog")

        // Dùng data store mặc định (lưu vào đĩa) để **giữ save game**:
        // game web lưu save trong IndexedDB/localStorage. Nếu dùng
        // `.nonPersistent()`, mọi save sẽ mất khi app đóng lại.
        config.websiteDataStore = .default()

        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences = preferences

        let webview = WKWebView(frame: .zero, configuration: config)
        // Cho phép Web Inspector (iphone-control web_targets/web_eval) đọc/chạy JS trong game.
        webview.isInspectable = true
        webview.navigationDelegate = context.coordinator
        webview.scrollView.isScrollEnabled = false          // game tự xử lý touch
        // Trang chiếm trọn màn hình (không chừa safe area) — engine tự đóng khung
        // đen giữ tỉ lệ; xem viewport-fit=cover ở trên.
        webview.scrollView.contentInsetAdjustmentBehavior = .never
        webview.scrollView.bounces = false
        webview.allowsBackForwardNavigationGestures = false
        webview.backgroundColor = .black
        webview.isOpaque = false

        // Giữ màn hình không tắt khi chơi
        UIApplication.shared.isIdleTimerDisabled = true

        webview.load(URLRequest(url: url))
        context.coordinator.webView = webview
        context.coordinator.onPageLoaded = onPageLoaded
        context.coordinator.onWebProcessTerminated = onWebProcessTerminated
        onWebViewReady?(webview)
        return webview
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onPageLoaded = onPageLoaded
        context.coordinator.onWebProcessTerminated = onWebProcessTerminated
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        UIApplication.shared.isIdleTimerDisabled = false
        coordinator.webView = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var onPageLoaded: (() -> Void)?
        var onWebProcessTerminated: (() -> Void)?

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "jsLog",
                  let body = message.body as? [String: Any],
                  let level = body["level"] as? String,
                  let text = body["text"] as? String else { return }
            switch level {
            case "error": AppLog.error("JS: \(text)")
            case "warn": AppLog.warn("JS: \(text)")
            default: AppLog.info("JS: \(text)")
            }
        }

        func webView(_ webView: WKWebView, decide policy: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            AppLog.info("→ NAV \(webView.url?.absoluteString ?? "?")")
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let http = navigationResponse.response as? HTTPURLResponse {
                AppLog.info("← RESP \(http.statusCode) \(navigationResponse.response.url?.lastPathComponent ?? "?")")
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            AppLog.info("→ BẮT ĐẦU nạp: \(webView.url?.absoluteString ?? "?")")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            AppLog.error("Navigation lỗi: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            AppLog.error("Không tải được trang: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            AppLog.ok("Trang load xong: \(webView.url?.path ?? "?")")
            onPageLoaded?()
        }

        /// WebKit giết tiến trình web khi vượt giới hạn RAM (jetsam — càng
        /// nhiều app nền càng dễ bị). WebView đã trắng/đen; phải tự gọi
        /// `reload()` (iOS không tự nạp lại), báo ngược lên UI để màn hình
        /// không kẹt vĩnh viễn.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            AppLog.error("⚠️ WebKit giết tiến trình web (hết RAM) — nạp lại game")
            onWebProcessTerminated?()
            webView.reload()
        }
    }

    // MARK: - Bảng chỉnh thông số

    /// Gọi lệnh của bảng chỉnh thông số (`window.__ghCheat`, xem Cheat/cheat.js).
    /// Lệnh quét trả Promise — `callAsyncJavaScript` đợi tới khi xong.
    @MainActor
    static func cheat(_ webView: WKWebView, _ name: String, _ args: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(
            "if (!window.__ghCheat) throw new Error('Trang game chưa có bảng chỉnh thông số'); return await window.__ghCheat.call(name, args);",
            arguments: ["name": name, "args": args], in: nil, contentWorld: .page)
    }

    // MARK: - Bắn phím ảo

    /// Bắn sự kiện phím (down/up) vào trang.
    ///
    /// Gửi **cả** `code` (phím vật lý) và `key` — engine nào đọc gì cũng nhận.
    /// Mọi listener được gọi theo thứ tự chuẩn: keydown → keypress → keyup.
    ///
    /// ## Phản hồi (quan trọng cho UX)
    /// Trước đây `completionHandler: nil` → **nuốt mọi lỗi**: game chết hoặc
    /// màn trắng thì nút vẫn "bấm được" trên UI nhưng không có gì xảy ra, người
    /// dùng không phân biệt được lỗi app với lỗi game. Nay callback trả về
    /// `Bool` (script có chạy được trong trang hay không) + lỗi JS nếu có.
    static func fireKey(_ webView: WKWebView,
                        vk: VirtualKey,
                        down: Bool,
                        completion: ((Bool, String?) -> Void)? = nil) {
        let type = down ? "keydown" : "keyup"
        let js = """
        (function() {
            var target = document.activeElement;
            if (!target || target === document.body) {
                var canvas = document.querySelector('canvas');
                target = canvas || document.body;
            }
            var ev = new KeyboardEvent(\(Self.jsString(type)), {
                key: \(Self.jsString(vk.key)),
                code: \(Self.jsString(vk.code)),
                keyCode: \(Self.keyCodeValue(vk)),
                which: \(Self.keyCodeValue(vk)),
                bubbles: true,
                cancelable: true,
                location: 0,
                repeat: false
            });
            // Engine cũ (RPG Maker…) đọc keyCode; constructor có thể bỏ qua
            // keyCode/which trong init → gán lại cho chắc.
            if (ev.keyCode !== \(Self.keyCodeValue(vk))) {
                Object.defineProperty(ev, 'keyCode', { get: function() { return \(Self.keyCodeValue(vk)); } });
                Object.defineProperty(ev, 'which', { get: function() { return \(Self.keyCodeValue(vk)); } });
            }
            ev.__gh = true;
            // bubbles: true → tự lan lên document rồi window. Dispatch thêm ở
            // document/window làm listener của game nhận 2–3 lần mỗi lần bấm.
            target.dispatchEvent(ev);
            return { ok: true };
        })();
        """
        webView.evaluateJavaScript(js) { result, error in
            if let error {
                AppLog.warn("Phím \(vk.code) (\(type)) không gửi được: \(error.localizedDescription)")
                completion?(false, error.localizedDescription)
                return
            }
            completion?(true, nil)
        }
    }

    /// Chữ gõ từ bàn phím hệ thống (`GameKeyboardField`). "\u{8}" = xoá, "\n" = Enter.
    /// Ô nhập HTML đang focus → chèn chữ thẳng vào ô (sự kiện phím giả không tự
    /// chèn chữ). Còn lại (game canvas) → keydown/keypress/keyup cho từng ký tự.
    static func typeText(_ webView: WKWebView, _ text: String) {
        let js = """
        (function(t) {
          var el = document.activeElement;
          var field = el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') ? el : null;
          var rich = el && el.isContentEditable;
          var target = el && el !== document.body ? el : (document.querySelector('canvas') || document.body);
          function key(k, code, kc) {
            ['keydown', 'keypress', 'keyup'].forEach(function(type) {
              if (type === 'keypress' && kc < 32 && kc !== 13) return;
              var ev = new KeyboardEvent(type, { key: k, code: code, keyCode: kc, which: kc,
                charCode: type === 'keypress' ? kc : 0, bubbles: true, cancelable: true });
              if (ev.keyCode !== kc) {
                Object.defineProperty(ev, 'keyCode', { get: function() { return kc; } });
                Object.defineProperty(ev, 'which', { get: function() { return kc; } });
              }
              ev.__gh = true;
              target.dispatchEvent(ev);
            });
          }
          // Ô number/email không có selection (setRangeText ném lỗi) → sửa ở cuối chuỗi.
          function put(text, back) {
            var v = field.value, s = field.selectionStart, e = field.selectionEnd;
            if (s === null) { field.value = back ? v.slice(0, -1) : v + text; return; }
            if (back && s === e && s > 0) s--;
            field.setRangeText(text, s, e, 'end');
          }
          function input(type, data) {
            el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: type, data: data }));
          }
          if (t === '\\b') {
            if (field) { put('', true); input('deleteContentBackward', null); } else if (rich) document.execCommand('delete');
            else key('Backspace', 'Backspace', 8);
            return;
          }
          if (t === '\\n') { key('Enter', 'Enter', 13); return; }
          if (field) { put(t, false); input('insertText', t); return; }
          if (rich) { document.execCommand('insertText', false, t); return; }
          for (var ch of t) {
            var up = ch.toUpperCase();
            var code = /[A-Z]/.test(up) ? 'Key' + up : /[0-9]/.test(ch) ? 'Digit' + ch : ch === ' ' ? 'Space' : '';
            key(ch, code, code ? up.charCodeAt(0) : ch.charCodeAt(0));
          }
        })(\(Self.jsString(text)));
        """
        webView.evaluateJavaScript(js) { _, error in
            if let error { AppLog.warn("Gõ phím không gửi được: \(error.localizedDescription)") }
        }
    }

    /// Kiểm tra "sức khoẻ" của game trong trang: còn JS sống không, có canvas
    /// không, có focus không.
    ///
    /// Dùng để phân biệt cho người dùng:
    /// - Game OK → nút ảo bấm được, viền xanh.
    /// - Game chết/trắng → nút bấm không ăn, viền đỏ + cảnh báo.
    static func checkHealth(_ webView: WKWebView,
                            completion: @escaping (Bool, String) -> Void) {
        let js = """
        (function() {
            var canvas = document.querySelector('canvas');
            var body = document.body;
            return {
                alive: true,
                focused: (typeof document.hasFocus === 'function') ? document.hasFocus() : true,
                hasCanvas: !!canvas,
                canvasSize: canvas ? (canvas.width + 'x' + canvas.height) : 'none',
                title: document.title || '',
                readyState: document.readyState,
                keys: window.__ghKeys ? window.__ghKeys.count : -1,
                lastKey: window.__ghKeys ? window.__ghKeys.last : '',
                lastKeyAgo: window.__ghKeys && window.__ghKeys.at ? Math.round((Date.now() - window.__ghKeys.at) / 1000) : -1
            };
        })();
        """
        webView.evaluateJavaScript(js) { result, error in
            if let error {
                completion(false, "Không đọc được trang game: \(error.localizedDescription)")
                return
            }
            guard let d = result as? [String: Any] else {
                completion(false, "Trang game không phản hồi")
                return
            }
            let alive = (d["alive"] as? Bool) ?? false
            let focused = (d["focused"] as? Bool) ?? true
            let hasCanvas = (d["hasCanvas"] as? Bool) ?? false
            let canvasSize = d["canvasSize"] as? String ?? "?"
            let title = d["title"] as? String ?? ""
            let readyState = d["readyState"] as? String ?? "?"

            let keys = (d["keys"] as? NSNumber)?.intValue ?? -1
            let lastKey = d["lastKey"] as? String ?? ""
            let lastKeyAgo = (d["lastKeyAgo"] as? NSNumber)?.intValue ?? -1

            var notes: [String] = []
            switch keys {
            case ..<0: notes.append("phím ảo: chưa đo được (mở lại game)")
            case 0: notes.append("phím ảo: chưa bấm lần nào")
            default: notes.append("phím ảo đã tới game \(keys) lần (gần nhất \(lastKey), \(lastKeyAgo)s trước)")
            }
            notes.append("canvas: \(hasCanvas ? canvasSize : "không có")")
            notes.append("ready: \(readyState)")
            // Chỉ để tham khảo: mở menu của app luôn làm trang mất focus.
            notes.append("focus: \(focused ? "có" : "không")")
            if !title.isEmpty { notes.append("title: \(title)") }

            if !alive {
                completion(false, "Game không phản hồi — \(notes.joined(separator: " · "))")
            } else {
                completion(true, notes.joined(separator: " · "))
            }
        }
    }

    /// Bắn sự kiện **chuột** (mousedown/mouseup/click) vào trang.
    static func fireMouse(_ webView: WKWebView,
                          button: Int,
                          down: Bool,
                          completion: ((Bool, String?) -> Void)? = nil) {
        let type = down ? "mousedown" : "mouseup"
        let js = """
        (function() {
            var target = document.activeElement;
            if (!target || target === document.body) {
                var canvas = document.querySelector('canvas');
                target = canvas || document.body;
            }
            var rect = target.getBoundingClientRect
                ? target.getBoundingClientRect()
                : {left: 0, top: 0, width: 1, height: 1};
            var cx = rect.left + rect.width / 2;
            var cy = rect.top + rect.height / 2;
            var ev = new MouseEvent(\(Self.jsString(type)), {
                button: \(button),
                buttons: \(down ? 1 : 0),
                clientX: cx, clientY: cy,
                bubbles: true, cancelable: true, view: window
            });
            target.dispatchEvent(ev);  // bubbles → document nhận 1 lần
            if (\(down ? "false" : "true")) {  // nhả nút → thêm click
                var click = new MouseEvent('click', {
                    button: \(button), bubbles: true, cancelable: true,
                    view: window, clientX: cx, clientY: cy
                });
                // MouseEvent tổng hợp luôn có offsetX/Y=0 → game dùng offsetX để
                // phân biệt vùng bấm (vd Tyrano clickdetect) sẽ hiểu lầm là góc (0,0).
                try {
                  Object.defineProperty(click, 'offsetX', { value: cx, configurable: true });
                  Object.defineProperty(click, 'offsetY', { value: cy, configurable: true });
                } catch (e) {}
                target.dispatchEvent(click);
            }
            return true;
        })();
        """
        webView.evaluateJavaScript(js) { _, error in
            if let error {
                completion?(false, error.localizedDescription)
            } else {
                completion?(true, nil)
            }
        }
    }

    /// Escape chuỗi JS an toàn.
    private static func jsString(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    /// Bảng `keyCode` cũ (một số game cũ đọc `keyCode`/`which`).
    private static func keyCodeValue(_ vk: VirtualKey) -> Int {
        switch vk.code {
        case "ArrowUp": return 38
        case "ArrowDown": return 40
        case "ArrowLeft": return 37
        case "ArrowRight": return 39
        case "Enter": return 13
        case "Space": return 32
        case "Escape": return 27
        case "Tab": return 9
        case "Backspace": return 8
        case "ShiftLeft", "ShiftRight": return 16
        case "ControlLeft", "ControlRight": return 17
        default:
            if vk.code.hasPrefix("Key"), let f = vk.code.last {
                return Int(f.asciiValue ?? 0)  // A-Z
            }
            if vk.code.hasPrefix("Digit"), let d = vk.code.last, d.isNumber {
                return Int(String(d))!
            }
            return 0
        }
    }
}
