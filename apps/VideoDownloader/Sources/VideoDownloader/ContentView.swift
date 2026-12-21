import Foundation

#if os(iOS) || os(macOS)
import SwiftUI
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

// MARK: - iOS 15 Compatibility Helpers
extension Color {
    /// Backward-compatible gradient for iOS 15+
    func gradientCompat(_ colors: [Color] = []) -> LinearGradient {
        if #available(iOS 16.0, *) {
            // iOS 16+ uses built-in .gradient
            return LinearGradient(colors: [self], startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            // iOS 15 fallback
            return LinearGradient(colors: [self, self.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
    
    static var blueGradientCompat: LinearGradient {
        LinearGradient(colors: [.blue, .blue.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    
    static var grayGradientCompat: LinearGradient {
        LinearGradient(colors: [.gray, .gray.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension View {
    /// Backward-compatible NavigationStack/NavigationView
    @ViewBuilder
    func navigationStackCompat<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if #available(iOS 16.0, *) {
            NavigationStack(root: content)
        } else {
            NavigationView(content: content)
        }
    }
    
    /// Backward-compatible scrollContentBackground
    @ViewBuilder
    func scrollContentBackgroundCompat(_ visibility: Visibility) -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(visibility)
        } else {
            self
        }
    }
    
    @ViewBuilder
    func scrollDismissesKeyboardCompat() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.immediately)
        } else {
            self
        }
    }

    /// Backward-compatible contentTransition for numeric text
    @ViewBuilder
    func numericTextTransitionCompat() -> some View {
        if #available(iOS 16.0, *) {
            self.contentTransition(.numericText())
        } else {
            self
        }
    }
    
    /// Backward-compatible symbolEffect pulse
    @ViewBuilder
    func pulseEffectCompat(isActive: Bool = true) -> some View {
        if #available(iOS 17.0, *) {
            // Use symbolEffect only on iOS 17+
            if isActive {
                self.symbolEffect(.pulse, options: .repeating, isActive: true)
            } else {
                self.symbolEffect(.pulse, isActive: false)
            }
        } else {
            // iOS 15/16 fallback: simple scale animation
            self.scaleEffect(isActive ? 1.1 : 1.0)
                .animation(.easeInOut(duration: 1).repeatForever(autoreverses: true), value: isActive)
        }
    }
}

private struct VerificationRequest: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ContentView: View {
    @StateObject private var downloadManager = DownloadManager.shared
    @State private var inputURL = ""
    @State private var showURLImport = false
    @State private var showVersion = false
    @State private var showLog = false
    @State private var verificationRequest: VerificationRequest?
    @Environment(\.scenePhase) private var scenePhase
    
    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    var body: some View {
        navigationStackCompat {
            ZStack {
                // Background
                Color(.systemGroupedBackground)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    // URL Input Card
                    URLInputCard(inputURL: $inputURL, onDownload: startDownload)

                    // Error banner
                    if let banner = downloadManager.lastErrorBanner {
                        ErrorBanner(message: banner) {
                            withAnimation { downloadManager.lastErrorBanner = nil }
                        } onShowLog: {
                            showLog = true
                        }
                    }

                    // Downloads List — chạm/cuộn danh sách thì ẩn bàn phím
                    DownloadsListView(downloadManager: downloadManager)
                        .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
                        .scrollDismissesKeyboardCompat()
                }
            }
            .navigationTitle("VideoDownloader")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showLog = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "exclamationmark.bubble")
                                .font(.system(size: 18, weight: .medium))
                            if !downloadManager.errors.isEmpty {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 3, y: -2)
                            }
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showURLImport = true
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 18, weight: .medium))
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showVersion = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 18, weight: .medium))
                    }
                }
            }
            .sheet(isPresented: $showURLImport) {
                ImportFromClipboardView()
            }
            .sheet(isPresented: $showVersion) {
                VersionView(appVersion: appVersion)
            }
            .sheet(isPresented: $showLog) {
                LogView(downloadManager: downloadManager)
            }
            .sheet(item: $verificationRequest, onDismiss: {
                // Đóng sheet mà không bấm "thử lại" → bỏ item đang chờ xác minh
                if downloadManager.pendingVerificationURL != nil {
                    downloadManager.cancelVerification()
                }
            }) { request in
                BrowserVerificationSheet(url: request.url) {
                    downloadManager.retryAfterVerification()
                }
            }
            .onChange(of: scenePhase) { phase in
                // Quay lại app → quét lại đĩa (file có thể bị xoá ở ngoài / Files app)
                if phase == .active {
                    downloadManager.refreshDownloadedFiles()
                }
            }
            .onChange(of: downloadManager.pendingVerificationURL) { url in
                // Có trang cần xác minh → mở browser ngay để người dùng qua challenge
                verificationRequest = url.map(VerificationRequest.init(url:))
            }        }
    }

    /// Resign mọi first responder, không chỉ ô nhập: webview trích xuất nằm trong cửa sổ,
    /// trang web trong đó có thể giữ focus và làm bàn phím hiện.
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func startDownload() {
        dismissKeyboard()
        let urlString = inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlString),
              url.scheme != nil,
              url.host != nil else { return }

        Task {
            await downloadManager.addDownloadWithExtraction(url: url)
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            inputURL = ""
        }
    }
}

