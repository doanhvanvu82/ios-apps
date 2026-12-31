import LocalAuthentication
import SwiftUI
import UserNotifications

// Các tùy chọn của riêng máy này (UserDefaults), không nằm trong file dữ liệu.

enum Appearance: String, CaseIterable {
    case system, light, dark

    static let key = "appearance"

    var name: String {
        switch self {
        case .system: "Theo máy"
        case .light: "Sáng"
        case .dark: "Tối"
        }
    }

    /// Đặt ở cửa sổ để áp dụng cho cả sheet đang mở và màn khóa.
    @MainActor static func apply() {
        let style: UIUserInterfaceStyle
        switch UserDefaults.standard.string(forKey: key) {
        case light.rawValue: style = .light
        case dark.rawValue: style = .dark
        default: style = .unspecified
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.windows.forEach { $0.overrideUserInterfaceStyle = style }
        }
    }
}

/// Khóa app bằng Face ID / mật mã máy.
///
/// Hộp thoại Face ID làm app thành `.inactive`, nên `.inactive` chỉ che nội dung; chỉ `.background` mới khóa.
@MainActor
final class AppLock: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var locked: Bool

    private static let key = "lockEnabled"
    private var cover: UIWindow?
    private var authenticating = false
    /// Mỗi lần khóa chỉ tự hỏi một lần; người dùng hủy thì chờ bấm nút, không hỏi lặp.
    private var prompted = false

    init() {
        let on = UserDefaults.standard.bool(forKey: Self.key)
        enabled = on
        locked = on
    }

    func update(_ phase: ScenePhase) {
        switch phase {
        case .active:
            guard locked else { return hideCover() }
            showCover()
            if !prompted {
                prompted = true
                unlock()
            }
        case .background:
            prompted = false
            guard enabled else { return }
            locked = true
            showCover()
            // Bàn phím nằm trên mọi cửa sổ, kể cả màn khóa.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        default:
            if enabled { showCover() }
        }
    }

    func unlock() {
        guard !authenticating else { return }
        authenticating = true
        Task {
            defer { authenticating = false }
            do {
                guard try await Self.authenticate("Mở khóa MoneyLog") else { return }
            } catch LAError.passcodeNotSet {
                // Máy đã bỏ mật mã: không còn cách xác thực nào, giữ khóa là mất dữ liệu.
            } catch {
                return
            }
            locked = false
            hideCover()
        }
    }

    /// Trả về lý do nếu không bật được.
    func setEnabled(_ on: Bool) async -> String? {
        if on {
            guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
                return "Hãy đặt mật mã cho iPhone trước khi bật khóa app."
            }
            guard (try? await Self.authenticate("Bật khóa MoneyLog")) == true else { return nil }
        }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.key)
        return nil
    }

    private static func authenticate(_ reason: String) async throws -> Bool {
        try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }

    private func showCover() {
        guard cover == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: LockView(lock: self))
        window.isHidden = false
        cover = window
        Appearance.apply()
    }

    private func hideCover() {
        cover?.isHidden = true
        cover = nil
    }
}

private struct LockView: View {
    @ObservedObject var lock: AppLock

    var body: some View {
        VStack(spacing: 24) {
            IconTile(symbol: "lock.fill", size: 72)
            Text("MoneyLog").font(.system(.title, design: .rounded).bold())
            if lock.locked {
                Button { lock.unlock() } label: {
                    Text("Mở khóa")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 32)
                        .frame(minHeight: 48)
                        .background(Theme.action, in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.text)
        .background(Theme.background.ignoresSafeArea())
    }
}

/// Thông báo nhắc ghi chép mỗi ngày.
enum Reminder {
    private static let id = "daily"

    /// false = người dùng không cho phép thông báo.
    static func schedule(minutes: Int) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { return false }
        let content = UNMutableNotificationContent()
        content.title = "MoneyLog"
        content.body = "Hôm nay bạn đã ghi thu chi chưa?"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(hour: minutes / 60, minute: minutes % 60), repeats: true)
        // Trùng id thì lịch cũ được thay.
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        return true
    }

    static func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}
