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

struct ContentView: View {
    @StateObject private var downloadManager = DownloadManager.shared
    @State private var inputURL = ""
    @State private var showURLImport = false
    @State private var showClearAlert = false
    @State private var showVersion = false
    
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

                    // Downloads List
                    if downloadManager.downloads.isEmpty {
                        EmptyStateView()
                    } else {
                        DownloadsListView(downloadManager: downloadManager)
                    }
                }
            }
            .navigationTitle("VideoDownloader")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if !downloadManager.downloads.isEmpty {
                        Button(role: .destructive) {
                            showClearAlert = true
                        } label: {
                            Label("Xoá hoàn tất", systemImage: "trash")
                                .labelStyle(.iconOnly)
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
                    
                    Button("Đóng") { showVersion = false }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            }
            .alert("Xoá các video đã tải xong?", isPresented: $showClearAlert) {
                Button("Huỷ", role: .cancel) {}
                Button("Xoá", role: .destructive) {
                    downloadManager.clearCompleted()
                }
            } message: {
                Text("Chỉ xoá video đã tải hoàn tất. Video đang tải sẽ không bị ảnh hưởng.")
            }
        }
    }

    private func startDownload() {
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

/// Empty State đẹp mắt
struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color.blueGradientCompat.opacity(0.15))
                    .frame(width: 100, height: 100)

                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 48))
                    .foregroundStyle(Color.blueGradientCompat)
            }

            VStack(spacing: 8) {
                Text("Chưa có video nào")
                    .font(.title2.bold())

                Text("Dán link vào ô trên hoặc chia sẻ video\n từ Safari, YouTube, TikTok...")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
    }
}

/// Downloads List
struct DownloadsListView: View {
    @ObservedObject var downloadManager: DownloadManager

    var body: some View {
        List {
            Section {
                ForEach(downloadManager.downloads) { download in
                    DownloadRow(download: download)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .onDelete { indexSet in
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        downloadManager.removeDownloads(at: indexSet)
                    }
                }
            } header: {
                HStack {
                    Text("Đang tải / Đã tải")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(downloadManager.downloads.count)")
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
        .listStyle(.plain)
        .scrollContentBackgroundCompat(.hidden)
    }
}

/// Row download với thiết kế card đẹp
struct DownloadRow: View {
    @ObservedObject var download: DownloadItem
    @State private var showContextMenu = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Thumbnail / Icon
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(backgroundColorForStatus)
                        .frame(width: 56, height: 56)

                    statusIcon
                        .font(.system(size: 24))
                        .foregroundStyle(iconColorForStatus)
                }

                // Info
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

                // Progress / Actions
                trailingView
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 1)
            )

            // Progress bar
            if download.progress > 0 && download.progress < 1 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(.tertiarySystemFill))
                            .frame(height: 6)

                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.blueGradientCompat)
                            .frame(width: geo.size.width * download.progress, height: 6)
                            .animation(.linear(duration: 0.2), value: download.progress)
                    }
                }
                .frame(height: 6)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }

            // File size info when completed
            if download.status == .completed, download.fileSize > 0 {
                HStack {
                    Spacer()
                    Text(formatBytes(download.fileSize))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .contextMenu {
            contextMenuItems
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    DownloadManager.shared.removeDownload(id: download.id)
                }
            } label: {
                Label("Xoá", systemImage: "trash")
            }
            .tint(.red)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if download.status == .completed {
                Button {
                    download.shareFile()
                } label: {
                    Label("Chia sẻ", systemImage: "square.and.arrow.up")
                }
                .tint(.blue)
            }
        }
    }

    private var displayTitle: String {
        download.title.isEmpty ? (download.originalURL.host ?? "Video") : download.title
    }

    private var displaySubtitle: String {
        switch download.status {
        case .pending:
            return "Đang chờ..."
        case .extracting:
            return "Đang phân tích link..."
        case .downloading:
            return "\(Int(download.progress * 100))% • \(formatBytes(download.downloadedBytes))/\(formatBytes(download.fileSize))"
        case .completed:
            return "Hoàn tất • \(formatBytes(download.fileSize))"
        case .failed(let error):
            return "Lỗi: \(error)"
        }
    }

    private var backgroundColorForStatus: Color {
        switch download.status {
        case .pending: return Color.orange.opacity(0.15)
        case .extracting: return Color.purple.opacity(0.15)
        case .downloading: return Color.blue.opacity(0.15)
        case .completed: return Color.green.opacity(0.15)
        case .failed: return Color.red.opacity(0.15)
        }
    }

    private var iconColorForStatus: Color {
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

    @ViewBuilder
    private var trailingView: some View {
        switch download.status {
        case .pending:
            ProgressView()
                .scaleEffect(0.8)
        case .extracting:
            ProgressView()
                .scaleEffect(0.8)
        case .downloading:
            Text("\(Int(download.progress * 100))%")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(.blue)
                .numericTextTransitionCompat()
                .animation(.easeInOut(duration: 0.2), value: download.progress)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if download.status == .completed {
            Button {
                download.openFile()
            } label: {
                Label("Mở video", systemImage: "play.fill")
            }

            Button {
                download.shareFile()
            } label: {
                Label("Chia sẻ", systemImage: "square.and.arrow.up")
            }
        }

        Button(role: .destructive) {
            DownloadManager.shared.removeDownload(id: download.id)
        } label: {
            Label(download.status == .completed ? "Xoá" : "Huỷ tải", systemImage: "trash")
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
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
                            DownloadManager.shared.addDownload(url: URL(string: clipboardURL)!)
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
