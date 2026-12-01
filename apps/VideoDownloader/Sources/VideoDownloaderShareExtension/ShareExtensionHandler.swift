import Foundation

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import os.log

/// Action extension (com.apple.ui-services, hiện trong danh sách thao tác của share sheet):
/// nhận URL → mở app chính qua `videodownloader://?url=<encoded>`. Lớp chính phải là UIViewController.
/// Extension không có API công khai để mở app chứa nó; `completeRequest(returningItems:)` không mở app,
/// nên tìm `UIApplication` trong responder chain rồi gọi `open`.
@objc(ShareExtensionHandler)
final class ShareExtensionHandler: UIViewController {
    private let logger = Logger(subsystem: "vn.vudv.videodownloader", category: "share-extension")
    private var handled = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !handled else { return }
        handled = true
        logger.info("ShareExtension: viewDidAppear")
        Task { await handleShare() }
    }

    @MainActor
    private func handleShare() async {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        logger.info("ShareExtension: \(providers.count, privacy: .public) attachment(s)")

        guard let pageURL = await firstURL(in: providers) else {
            logger.error("ShareExtension: không tìm thấy URL")
            finish()
            return
        }
        logger.info("ShareExtension: URL \(pageURL.absoluteString, privacy: .public)")

        var components = URLComponents()
        components.scheme = "videodownloader"
        components.host = ""
        components.queryItems = [URLQueryItem(name: "url", value: pageURL.absoluteString)]
        guard let appURL = components.url else {
            finish()
            return
        }

        let opened = await openContainingApp(appURL)
        logger.info("ShareExtension: mở app chính \(opened ? "OK" : "THẤT BẠI", privacy: .public)")
        finish()
    }

    private func firstURL(in providers: [NSItemProvider]) async -> URL? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
               url.scheme?.hasPrefix("http") == true {
                return url
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            guard let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String else { continue }
            let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
            let range = NSRange(text.startIndex..., in: text)
            if let url = detector?.firstMatch(in: text, range: range)?.url, url.scheme?.hasPrefix("http") == true {
                return url
            }
        }
        return nil
    }

    @MainActor
    private func openContainingApp(_ url: URL) async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                return await application.open(url)
            }
            responder = current.next
        }
        logger.error("ShareExtension: không thấy UIApplication trong responder chain")
        return false
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }
}
#else
// Linux stub: ObjC interop tắt trên Linux
final class ShareExtensionHandler {}
#endif
