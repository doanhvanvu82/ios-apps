import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var lock: AppLock
    @EnvironmentObject private var drive: DriveBackup
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    @AppStorage("reminderOn") private var reminderOn = false
    @AppStorage("reminderMinutes") private var reminderMinutes = 21 * 60
    @State private var editsBudget = false
    @State private var picksBackup = false
    @State private var picked: URL?
    @State private var restoring: Book?
    @State private var confirmsErase = false

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section("Ghi chép") {
                        NavigationLink { CategoriesView() } label: { row("square.grid.2x2.fill", 3, "Danh mục") }
                        NavigationLink { RecurringView() } label: { row("repeat", 1, "Giao dịch định kỳ") }
                        Button { editsBudget = true } label: {
                            LabeledContent {
                                Text(store.book.monthlyBudget.map(Money.text) ?? "Chưa đặt")
                            } label: {
                                row("target", 0, "Ngân sách tháng")
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    Section("Ứng dụng") {
                        Picker(selection: $appearance) {
                            ForEach(Appearance.allCases, id: \.self) { Text($0.name) }
                        } label: {
                            row("circle.lefthalf.filled", 7, "Giao diện")
                        }
                        Toggle(isOn: Binding(get: { lock.enabled }, set: setLock)) {
                            row("faceid", 10, "Khóa app")
                        }
                        Toggle(isOn: Binding(get: { reminderOn }, set: setReminder)) {
                            row("bell.fill", 2, "Nhắc ghi chép")
                        }
                        if reminderOn {
                            DatePicker("Giờ nhắc mỗi ngày", selection: reminderTime, displayedComponents: .hourAndMinute)
                                .frame(minHeight: 44)
                        }
                    }
                    Section {
                        NavigationLink { DriveView() } label: {
                            LabeledContent {
                                Text(drive.problem != nil ? "Có lỗi" : drive.email == nil ? "Tắt" : "Bật")
                            } label: {
                                row("externaldrive.fill.badge.icloud", 1, "Sao lưu Google Drive")
                            }
                        }
                        ShareLink(item: BackupFile(book: store.book), preview: SharePreview("MoneyLog.json")) {
                            row("square.and.arrow.up", 4, "Sao lưu ra file")
                        }
                        Button { picksBackup = true } label: { row("arrow.counterclockwise", 6, "Khôi phục từ file") }
                        ShareLink(item: CSVFile(book: store.book), preview: SharePreview("MoneyLog.csv")) {
                            row("tablecells", 5, "Xuất CSV (Excel)")
                        }
                        Button(role: .destructive) { confirmsErase = true } label: {
                            row("trash.fill", 9, "Xóa toàn bộ dữ liệu").foregroundStyle(Theme.expense)
                        }
                    } header: {
                        Text("Dữ liệu")
                    } footer: {
                        Text("Dữ liệu nằm trên máy này và mất khi gỡ app. Hãy bật sao lưu Google Drive, hoặc tự lưu file ra iCloud Drive.")
                            .foregroundStyle(Theme.muted)
                    }
                    Section {
                        LabeledContent("Phiên bản", value: version)
                    }
                }
                .listRowBackground(Theme.card)
                .listRowSeparatorTint(Theme.border)
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .screen()
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: appearance) { Appearance.apply() }
            .budgetEditor(isPresented: $editsBudget)
            .sheet(isPresented: $picksBackup, onDismiss: readBackup) {
                BackupPicker { url in
                    picked = url
                    // iOS có thể tự đóng bảng chọn trước khi trả file: lúc đó onDismiss đã chạy xong với picked = nil.
                    if picksBackup { picksBackup = false } else { readBackup() }
                }
                .ignoresSafeArea()
            }
            .restoreAlert($restoring)
            .alert("Xóa toàn bộ dữ liệu?", isPresented: $confirmsErase) {
                Button("Xóa hết", role: .destructive) { store.replace(with: Book(), done: "Đã xóa toàn bộ dữ liệu.") }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Xóa giao dịch, tài khoản, danh mục, định kỳ và ngân sách. Một bản sao được giữ trong app Tệp › MoneyLog.")
            }
        }
    }

    private func row(_ symbol: String, _ color: Int, _ title: String) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, tint: Theme.palette[color], size: 32)
            Text(title).foregroundStyle(Theme.text)
        }
        .frame(minHeight: 44)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))"
    }

    // MARK: Khóa, nhắc

    private func setLock(_ on: Bool) {
        Task {
            if let problem = await lock.setEnabled(on) { store.message = problem }
        }
    }

    private func setReminder(_ on: Bool) {
        guard on else {
            reminderOn = false
            return Reminder.cancel()
        }
        schedule(reminderMinutes)
    }

    private func schedule(_ minutes: Int) {
        Task {
            do {
                reminderOn = try await Reminder.schedule(minutes: minutes)
                if !reminderOn { store.message = "Hãy cho phép thông báo trong Cài đặt iOS › MoneyLog rồi bật lại." }
            } catch {
                reminderOn = false
                store.message = "Không đặt được nhắc: \(error.localizedDescription)"
            }
        }
    }

    private var reminderTime: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: reminderMinutes / 60, minute: reminderMinutes % 60, second: 0, of: Date()) ?? Date() },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                reminderMinutes = c.hour! * 60 + c.minute!
                schedule(reminderMinutes)
            })
    }

    // MARK: Khôi phục

    private func readBackup() {
        guard let url = picked else { return }
        picked = nil
        do {
            restoring = try Book.restore(Data(contentsOf: url))
        } catch {
            store.message = error.localizedDescription
        }
    }
}

