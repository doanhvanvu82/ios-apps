import AuthenticationServices
import CryptoKit
import SwiftUI

/// Tự sao lưu lên thư mục MoneyLog trên Google Drive: chạy khi rời app hoặc mở lại app nếu dữ liệu đã đổi.
@MainActor
final class DriveBackup: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    /// nil = chưa kết nối.
    @Published private(set) var email = UserDefaults.standard.string(forKey: "driveEmail")
    @Published private(set) var lastBackup = UserDefaults.standard.object(forKey: "driveLastBackup") as? Date
    @Published private(set) var files: [DriveFile] = []
    @Published private(set) var busy = false
    @Published private(set) var problem: String?

    /// Dữ liệu đã đổi từ lần sao lưu trước.
    var pending: Bool {
        get { UserDefaults.standard.bool(forKey: "drivePending") }
        set { UserDefaults.standard.set(newValue, forKey: "drivePending") }
    }

    private static let fileKey = "driveFileID"
    private var access: (token: String, expires: Date)?
    private var session: ASWebAuthenticationSession?

    /// Gọi khi thay toàn bộ dữ liệu: lần sao lưu sau tạo file mới thay vì đè lên bản hôm nay.
    static func startNewFile() { UserDefaults.standard.removeObject(forKey: fileKey) }

    // MARK: Sao lưu

    func backUpIfNeeded(_ book: Book) {
        // App trống (vừa cài lại, vừa xóa hết) thì không có gì để sao lưu.
        guard email != nil, pending, !book.transactions.isEmpty else { return }
        backUp(book)
    }

    func backUp(_ book: Book) {
        guard !busy else { return }
        // Xin iOS thêm thời gian để tải xong sau khi rời app.
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        Task {
            defer { if task != .invalid { end() } }
            await run { api in
                self.pending = false
                do {
                    try await self.upload(book, api)
                } catch {
                    self.pending = true
                    throw error
                }
            }
        }
    }

    private func upload(_ book: Book, _ api: DriveAPI) async throws {
        let folder: String
        if let found = try await api.findFolder() { folder = found } else { folder = try await api.createFolder() }
        let old = DriveAPI.reusable(
            try await api.list(in: folder), id: UserDefaults.standard.string(forKey: Self.fileKey))
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "'MoneyLog' yyyy-MM-dd HH.mm'.json'"
        let id = try await api.upload(
            JSONEncoder().encode(book), count: book.transactions.count, name: name.string(from: Date()),
            folder: folder, replacing: old?.id)
        UserDefaults.standard.set(id, forKey: Self.fileKey)
        lastBackup = Date()
        UserDefaults.standard.set(lastBackup, forKey: "driveLastBackup")
        // Bản sao lưu đã xong; dọn bản cũ hoặc tải lại danh sách lỗi thì để lần sau.
        guard let all = try? await api.list(in: folder) else { return }
        let outdated = DriveAPI.outdated(all)
        for file in outdated { try? await api.trash(file.id) }
        files = all.filter { file in !outdated.contains { $0.id == file.id } }
    }

    func refresh() async {
        guard email != nil else { return }
        await run { api in
            guard let folder = try await api.findFolder() else { return self.files = [] }
            self.files = try await api.list(in: folder)
        }
    }

    func download(_ file: DriveFile) async -> Book? {
        var book: Book?
        await run { api in book = try Book.restore(try await api.download(file.id)) }
        return book
    }

    /// Mỗi lúc một việc; lỗi hiện ở `problem`.
    private func run(_ work: (DriveAPI) async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await work(DriveAPI(token: accessToken()))
            problem = nil
        } catch {
            if (error as? DriveError)?.status == 401 { access = nil }
            // Người dùng rời màn hình giữa chừng.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            problem = error.localizedDescription
        }
    }

    // MARK: Đăng nhập

    // Dùng chung OAuth client với MyDrive (client iOS không có secret). Hệ quả: hai app chung một quyền truy cập
    // trên tài khoản Google, nên ngắt kết nối ở đây không được gọi revoke, nếu không MyDrive cũng mất đăng nhập.
    private static let clientID = "205146002516-8op6ah9qpglbpnst6t3645rsdfqp0hl7.apps.googleusercontent.com"
    private static let scope = "https://www.googleapis.com/auth/drive.file"

    private struct Tokens: Decodable {
        var access_token: String
        var expires_in: Double
        var refresh_token: String?
        var scope: String?
    }

    /// true = đã kết nối; người dùng tự hủy thì không báo lỗi.
    func signIn() async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            let scheme = Self.clientID.split(separator: ".").reversed().joined(separator: ".")
            let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Self.base64URL(Data($0)) }
            var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            url.queryItems = [
                "client_id": Self.clientID, "redirect_uri": scheme + ":", "response_type": "code",
                "scope": Self.scope + " openid email", "code_challenge_method": "S256", "prompt": "select_account",
                "code_challenge": Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
            ].map { URLQueryItem(name: $0.key, value: $0.value) }
            let callback = try await authenticate(url.url!, scheme)
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
            guard let code = items?.first(where: { $0.name == "code" })?.value else {
                throw DriveError(message: "Google chưa cấp quyền cho MoneyLog.")
            }
            let tokens = try await requestTokens([
                "grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": scheme + ":",
            ])
            // Màn của Google cho bỏ chọn từng quyền.
            guard tokens.scope?.contains(Self.scope) == true, let refresh = tokens.refresh_token else {
                throw DriveError(message: "MoneyLog cần quyền Google Drive để sao lưu. Hãy đăng nhập lại và cho phép quyền này.")
            }
            struct User: Decodable { var email: String }
            var request = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!)
            request.setValue("Bearer \(tokens.access_token)", forHTTPHeaderField: "Authorization")
            let user = try JSONDecoder().decode(User.self, from: await DriveAPI.send(request))
            try Self.saveRefreshToken(refresh)
            if user.email != email { forget() }
            email = user.email
            UserDefaults.standard.set(user.email, forKey: "driveEmail")
            access = (tokens.access_token, Date().addingTimeInterval(tokens.expires_in - 60))
            pending = true
            problem = nil
            return true
        } catch ASWebAuthenticationSessionError.canceledLogin {
            return false
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    /// Các bản sao lưu trên Drive vẫn còn.
    func signOut() {
        SecItemDelete(Self.keychainItem as CFDictionary)
        forget()
        email = nil
        UserDefaults.standard.removeObject(forKey: "driveEmail")
    }

    private func forget() {
        (access, files, lastBackup, problem) = (nil, [], nil, nil)
        UserDefaults.standard.removeObject(forKey: "driveLastBackup")
        Self.startNewFile()
    }

    private func authenticate(_ url: URL, _ scheme: String) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { done in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
                if let callback {
                    done.resume(returning: callback)
                } else {
                    done.resume(throwing: error ?? ASWebAuthenticationSessionError(.canceledLogin))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            session.start()   // không mở được thì vẫn gọi về với lỗi
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    private func accessToken() async throws -> String {
        if let access, access.expires > Date() { return access.token }
        var item = Self.keychainItem
        item[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            throw DriveError(message: "Phiên Google không còn trên máy. Hãy đăng nhập lại.")
        }
        let tokens: Tokens
        do {
            tokens = try await requestTokens([
                "grant_type": "refresh_token", "refresh_token": String(decoding: data, as: UTF8.self),
            ])
        } catch let error as DriveError where error.status == 400 || error.status == 401 {
            throw DriveError(message: "Phiên Google đã hết hạn. Hãy đăng nhập lại.")
        }
        access = (tokens.access_token, Date().addingTimeInterval(tokens.expires_in - 60))
        return tokens.access_token
    }

    private func requestTokens(_ fields: [String: String]) async throws -> Tokens {
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "client_id", value: Self.clientID)]
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Trong form, "+" nghĩa là dấu cách mà URLComponents không mã hóa nó.
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        return try JSONDecoder().decode(Tokens.self, from: await DriveAPI.send(request))
    }

    private static let keychainItem: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "vn.vudv.moneylog", kSecAttrAccount as String: "google",
    ]

    private static func saveRefreshToken(_ token: String) throws {
        SecItemDelete(keychainItem as CFDictionary)
        var item = keychainItem
        item[kSecValueData as String] = Data(token.utf8)
        // Sao lưu có thể chạy ngay sau khi khóa máy.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw DriveError(message: "Không lưu được phiên Google trên máy (\(status)).") }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct DriveView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var drive: DriveBackup
    @State private var restoring: Book?

    var body: some View {
        List {
            Group {
                if let email = drive.email { connected(email) } else { intro }
            }
            .listRowBackground(Theme.card)
            .listRowSeparatorTint(Theme.border)
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .screen()
        .navigationTitle("Google Drive")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if drive.busy { ProgressView() } }
        .task { await drive.refresh() }
        .restoreAlert($restoring)
    }

    private var intro: some View {
        Section {
            signInButton("Đăng nhập Google")
            problemRow
        } footer: {
            Text("Dữ liệu tự được sao lưu vào thư mục MoneyLog trên Google Drive của bạn mỗi khi rời app. MoneyLog chỉ thấy các file do app tạo. Màn đăng nhập có thể ghi tên MyDrive vì hai app dùng chung phần đăng nhập.")
                .foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder private func connected(_ email: String) -> some View {
        Section {
            LabeledContent("Tài khoản", value: email)
            LabeledContent("Lần gần nhất", value: drive.lastBackup.map(text) ?? "Chưa có")
            problemRow
            if drive.problem != nil { signInButton("Đăng nhập lại") }
            Button { drive.backUp(store.book) } label: {
                Label("Sao lưu ngay", systemImage: "arrow.up.circle").frame(minHeight: 44)
            }
            .foregroundStyle(Theme.brand)
            .disabled(drive.busy)
        } footer: {
            Text("Tự sao lưu khi rời app nếu có thay đổi. Mỗi ngày một bản, giữ \(DriveAPI.keep) bản mới nhất.")
                .foregroundStyle(Theme.muted)
        }
        if !drive.files.isEmpty {
            Section("Khôi phục từ bản sao lưu") {
                ForEach(drive.files) { file in
                    Button { Task { restoring = await drive.download(file) } } label: {
                        HStack {
                            Text(text(file.modifiedTime))
                            Spacer()
                            Text("\(file.count) giao dịch").foregroundStyle(Theme.muted)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(drive.busy)
                }
            }
        }
        Section {
            Button(role: .destructive) { drive.signOut() } label: {
                Text("Ngắt kết nối").foregroundStyle(Theme.expense).frame(minHeight: 44)
            }
            .disabled(drive.busy)
        } footer: {
            Text("Các bản sao lưu trên Google Drive vẫn được giữ.").foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder private var problemRow: some View {
        if let problem = drive.problem {
            Label(problem, systemImage: "exclamationmark.circle.fill").font(.subheadline).foregroundStyle(Theme.expense)
        }
    }

    private func signInButton(_ title: String) -> some View {
        Button {
            Task {
                guard await drive.signIn() else { return }
                if store.book.transactions.isEmpty { await drive.refresh() } else { drive.backUp(store.book) }
            }
        } label: {
            Label(title, systemImage: "person.crop.circle").frame(minHeight: 44)
        }
        .foregroundStyle(Theme.brand)
        .disabled(drive.busy)
    }

    private func text(_ date: Date) -> String {
        date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().hour().minute().locale(Locale(identifier: "vi_VN")))
    }
}

/// Hỏi trước khi thay dữ liệu, dùng cho cả khôi phục từ file và từ Google Drive.
private struct RestoreAlert: ViewModifier {
    @EnvironmentObject private var store: Store
    @Binding var restoring: Book?

    func body(content: Content) -> some View {
        content.alert("Khôi phục dữ liệu?", isPresented: Binding(
            get: { restoring != nil }, set: { if !$0 { restoring = nil } }), presenting: restoring
        ) { new in
            Button("Thay dữ liệu", role: .destructive) { store.replace(with: new, done: "Đã khôi phục dữ liệu.") }
            Button("Hủy", role: .cancel) {}
        } message: { new in
            Text("Bản sao lưu có \(new.transactions.count) giao dịch, \(new.accounts.count) tài khoản. Dữ liệu đang có (\(store.book.transactions.count) giao dịch) sẽ bị thay; một bản sao được giữ trong app Tệp › MoneyLog.")
        }
    }
}

extension View {
    func restoreAlert(_ restoring: Binding<Book?>) -> some View { modifier(RestoreAlert(restoring: restoring)) }
}
