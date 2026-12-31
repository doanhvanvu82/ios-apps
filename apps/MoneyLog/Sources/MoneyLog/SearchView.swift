import SwiftUI

/// Mọi giao dịch, mọi tháng: tìm, lọc và xem tổng của phần đang lọc.
struct SearchView: View {
    @EnvironmentObject private var store: Store
    @State private var filter = TransactionFilter()
    @State private var draft: EntryDraft?
    @State private var showsFilter = false

    var body: some View {
        let items = filter.apply(to: store.book)
        let narrowed = filter.isActive || !filter.text.isEmpty
        TransactionList(
            items: items, draft: $draft,
            emptyTitle: narrowed ? "Không tìm thấy" : "Chưa có giao dịch",
            emptyHint: narrowed ? "Thử từ khóa khác hoặc bớt điều kiện lọc." : ""
        ) {
            Section { chips.headerRow() }
            if filter.period == .custom { customDates }
            if !items.isEmpty { Section { summary(items).headerRow() } }
        }
        .searchable(
            text: $filter.text, placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Tên, số tiền, danh mục, tài khoản")
        .navigationTitle("Tất cả giao dịch")
        .navigationBarTitleDisplayMode(.inline)
        .background { Color.clear.sheet(isPresented: $showsFilter) { FilterSheet(filter: $filter) } }
    }

    // MARK: Nút lọc

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Thời gian", selection: period) {
                        ForEach(Period.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                } label: {
                    chip(filter.period == .all ? "Thời gian" : filter.period.name, "calendar", active: filter.period != .all)
                }
                Menu {
                    Picker("Tài khoản", selection: $filter.accountID) {
                        Text("Tất cả tài khoản").tag(UUID?.none)
                        ForEach(store.book.accounts) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                } label: {
                    chip(
                        filter.accountID.map(store.book.accountName) ?? "Tài khoản", "creditcard",
                        active: filter.accountID != nil)
                }
                Button { showsFilter = true } label: {
                    chip(
                        filter.count == 0 ? "Bộ lọc" : "Bộ lọc (\(filter.count))", "line.3.horizontal.decrease",
                        active: filter.count > 0)
                }
                if filter.isActive {
                    Button("Xóa lọc") { filter = TransactionFilter(text: filter.text) }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.brand)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 8)
                }
            }
            .buttonStyle(.plain)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func chip(_ title: String, _ symbol: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(title).lineLimit(1)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(active ? Theme.brand : Theme.text)
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(active ? Theme.highlight : Theme.card, in: .capsule)
        .overlay(Capsule().strokeBorder(active ? Theme.brand : Theme.border, lineWidth: 1))
        .contentShape(.capsule)
    }

    /// Chọn "Tùy chọn" thì bắt đầu từ khoảng đang xem.
    private var period: Binding<Period> {
        Binding(
            get: { filter.period },
            set: { new in
                if new == .custom, let current = filter.interval() ?? Period.last30.interval() {
                    (filter.from, filter.to) = (current.start, current.end.addingTimeInterval(-1))
                }
                filter.period = new
            })
    }

    private var customDates: some View {
        Section {
            DatePicker("Từ ngày", selection: $filter.from, displayedComponents: .date)
            DatePicker("Đến ngày", selection: $filter.to, displayedComponents: .date)
        }
        .listRowBackground(Theme.card)
        .listRowSeparatorTint(Theme.border)
    }

    // MARK: Tổng

    private func summary(_ items: [Transaction]) -> some View {
        func sum(_ kind: Kind) -> Int { items.filter { $0.kind == kind }.reduce(0) { $0 + $1.actual } }
        let (income, expense) = (sum(.income), sum(.expense))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                figure("Thu nhập", income, Theme.brand)
                figure("Chi tiêu", expense, Theme.expense)
            }
            Text("\(Money.grouped(items.count)) giao dịch · Thu trừ chi \(Money.text(income - expense))")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
        }
        .card()
    }

    private func figure(_ title: String, _ amount: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(Theme.muted)
            Text(Money.text(amount)).font(.money(.headline)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Loại và danh mục; áp dụng ngay khi chọn.
private struct FilterSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: TransactionFilter

    var body: some View {
        NavigationStack {
            List {
                Section("Loại") {
                    option("Tất cả", selected: filter.kind == nil) { filter.kind = nil }
                    ForEach(Kind.allCases, id: \.self) { kind in
                        option(kind.name, selected: filter.kind == kind) { filter.kind = kind }
                    }
                }
                .listRowBackground(Theme.card)
                .listRowSeparatorTint(Theme.border)
                ForEach([Kind.expense, .income].filter { filter.kind == nil || filter.kind == $0 }, id: \.self) { kind in
                    Section("Danh mục \(kind.name.lowercased())") {
                        ForEach(store.book.categories(for: kind)) { category in
                            let key = TransactionFilter.CategoryKey(kind: kind, id: category.id)
                            option(category.name, icon: category, selected: filter.categories.contains(key)) {
                                filter.categories.formSymmetricDifference([key])
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                    .listRowSeparatorTint(Theme.border)
                }
            }
            .screen()
            .navigationTitle("Bộ lọc")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Xóa lọc") {
                        filter.kind = nil
                        filter.categories = []
                    }
                    .disabled(filter.count == 0)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
            }
        }
        .tint(Theme.brand)
    }

    private func option(
        _ title: String, icon: Category? = nil, selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon { IconTile(symbol: icon.symbol, tint: icon.tint, size: 32) }
                Text(title)
                Spacer()
                if selected { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.brand) }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