private struct BackupFile: Transferable {
    let book: Book

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { try JSONEncoder().encode($0.book) }
            .suggestedFileName("MoneyLog.json")
    }
}

private struct CSVFile: Transferable {
    let book: Book

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data($0.book.csv().utf8) }
            .suggestedFileName("MoneyLog.csv")
    }
}

/// `.fileImporter` mở tại chỗ nên trả rỗng với app cài ngoài App Store (xem AGENTS.md); phải dùng `asCopy: true`.
private struct BackupPicker: UIViewControllerRepresentable {
    let onDone: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDone: (URL?) -> Void
        init(onDone: @escaping (URL?) -> Void) { self.onDone = onDone }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onDone(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onDone(nil) }
    }
}

// MARK: - Danh mục

private struct CategoriesView: View {
    @EnvironmentObject private var store: Store
    @State private var kind = Kind.expense
    @State private var editing: Category?

    var body: some View {
        List {
            Picker("Loại", selection: $kind) {
                Text(Kind.expense.name).tag(Kind.expense)
                Text(Kind.income.name).tag(Kind.income)
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            Section {
                ForEach(store.book.categories.filter { $0.kind == kind }) { category in
                    Button { editing = category } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: category.symbol, tint: category.tint)
                            Text(category.name).font(.body.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.muted)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 48)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("Mục \"Khác\" luôn có sẵn nên không nằm trong danh sách này.").foregroundStyle(Theme.muted)
            }
            .listRowBackground(Theme.card)
            .listRowSeparatorTint(Theme.border)
        }
        .screen()
        .navigationTitle("Danh mục")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Thêm danh mục", systemImage: "plus") {
                editing = Category(name: "", symbol: CategoryEditor.symbols[0], color: 0, kind: kind)
            }
        }
        .sheet(item: $editing) { CategoryEditor(category: $0) }
    }
}

