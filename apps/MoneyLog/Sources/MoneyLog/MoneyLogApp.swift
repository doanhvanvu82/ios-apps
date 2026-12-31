import SwiftUI

@main
struct MoneyLogApp: App {
    @StateObject private var store = Store()
    @StateObject private var lock = AppLock()
    @StateObject private var drive = DriveBackup()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(lock)
                .environmentObject(drive)
                .environment(\.locale, Locale(identifier: "vi_VN"))
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var lock: AppLock
    @EnvironmentObject private var drive: DriveBackup
    @Environment(\.scenePhase) private var phase
    @State private var month = Date()

    var body: some View {
        TabView {
            HomeView(month: $month)
                .tabItem { Label("Trang chủ", systemImage: "house.fill") }
            ReportView(month: $month)
                .tabItem { Label("Báo cáo", systemImage: "chart.pie.fill") }
            AccountsView()
                .tabItem { Label("Tài khoản", systemImage: "creditcard.fill") }
            SettingsView()
                .tabItem { Label("Cài đặt", systemImage: "gearshape.fill") }
                .badge(drive.problem == nil ? nil : Text("!"))   // sao lưu hỏng thì không được im lặng
        }
        .tint(Theme.brand)
        .alert("MoneyLog", isPresented: Binding(
            get: { store.message != nil }, set: { if !$0 { store.message = nil } })
        ) {
            Button("Đã hiểu", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
        // Che ngay khung hình đầu lúc mở app; cửa sổ của AppLock che cả các sheet.
        .overlay { if lock.locked { Theme.background.ignoresSafeArea() } }
        .onChange(of: phase, initial: true) {
            Appearance.apply()
            lock.update(phase)
            if phase == .active { store.addDueRecurring() }
            if phase != .inactive { drive.backUpIfNeeded(store.book) }
        }
        .onChange(of: store.book) { drive.pending = true }
    }
}

/// Dữ liệu nằm ở Application Support/MoneyLog.json, ghi lại sau mỗi thay đổi. Không để trong Documents vì
/// app Tệp thấy được thư mục đó nên dễ xóa nhầm; ở đó chỉ có các bản sao.
@MainActor
final class Store: ObservableObject {
    @Published var book: Book {
        didSet { if book != oldValue { save() } }
    }
    @Published var message: String?
    /// Giao dịch vừa xoá, để hoàn tác.
    @Published var deleted: Transaction?

    private let url = URL.applicationSupportDirectory.appending(path: "MoneyLog.json")
    private var writable = true

    init() {
        do {
            let loaded = try Book.load(from: url, movingFrom: URL.documentsDirectory.appending(path: "MoneyLog.json"))
            book = loaded.book
            if let moved = loaded.movedTo {
                message = "Không đọc được dữ liệu cũ. File cũ được giữ lại với tên \(moved.lastPathComponent)."
            }
        } catch {
            book = Book()
            writable = false
            message = "Không đọc được dữ liệu: \(error.localizedDescription) Thay đổi sẽ không được lưu."
        }
    }

    private func save() {
        guard writable else {
            message = "Chưa lưu được vì dữ liệu cũ không đọc được. Hãy mở lại hoặc cập nhật app."
            return
        }
        do {
            try book.save(to: url)
        } catch {
            message = "Không lưu được: \(error.localizedDescription)"
        }
    }

    /// Thay toàn bộ dữ liệu (khôi phục, xóa hết). Bản đang có luôn được chép lại trước.
    func replace(with new: Book, done: String) {
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let copy = URL.documentsDirectory.appending(path: "MoneyLog.truoc-\(Int(Date().timeIntervalSince1970)).json")
                try FileManager.default.copyItem(at: url, to: copy)
            }
            try new.save(to: url)
        } catch {
            message = "Dữ liệu cũ được giữ nguyên: \(error.localizedDescription)"
            return
        }
        writable = true
        deleted = nil
        book = new
        DriveBackup.startNewFile()
        message = done
    }

    func addDueRecurring() {
        guard writable else { return }
        var next = book
        let added = next.addDueRecurring()
        guard added > 0 else { return }
        book = next
        message = "Đã thêm \(added) giao dịch định kỳ tới hạn."
    }

    func put(_ t: Transaction) {
        if let i = book.transactions.firstIndex(where: { $0.id == t.id }) {
            book.transactions[i] = t
        } else {
            book.transactions.append(t)
        }
    }

    func delete(_ t: Transaction) {
        book.transactions.removeAll { $0.id == t.id }
        deleted = t
    }

    func undoDelete() {
        if let t = deleted { put(t) }
        deleted = nil
    }

    func newDraft() -> EntryDraft {
        var draft = EntryDraft(accountID: book.entryAccountID)
        draft.categoryID = book.categories(for: .expense)[0].id
        return draft
    }
}
