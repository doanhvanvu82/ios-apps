import SwiftUI

/// Màn nhập, dùng cho cả giao dịch thường và lịch định kỳ (`rule` khác nil).
struct EntryView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var tileHeight: CGFloat = 64
    @State private var draft: EntryDraft
    @State private var every = Recurring.Every.month
    @State private var showsProblem = false
    @State private var confirmsDiscard = false
    @State private var confirmsDeleteRule = false
    @State private var picksDate = false
    @FocusState private var nameFocused: Bool
    private let original: Transaction
    private let rule: Recurring?

    init(draft: EntryDraft) {
        _draft = State(initialValue: draft)
        original = draft.transaction
        rule = nil
    }

    /// Ô ngày là ngày của lần tới.
    init(rule: Recurring) {
        var next = rule.template
        next.date = rule.nextDate
        let draft = EntryDraft(next)
        _draft = State(initialValue: draft)
        _every = State(initialValue: rule.every)
        original = draft.transaction
        self.rule = rule
    }

    private var exists: Bool {
        if let rule { return store.book.recurring.contains { $0.id == rule.id } }
        return store.book.transactions.contains { $0.id == draft.id }
    }
    /// Có gì để mất nếu đóng màn này không.
    private var changed: Bool {
        (exists || draft.hasInput) && (draft.transaction != original || (rule != nil && every != rule?.every))
    }
    private var title: String {
        if rule != nil { return exists ? "Sửa lịch định kỳ" : "Lịch định kỳ mới" }
        return exists ? "Sửa giao dịch" : "Giao dịch mới"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Loại giao dịch", selection: Binding(
                        get: { draft.kind },
                        set: { draft.setKind($0, categoryID: store.book.categories(for: $0)[0].id) })
                    ) {
                        ForEach(Kind.allCases, id: \.self) { Text($0.name) }
                    }
                    .pickerStyle(.segmented)

                    nameField
                    amounts
                    if draft.kind != .transfer { categories }
                    details
                    if exists { actions }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .screen()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !nameFocused { keypad }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng", systemImage: "xmark") {
                        if changed { confirmsDiscard = true } else { dismiss() }
                    }
                    .confirmationDialog("Bỏ các thay đổi chưa lưu?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                        Button("Bỏ thay đổi", role: .destructive) { dismiss() }
                        Button("Nhập tiếp", role: .cancel) {}
                    }
                }
            }
        }
        .tint(Theme.brand)
        .interactiveDismissDisabled(changed)
    }

    // MARK: Tên + gợi ý

    @ViewBuilder private var nameField: some View {
        TextField("Tên giao dịch (vd: Cay cay)", text: $draft.name)
            .focused($nameFocused)
            .submitLabel(.done)
            .field()
        if nameFocused {
            let suggestions = store.book.suggestions(draft.name, kind: draft.kind)
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions) { t in
                            Button {
                                draft.fill(from: t)
                                nameFocused = false
                            } label: {
                                Text(t.price > 0 ? "\(t.name) · \(Money.text(t.price))" : t.name)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(Theme.highlight, in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Điền theo khoản đã ghi trước")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
            }
        }
    }

    // MARK: Số tiền

    private var amounts: some View {
        VStack(alignment: .leading, spacing: 8) {
            if draft.kind == .transfer {
                cell(.actual, "Số tiền", Money.text(draft.actual))
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2)
                LazyVGrid(columns: columns, spacing: 8) {
                    cell(.price, "Đơn giá", Money.text(draft.price))
                    cell(.quantity, "Số lượng", draft.quantityText)
                    cell(.total, "Thành tiền", Money.text(draft.total), edited: draft.totalEdited)
                    cell(.actual, "Thành tiền thực tế", Money.text(draft.actual), edited: draft.actualEdited)
                }
                if draft.canReset {
                    Button { draft.reset() } label: {
                        Label("Tính lại theo Đơn giá × Số lượng", systemImage: "arrow.counterclockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .foregroundStyle(Theme.brand)
                }
            }
            if showsProblem, let problem = draft.problem {
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.expense)
            }
        }
    }

    private func cell(_ field: EntryDraft.Field, _ label: String, _ value: String, edited: Bool = false) -> some View {
        let active = draft.field == field && !nameFocused
        let isResult = field == .actual
        return Button {
            nameFocused = false
            draft.select(field)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(label)
                    if edited { Image(systemName: "pencil").accessibilityLabel("Đã sửa tay") }
                }
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                Text(value)
                    .font(.money(isResult ? .title2 : .title3))
                    .foregroundStyle(active ? Theme.brand : Theme.text)
                    .minimumScaleFactor(0.5)
            }
            .lineLimit(1)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(isResult ? Theme.highlight : Theme.card, in: .rect(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(active ? Theme.brand : Theme.border, lineWidth: active ? 2 : 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Chọn để nhập bằng bàn phím số")
    }

    // MARK: Danh mục

    private var categories: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(tileHeight), spacing: 8), count: 2), spacing: 4) {
                    ForEach(store.book.categories(for: draft.kind)) { categoryTile($0) }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: tileHeight * 2 + 8)
            .padding(.horizontal, -16)
            .onAppear { proxy.scrollTo(draft.categoryID, anchor: .center) }
        }
    }

    private func categoryTile(_ category: Category) -> some View {
        let selected = category.id == draft.categoryID
        return Button { draft.categoryID = category.id } label: {
            VStack(spacing: 4) {
                IconTile(symbol: category.symbol, tint: category.tint)
                Text(category.name)
                    .font(.caption.weight(selected ? .bold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 4)
            .frame(width: 82, height: tileHeight)
            .background(selected ? Theme.card : .clear, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? category.tint : .clear, lineWidth: 2))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Tài khoản, ngày, lặp lại

    private var details: some View {
        let pair = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        let from = Binding<UUID?>(get: { draft.accountID }, set: { if let id = $0 { draft.accountID = id } })
        return VStack(spacing: 8) {
            if draft.kind == .transfer {
                pair {
                    accountField("Từ tài khoản", from)
                    accountField("Đến tài khoản", $draft.toAccountID)
                }
            }
            // Lịch định kỳ: chu kỳ và ngày phải thấy ngay, không nằm dưới bàn phím.
            pair {
                if rule != nil {
                    repeatField
                } else if draft.kind != .transfer {
                    accountField("Tài khoản", from)
                }
                dateField
            }
            if rule != nil, draft.kind != .transfer { accountField("Tài khoản", from) }
        }
    }

    private var repeatField: some View {
        Menu {
            Picker("Lặp lại", selection: $every) {
                ForEach(Recurring.Every.allCases, id: \.self) { Text($0.name) }
            }
        } label: {
            menuLabel("repeat", "Lặp lại", every.name)
        }
    }

    private var dateField: some View {
        // DatePicker dạng gọn của iOS quá rộng, đặt cạnh ô tài khoản sẽ làm tên tài khoản bị cắt.
        Button { picksDate = true } label: {
            menuLabel(
                "calendar", rule == nil ? "Ngày" : exists ? "Lần tới" : "Bắt đầu từ",
                draft.date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(Locale(identifier: "vi_VN"))))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $picksDate) {
            DatePicker("Ngày", selection: $draft.date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(Theme.brand)
                .frame(width: 320)
                .padding(12)
                .presentationCompactAdaptation(.popover)
        }
        .onChange(of: draft.date) { picksDate = false }
    }

    private func accountField(_ label: String, _ selection: Binding<UUID?>) -> some View {
        let account = store.book.accounts.first { $0.id == selection.wrappedValue }
        return Menu {
            Picker(label, selection: selection) {
                ForEach(store.book.accounts) { Label($0.name, systemImage: $0.icon).tag(Optional($0.id)) }
            }
        } label: {
            menuLabel(account?.icon ?? "questionmark", label, account?.name ?? "Chọn")
        }
    }

    private func menuLabel(_ symbol: String, _ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.brand).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(Theme.muted)
                Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .field()
        .contentShape(.rect)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if rule == nil {
                Button { draft = EntryDraft(draft.transaction, copy: true) } label: {
                    Label("Nhân bản", systemImage: "plus.square.on.square").frame(maxWidth: .infinity).field()
                }
                .foregroundStyle(Theme.brand)
            }
            Button {
                if rule != nil { return confirmsDeleteRule = true }
                store.delete(original)
                dismiss()
            } label: {
                Label("Xóa", systemImage: "trash").frame(maxWidth: .infinity).field()
            }
            .foregroundStyle(Theme.expense)
            .accessibilityLabel(rule == nil ? "Xóa giao dịch" : "Xóa lịch định kỳ")
            .alert("Xóa lịch định kỳ này?", isPresented: $confirmsDeleteRule) {
                Button("Xóa lịch", role: .destructive) {
                    store.book.recurring.removeAll { $0.id == rule?.id }
                    dismiss()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Các khoản đã ghi vẫn được giữ.")
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.plain)
    }

    // MARK: Bàn phím số

    private var keypad: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow { digit(1); digit(2); digit(3); key(.backspace, "Xóa một số") { Image(systemName: "delete.left") } }
            GridRow {
                digit(4); digit(5); digit(6)
                Button("Tiếp") { draft.selectNext() }
                    .buttonStyle(KeyStyle())
                    .disabled(draft.kind == .transfer)
                    .accessibilityHint("Sang ô kế tiếp")
            }
            GridRow {
                digit(7); digit(8); digit(9)
                // Chiếm chỗ cho cột; nút Lưu cao hai hàng vẽ đè bên dưới.
                Color.clear.frame(height: 48)
            }
            GridRow {
                // Tiền không có số lẻ; dấu phẩy chỉ cần cho số lượng (1,5 kg).
                if draft.field == .quantity {
                    key(.comma, "Dấu phẩy") { Text(",") }
                } else {
                    key(.doubleZero, "Hai số không") { Text("00") }
                }
                digit(0)
                key(.tripleZero, "Ba số không") { Text("000") }
                Button("Lưu", action: save)
                    .buttonStyle(KeyStyle(primary: true, height: 104))
                    .frame(height: 48, alignment: .bottom)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(Theme.card.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider() }
    }

    private func digit(_ d: Int) -> some View {
        key(.digit(d), "\(d)") { Text("\(d)") }
    }

    private func key(_ key: EntryDraft.Key, _ label: String, @ViewBuilder content: () -> some View) -> some View {
        Button { draft.press(key) } label: { content() }
            .buttonStyle(KeyStyle())
            .accessibilityLabel(label)
    }

    private func save() {
        guard draft.problem == nil else {
            showsProblem = true
            UIAccessibility.post(notification: .announcement, argument: draft.problem)
            return
        }
        if let rule {
            let new = rule.updated(every: every, template: draft.transaction)
            if let i = store.book.recurring.firstIndex(where: { $0.id == rule.id }) {
                store.book.recurring[i] = new
            } else {
                store.book.recurring.append(new)
            }
        } else {
            store.put(draft.transaction)
        }
        dismiss()
    }
}

private struct KeyStyle: ButtonStyle {
    var primary = false
    var height: CGFloat = 48
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.title3, design: .rounded).weight(.semibold))
            .foregroundStyle(primary ? .white : Theme.text)
            .opacity(isEnabled ? 1 : 0.35)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(primary ? Theme.action : Theme.key, in: .rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}