/// Banner lỗi gần nhất
struct ErrorBanner: View {
    let message: String
    let onDismiss: () -> Void
    let onShowLog: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Tải thất bại")
                    .font(.caption.weight(.semibold))
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Xem log", action: onShowLog)
                .font(.caption.weight(.semibold))
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.orange.opacity(0.12))
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

/// URL Input Card với thiết kế hiện đại
struct URLInputCard: View {
    @Binding var inputURL: String
    let onDownload: () -> Void
    @FocusState private var isFocused: Bool

    var isValidURL: Bool {
        let trimmed = inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return false }
        return url.scheme != nil && url.host != nil
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                // Icon
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.blueGradientCompat)
                        .frame(width: 44, height: 44)

                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Dán link video")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text("Hỗ trợ YouTube, TikTok, Facebook, Twitter...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            HStack(spacing: 8) {
                TextField("https://...", text: $inputURL)
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(isFocused ? Color.blue : Color.clear, lineWidth: 2)
                    )
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .focused($isFocused)
                    .submitLabel(.go)
                    .onSubmit { if isValidURL { onDownload() } }

                Button(action: onDownload) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isValidURL ? Color.blueGradientCompat : Color.grayGradientCompat)
                            .frame(width: 56, height: 44)

                        Image(systemName: "arrow.down")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .disabled(!isValidURL)
                .buttonStyle(.plain)
                .animation(.easeInOut(duration: 0.15), value: isValidURL)
            }

            if !inputURL.isEmpty && !isValidURL {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                    Text("Link không hợp lệ")
                        .font(.caption)
                    Spacer()
                }
                .foregroundStyle(.orange)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 2)
        )
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }
}

/// List gồm 2 phần: Đang tải + Đã tải
struct DownloadsListView: View {
    @ObservedObject var downloadManager: DownloadManager