private struct CategoryEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var category: Category
    @State private var confirmsDelete = false

    static let symbols = [
        "fork.knife", "cup.and.saucer.fill", "cart.fill", "bag.fill", "basket.fill", "car.fill", "bus.fill",
        "bicycle", "fuelpump.fill", "airplane", "house.fill", "bed.double.fill", "bolt.fill", "drop.fill",
        "flame.fill", "wifi", "phone.fill", "tv.fill", "gamecontroller.fill", "film.fill", "music.note",
        "book.fill", "graduationcap.fill", "cross.case.fill", "pills.fill", "heart.fill", "dumbbell.fill",
        "sparkles", "tshirt.fill", "scissors", "gift.fill", "pawprint.fill", "leaf.fill",
        "figure.and.child.holdinghands", "wrench.and.screwdriver.fill", "doc.text.fill", "creditcard.fill",
        "banknote.fill", "chart.line.uptrend.xyaxis", "briefcase.fill", "star.fill", "tag.fill",
    ]

    private var exists: Bool { store.book.categories.contains { $0.id == category.id } }
    private var name: String { category.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        HStack(spacing: 12) {
                            IconTile(symbol: category.symbol, tint: category.tint, size: 48)
                            TextField("Tên danh mục", text: $category.name).font(.title3)
                        }
                    }
                    Section("Màu") { colors }
                    Section("Biểu tượng") {
                        SymbolPicker(symbols: Self.symbols, selection: $category.symbol, tint: category.tint)
                    }
                    if exists {
                        Button("Xóa danh mục", role: .destructive) { confirmsDelete = true }
                    }
                }
                .listRowBackground(Theme.card)
            }
            .screen()
            .navigationTitle(exists ? "Sửa danh mục" : "Danh mục mới")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Lưu", action: save).disabled(name.isEmpty) }
            }
            .alert("Xóa danh mục này?", isPresented: $confirmsDelete) {
                Button("Xóa danh mục", role: .destructive) {
                    store.book.deleteCategory(category.id)
                    dismiss()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("\(store.book.transactions.filter { $0.categoryID == category.id }.count) giao dịch thuộc danh mục này sẽ chuyển sang \"Khác\".")
            }
        }
        .tint(Theme.brand)
    }

    private var colors: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 8) {
            ForEach(Theme.palette.indices, id: \.self) { i in
                Button { category.color = i } label: {
                    Circle()
                        .fill(Theme.palette[i])
                        .frame(width: 32, height: 32)
                        .frame(width: 44, height: 44)
                        .overlay(Circle().strokeBorder(category.color == i ? Theme.palette[i] : .clear, lineWidth: 2))
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Màu \(i + 1)")
                .accessibilityAddTraits(category.color == i ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
    }

    private func save() {
        category.name = name
        if let i = store.book.categories.firstIndex(where: { $0.id == category.id }) {
            store.book.categories[i] = category
        } else {
            store.book.categories.append(category)
        }
        dismiss()
    }
}

// MARK: - Định kỳ

private struct RecurringView: View {
    @EnvironmentObject private var store: Store
    @State private var editing: Recurring?

    var body: some View {
        List {
            if store.book.recurring.isEmpty {
                ContentUnavailableView {
                    Label("Chưa có giao dịch định kỳ", systemImage: "repeat")
                } description: {
                    Text("Tiền nhà, lương, gói cước… tự được ghi hằng tuần hoặc hằng tháng.")
                } actions: {
                    Button(action: add) {
                        Text("Thêm lịch định kỳ")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24)
                            .frame(minHeight: 48)
                            .background(Theme.action, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(store.book.recurring) { rule in
                        let category = store.book.category(rule.template.categoryID)
                        Button { editing = rule } label: {
                            HStack(spacing: 12) {
                                IconTile(symbol: category.symbol, tint: category.tint)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(store.book.title(rule.template)).font(.body.weight(.medium)).lineLimit(2)
                                    Text("\(rule.every.name) · lần tới \(Span.day.title(DateInterval(start: rule.nextDate, duration: 1)))")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(Money.text(rule.template.actual)).font(.money(.body)).lineLimit(1).minimumScaleFactor(0.7)
                                    .layoutPriority(1)
                            }
                            .frame(minHeight: 48)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { store.book.recurring.remove(atOffsets: $0) }
                } footer: {
                    Text("Tới ngày, khoản mới được thêm khi bạn mở app. Xóa ở đây không xóa các khoản đã ghi.")
                        .foregroundStyle(Theme.muted)
                }
                .listRowBackground(Theme.card)
            }
        }
        .screen()
        .navigationTitle("Giao dịch định kỳ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Thêm lịch định kỳ", systemImage: "plus", action: add) }
        // Lịch có thể bắt đầu hôm nay hoặc trước đó: ghi ngay, sau khi sheet đóng để thông báo hiện được.
        .sheet(item: $editing, onDismiss: store.addDueRecurring) { EntryView(rule: $0) }
    }

    private func add() {
        editing = Recurring(every: .month, template: store.newDraft().transaction, nextIndex: 0)
    }
}
