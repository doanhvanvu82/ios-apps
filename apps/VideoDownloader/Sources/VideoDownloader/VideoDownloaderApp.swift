#if os(iOS) || os(macOS)
import SwiftUI

@main
struct VideoDownloaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        AppLog.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onOpenURL { url in
                    // Handle URLs from share sheet or direct app launch
                    IncomingURLHandler.handle(url)
                }
        }
    }
}

/// AppDelegate: handle background download completion and incoming URLs
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Configure background session
        BackgroundDownloader.shared.configure()
        return true
    }

    func application(
        _ app: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey: Any] = [:]
    ) -> Bool {
        IncomingURLHandler.handle(url)
        return true
    }

    /// iOS wakes app when background download completes
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundDownloader.shared.handleEvents(identifier: identifier, completion: completionHandler)
    }
}
#else
// Linux stub for build
import Foundation

/// Stub for non-iOS builds
@main
struct VideoDownloaderApp {
    static func main() {
        print("VideoDownloader (iOS only)")
    }
}
#endif