    var body: some View {
        List {
            // --- Đang tải ---
            if !downloadManager.downloads.isEmpty {
                Section {
                    ForEach(downloadManager.downloads) { download in
                        ActiveDownloadRow(download: download)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    SectionHeader(
                        title: "Đang tải",
                        count: downloadManager.downloads.count,
                        tint: .blue
                    )
                }
            }

            // --- Đã tải (quét từ đĩa) ---
            Section {
                if downloadManager.downloadedFiles.isEmpty {
                    EmptyDownloadedHint()
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(downloadManager.downloadedFiles) { file in
                        DownloadedFileRow(file: file) {
                            downloadManager.deleteDownloadedFile(file)
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .onDelete { indexSet in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            downloadManager.deleteDownloadedFiles(at: indexSet)
                        }
                    }
                }
            } header: {
                SectionHeader(
                    title: "Đã tải",
                    count: downloadManager.downloadedFiles.count,
                    tint: .green
                )
            }
        }
        .listStyle(.plain)
        .scrollContentBackgroundCompat(.hidden)
        .refreshable {
            downloadManager.refreshDownloadedFiles()
        }
    }
}

struct SectionHeader: View {
    let title: String
    let count: Int
    let tint: Color

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer()
            Text("\(count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color(.secondarySystemGroupedBackground)))
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }
}

struct EmptyDownloadedHint: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text("Chưa có video nào trong máy. Dán link phía trên để tải.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Row cho video đã tải (file thật trên đĩa)
struct DownloadedFileRow: View {
    let file: DownloadedFile
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.green.opacity(0.15))
                    .frame(width: 56, height: 56)

                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.green)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(file.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                Text("\(formatBytes(file.size)) • \(formatDate(file.createdAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            VideoFileActions.open(file.url)
        }
        .contextMenu {
            Button {
                VideoFileActions.open(file.url)
            } label: {
                Label("Mở video", systemImage: "play.fill")
            }

            Button {
                VideoFileActions.share(file.url)
            } label: {
                Label("Chia sẻ", systemImage: "square.and.arrow.up")
            }

            Button(role: .destructive, action: onDelete) {
                Label("Xoá", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive, action: onDelete) {
                Label("Xoá", systemImage: "trash")
            }
            .tint(.red)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                VideoFileActions.share(file.url)
            } label: {
                Label("Chia sẻ", systemImage: "square.and.arrow.up")
            }
            .tint(.blue)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// Row cho item đang tải
struct ActiveDownloadRow: View {
    @ObservedObject var download: DownloadItem

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(backgroundColorForStatus)
                        .frame(width: 56, height: 56)

                    statusIcon
                        .font(.system(size: 24))
                        .foregroundStyle(iconColorForStatus)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(displayTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(.primary)

                    Text(displaySubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    DownloadManager.shared.cancelDownload(id: download.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 1)
            )

            // Progress bar
            if download.status == .downloading {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(.tertiarySystemFill))
                            .frame(height: 6)

                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.blueGradientCompat)
                            .frame(width: geo.size.width * max(0, min(1, download.progress)), height: 6)
                            .animation(.linear(duration: 0.2), value: download.progress)
                    }
                }
                .frame(height: 6)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    private var displayTitle: String {
        download.title.isEmpty ? (download.originalURL.host ?? "Video") : download.title
    }

    private var displaySubtitle: String {
        if download.isWaitingVerification {
            return "Cần mở trang để xác minh Cloudflare"
        }
        switch download.status {
        case .pending:
            return "Đang chờ..."
        case .extracting:
            return "Đang phân tích link..."
        case .downloading:
            // HLS không biết tổng dung lượng trước: chỉ hiện phần đã tải
            if download.fileSize == download.downloadedBytes || download.fileSize == 0 {
                return "\(Int(download.progress * 100))% • \(formatBytes(download.downloadedBytes))"
            }
            return "\(Int(download.progress * 100))% • \(formatBytes(download.downloadedBytes))/\(formatBytes(download.fileSize))"
        case .completed:
            return "Hoàn tất"
        case .failed(let error):
            return "Lỗi: \(error)"
        }
    }

    private var backgroundColorForStatus: Color {
        if download.isWaitingVerification { return Color.orange.opacity(0.15) }
        switch download.status {
        case .pending: return Color.orange.opacity(0.15)
        case .extracting: return Color.purple.opacity(0.15)
        case .downloading: return Color.blue.opacity(0.15)
        case .completed: return Color.green.opacity(0.15)
        case .failed: return Color.red.opacity(0.15)
        }
    }

    private var iconColorForStatus: Color {
        if download.isWaitingVerification { return .orange }
        switch download.status {
        case .pending: return .orange
        case .extracting: return .purple
        case .downloading: return .blue
        case .completed: return .green
        case .failed: return .red
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        if download.isWaitingVerification {
            Image(systemName: "hand.raised.fill")
        } else {
        switch download.status {
        case .pending:
            Image(systemName: "clock.fill")
        case .extracting:
            Image(systemName: "magnifyingglass.circle.fill")
                .pulseEffectCompat()
        case .downloading:
            Image(systemName: "arrow.down.circle.fill")
                .pulseEffectCompat()
        case .completed:
            Image(systemName: "checkmark.circle.fill")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
        }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

/// Sheet log lỗi
struct LogView: View {
    @ObservedObject var downloadManager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        navigationStackCompat {
            Group {
                if downloadManager.errors.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 48))
                            .foregroundStyle(.green)
                        Text("Không có lỗi nào trong phiên này")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(downloadManager.errors) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(item.date, style: .time)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                                Text(item.message)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Text(item.sourceURL)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Log lỗi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if !downloadManager.errors.isEmpty {
                        Button("Xoá hết", role: .destructive) {
                            downloadManager.clearErrors()
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

struct VersionView: View {
    let appVersion: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 60))
                .foregroundStyle(Color.blueGradientCompat)

            Text("VideoDownloader")
                .font(.title.bold())

            Text("Version \(appVersion)")
                .font(.headline)
                .foregroundStyle(.secondary)

            Text("Tải video từ TikTok, Twitter, Facebook, Instagram...")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Spacer()

            Button("Đóng") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

/// Import từ Clipboard
struct ImportFromClipboardView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var clipboardURL = ""
    @State private var isValid = false

    var body: some View {
        navigationStackCompat {
            VStack(spacing: 24) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(Color.blueGradientCompat.opacity(0.15))
                        .frame(width: 100, height: 100)

                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 44))
                        .foregroundStyle(Color.blueGradientCompat)
                }

                VStack(spacing: 8) {
                    Text("Import từ Clipboard")
                        .font(.title2.bold())

                    Text("URL video đã copy sẽ tự động hiện ra.\nNhấn \"Tải\" để bắt đầu.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if !clipboardURL.isEmpty {
                    VStack(spacing: 16) {
                        // URL Display
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(isValid ? .green : .orange)
                                Text(isValid ? "Link hợp lệ" : "Link có thể không hợp lệ")
                                    .font(.caption)
                                    .foregroundStyle(isValid ? .green : .orange)
                            }

                            Text(clipboardURL)
                                .font(.system(.body, design: .monospaced))
                                .padding()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.secondarySystemGroupedBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }

                        Button(action: {
                            if let url = URL(string: clipboardURL) {
                                DownloadManager.shared.addDownload(url: url)
                            }
                            dismiss()
                        }) {
                            Text("Tải video này")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(isValid ? Color.blueGradientCompat : Color.grayGradientCompat)
                                )
                                .foregroundStyle(.white)
                        }
                        .disabled(!isValid)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    ProgressView("Đang đọc clipboard...")
                        .padding()
                }

                Spacer()
                Spacer()
            }
            .padding()
            .navigationTitle("Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
            .onAppear {
                clipboardURL = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                isValid = validateURL(clipboardURL)
            }
        }
    }

    private func validateURL(_ string: String) -> Bool {
        guard let url = URL(string: string) else { return false }
        return url.scheme != nil && url.host != nil
    }
}
#else
// Linux stub - empty file for build
import Foundation

/// Stub for non-iOS builds
struct ContentView {
    // Empty - Linux build only
}
#endif
