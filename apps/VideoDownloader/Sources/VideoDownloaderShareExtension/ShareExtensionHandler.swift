import Foundation

#if os(iOS) || os(macOS)
import os.log
#endif

#if os(iOS)
import MobileCoreServices
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Share Extension handler: nhận URL từ Share Sheet → chuyển cho app chính.
/// Chỉ chạy trong extension process, không truy cập được App Groups (chứng chỉ Ksign không có app group).
/// Gửi URL cho app chính qua custom URL scheme.
@objc(ShareExtensionHandler)
final class ShareExtensionHandler: NSObject, NSExtensionRequestHandling {
    private let logger = Logger(subsystem: "vn.vudv.videodownloader", category: "share-extension")

    func beginRequest(with context: NSExtensionContext) {
        logger.info("ShareExtension: beginRequest called")
        guard let item = context.inputItems.first as? NSExtensionItem,
              let attachments = item.attachments else {
            logger.warning("ShareExtension: No input items or attachments")
            completeRequest(context)
            return
        }

        logger.info("ShareExtension: Found \(attachments.count) attachments")

        var foundURL: URL?

        // Duyệt qua các attachment tìm URL
        let group = DispatchGroup()
        for (index, provider) in attachments.enumerated() {
            group.enter()
            logger.info("ShareExtension: Attachment \(index) - UTIs: \(provider.registeredTypeIdentifiers)")
            // Ưu tiên public.url
            if provider.hasItemConformingToTypeIdentifier("public.url") {
                provider.loadItem(forTypeIdentifier: "public.url", options: nil) { item, error in
                    if let error = error {
                        self.logger.error("ShareExtension: Error loading URL: \(error)")
                    }
                    if let url = item as? URL {
                        self.logger.info("ShareExtension: Found URL: \(url.absoluteString)")
                        foundURL = url
                    }
                    group.leave()
                }
            }
            // Fallback: public.text (user copy text chứa URL)
            else if provider.hasItemConformingToTypeIdentifier("public.text") {
                provider.loadItem(forTypeIdentifier: "public.text", options: nil) { item, error in
                    if let error = error {
                        self.logger.error("ShareExtension: Error loading text: \(error)")
                    }
                    if let text = item as? String,
                       let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                       url.scheme != nil, url.host != nil {
                        self.logger.info("ShareExtension: Found URL from text: \(url.absoluteString)")
                        foundURL = url
                    }
                    group.leave()
                }
            } else {
                self.logger.info("ShareExtension: Attachment \(index) - no supported UTI")
                group.leave()
            }
        }

        group.notify(queue: .main) {
            if let url = foundURL {
                self.logger.info("ShareExtension: Sending URL to main app: \(url.absoluteString)")
                // Mở app chính qua custom URL scheme: videodownloader://?url=<encoded>
                let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                if let schemeURL = URL(string: "videodownloader://?url=\(encoded)") {
                    let responseItem = NSExtensionItem()
                    responseItem.userInfo = ["url": schemeURL]
                    responseItem.attachments = [NSItemProvider(object: schemeURL as NSURL)]
                    context.completeRequest(returningItems: [responseItem], completionHandler: nil)
                } else {
                    self.completeRequest(context)
                }
            } else {
                self.logger.warning("ShareExtension: No URL found in any attachment")
                self.completeRequest(context)
            }
        }
    }

    private func completeRequest(_ context: NSExtensionContext) {
        context.completeRequest(returningItems: [], completionHandler: nil)
    }
}
#else
// Stub for non-iOS builds (Linux) - no @objc since ObjC interop disabled on Linux
final class ShareExtensionHandler: NSObject {
    // Empty implementation for Linux build
}
#endif
