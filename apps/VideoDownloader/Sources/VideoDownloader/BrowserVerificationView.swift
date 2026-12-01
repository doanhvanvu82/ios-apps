#if os(iOS) || os(macOS)
import SwiftUI
import WebKit

/// WebView có giao diện để người dùng vượt Cloudflare/cookie consent.
/// Dùng chung data store với VideoExtractor để cookie cf_clearance được tái sử dụng.
struct BrowserVerificationView: UIViewRepresentable {
    let url: URL
    let onFinished: () -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinished: onFinished)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onFinished: () -> Void

        init(onFinished: @escaping () -> Void) {
            self.onFinished = onFinished
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Không tự đóng: người dùng cần xác nhận đã qua challenge/video hiện.
            // Nút "Xong" ở toolbar gọi onFinished.
        }
    }
}

struct BrowserVerificationSheet: View {
    let url: URL
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        navigationStackCompat {
            BrowserVerificationView(url: url, onFinished: onDone)
                .navigationTitle("Xác minh trang")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Đóng") { dismiss() }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Xong, thử tải lại") {
                            onDone()
                            dismiss()
                        }
                        .font(.body.weight(.semibold))
                    }
                }
        }
    }
}
#endif
