import SwiftUI

/// Danh sách giao dịch nhóm theo ngày: sửa, nhân bản, xóa có hoàn tác.
/// Dùng ở Trang chủ, tìm kiếm, chi tiết danh mục và chi tiết tài khoản.
struct TransactionList<Header: View>: View {
    @EnvironmentObject private var store: Store
    let items: [Transaction]
    @Binding var draft: EntryDraft?
    var emptyTitle = "Chưa có giao dịch"
    var emptyHint = ""
    @ViewBuilder var header: () -> Header

    private var days: [(day: Date, items: [Transaction])] {
        Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
            .map { (day: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.day > $1.day }
    }

    var body: some View {
        List {
            header()
            if items.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: "tray", description: Text(emptyHint))
                    .listRowBackground(Color.clear)
            }
            ForEach(days, id: \.day) { day, items in
                Section {
                    ForEach(items) { row($0) }
                } header: {
                    HStack {
                        Text(title(day)).font(.subheadline.weight(.semibold))
                        Spacer()
                        if let net = net(items) {
                            Text((net > 0 ? "+" : "") + Money.text(net)).font(.subheadline.monospacedDigit())
                        }
                    }
                    .lineLimit(1)
                    .foregroundStyle(Theme.muted)
                    .textCase(nil)
                }
                .listRowBackground(Theme.card)
                .listRowSeparatorTint(Theme.border)
            }
        }
        .listSectionSpacing(16)
        .contentMargins(.top, 8, for: .scrollContent)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .screen()
        .overlay(alignment: .bottomLeading) { undoBanner }
        .sheet(item: $draft) { EntryView(draft: $0) }
    }

    private func title(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Hôm nay" }
        if Calendar.current.isDateInYesterday(day) { return "Hôm qua" }
        // Dạng dài của iOS ("Thứ Năm, ngày 10 thg 12, 2026") không vừa một dòng cạnh số tiền.
        let weekday = day.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "vi_VN")))
        let c = Calendar.current.dateComponents([.day, .month, .year], from: day)
        let year = Calendar.current.isDate(day, equalTo: Date(), toGranularity: .year) ? "" : "/\(c.year!)"
        return weekday.prefix(1).uppercased() + weekday.dropFirst() + ", \(c.day!)/\(c.month!)" + year
    }

    /// nil khi cả ngày chỉ có chuyển khoản.
    private func net(_ items: [Transaction]) -> Int? {
        let counted = items.filter { $0.kind != .transfer }
        return counted.isEmpty ? nil : counted.reduce(0) { $0 + ($1.kind == .income ? $1.actual : -$1.actual) }
    }

    private func row(_ t: Transaction) -> some View {
        let category = store.book.category(t.categoryID)
        return Button { draft = EntryDraft(t) } label: {
            HStack(spacing: 12) {
                if t.kind == .transfer {
                    IconTile(symbol: "arrow.left.arrow.right")
                } else {
                    IconTile(symbol: category.symbol, tint: category.tint)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.book.title(t)).font(.body.weight(.medium)).lineLimit(2)
                    Text(detail(t)).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2)
                }
                // Không dùng Spacer: nó giành một phần ba hàng nên tên ngắn cũng bị xuống dòng.
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    Text((t.kind == .income ? "+" : t.kind == .expense ? "-" : "") + Money.text(t.actual))
                        .font(.money(.body))
                        .foregroundStyle(t.kind == .income ? Theme.brand : Theme.text)
                    if t.total != t.actual {
                        Text(Money.text(t.total))
                            .font(.footnote.monospacedDigit())
                            .strikethrough()
                            .foregroundStyle(Theme.muted)
                            .accessibilityLabel("Thành tiền \(Money.text(t.total))")
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
            }
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Xóa", systemImage: "trash", role: .destructive) { store.delete(t) }
            Button("Nhân bản", systemImage: "plus.square.on.square") { draft = EntryDraft(t, copy: true) }
                .tint(Theme.action)
        }
    }

    private func detail(_ t: Transaction) -> String {
        let account = store.book.accountName(t.accountID)
        if t.kind == .transfer { return "\(account) → \(store.book.accountName(t.toAccountID))" }
        guard t.quantityMilli != 1000 else { return account }
        let quantity = Money.quantity(t.quantityMilli)
        return (t.price > 0 ? "\(quantity) × \(Money.text(t.price))" : "SL \(quantity)") + " · \(account)"
    }

    @ViewBuilder private var undoBanner: some View {
        if let t = store.deleted {
            HStack(spacing: 8) {
                Text("Đã xóa \(store.book.title(t))").font(.subheadline).lineLimit(1)
                Button("Hoàn tác") { store.undoDelete() }
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.brand)
                    .frame(minHeight: 48)
            }
            .padding(.horizontal, 16)
            .background(Theme.card, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
            .padding(.leading, 16)
            .padding(.trailing, 92)
            .padding(.bottom, 22)
            .task(id: t.id) {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { store.deleted = nil }
            }
        }
    }
}
