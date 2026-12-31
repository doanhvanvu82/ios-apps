import SwiftUI

struct AccountsView: View {
    @EnvironmentObject private var store: Store
    @State private var adding: Account?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tổng số dư").font(.subheadline).opacity(0.85)
                        Text(Money.text(store.book.accounts.reduce(0) { $0 + store.book.balance(of: $1) }))
                            .font(.money(.largeTitle))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                    .foregroundStyle(.white)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.hero, in: .rect(cornerRadius: 24))
                    .accessibilityElement(children: .combine)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(store.book.accounts) { account in
                        NavigationLink { AccountDetail(id: account.id) } label: {
                            HStack(spacing: 12) {
                                IconTile(symbol: account.icon)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.name).font(.body.weight(.medium))
                                    if account.id == store.book.defaultAccountID {
                                        Text("Mặc định").font(.footnote).foregroundStyle(Theme.brand)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                let balance = store.book.balance(of: account)
                                Text(Money.text(balance))
                                    .font(.money(.body))
                                    .foregroundStyle(balance < 0 ? Theme.expense : Theme.text)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .layoutPriority(1)
                            }
                            .frame(minHeight: 48)
                        }
                    }
                    Button { adding = Account(name: "") } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: "plus")
                            Text("Thêm tài khoản").font(.body.weight(.medium))
                        }
                        .frame(minHeight: 48)
                    }
                    .foregroundStyle(Theme.brand)
                }
                .listRowBackground(Theme.card)
                .listRowSeparatorTint(Theme.border)
            }
            .listSectionSpacing(16)
            .contentMargins(.top, 8, for: .scrollContent)
            .screen()
            .navigationTitle("Tài khoản")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $adding) { AccountEditor(account: $0, isDefault: false) }
        }
    }
}

private struct AccountDetail: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var draft: EntryDraft?
    @State private var editing: Account?

    var body: some View {
        let account = store.book.accounts.first { $0.id == id }
        TransactionList(
            items: store.book.transactions.filter { $0.accountID == id || $0.toAccountID == id }, draft: $draft
        ) {
            if let account {
                Section {
                    LabeledContent("Số dư") { Text(Money.text(store.book.balance(of: account))).font(.money(.title3)) }
                    LabeledContent("Số dư ban đầu", value: Money.text(account.openingBalance))
                }
                .listRowBackground(Theme.card)
            }
        }
        .navigationTitle(account?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Sửa") { editing = account } } }
        .background {
            Color.clear.sheet(item: $editing) {
                AccountEditor(account: $0, isDefault: $0.id == store.book.defaultAccountID)
            }
        }
        .onChange(of: account == nil) { dismiss() }   // vừa bị xóa trong màn sửa
    }
}

private struct AccountEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var account: Account
    @State private var opening: String
    @State private var isDefault: Bool

    private static let symbols = [
        "banknote.fill", "building.columns.fill", "creditcard.fill", "wallet.pass.fill", "iphone",
        "bag.fill", "briefcase.fill", "house.fill", "star.fill", "lock.fill",
    ]

    init(account: Account, isDefault: Bool) {
        _account = State(initialValue: account)
        _isDefault = State(initialValue: isDefault)
        _opening = State(initialValue: account.openingBalance == 0 ? "" : Money.grouped(account.openingBalance))
    }

    private var exists: Bool { store.book.accounts.contains { $0.id == account.id } }
    private var name: String { account.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Tên") {
                        TextField("vd: MB Bank", text: $account.name).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Số dư ban đầu") {
                        TextField("0", text: $opening)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text("Số dư ban đầu là số tiền có trước khi ghi giao dịch đầu tiên. Đang hiểu là \(Money.text(Money.parse(opening))).")
                        .foregroundStyle(Theme.muted)
                }
                .listRowBackground(Theme.card)
                Section {
                    Toggle("Tài khoản mặc định", isOn: $isDefault).tint(Theme.action)
                } footer: {
                    Text(defaultHint).foregroundStyle(Theme.muted)
                }
                .listRowBackground(Theme.card)
                Section("Biểu tượng") {
                    SymbolPicker(
                        symbols: Self.symbols,
                        selection: Binding(get: { account.icon }, set: { account.symbol = $0 }))
                }
                .listRowBackground(Theme.card)
                if exists {
                    let blocked = store.book.isUsed(account) || store.book.accounts.count == 1
                    Section {
                        Button("Xóa tài khoản", role: .destructive) {
                            store.book.accounts.removeAll { $0.id == account.id }
                            dismiss()
                        }
                        .disabled(blocked)
                    } footer: {
                        if blocked {
                            Text("Không xóa được tài khoản đang có giao dịch, có giao dịch định kỳ, hoặc tài khoản cuối cùng.")
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .screen()
            .navigationTitle(exists ? "Sửa tài khoản" : "Tài khoản mới")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu", action: save).disabled(name.isEmpty)
                }
            }
        }
        .tint(Theme.brand)
    }

    private var defaultHint: String {
        let current = store.book.accounts.first { $0.id == store.book.defaultAccountID && $0.id != account.id }
        if isDefault, let current { return "Khi lưu, tài khoản này sẽ thay \(current.name) làm mặc định." }
        return "Được chọn sẵn khi thêm giao dịch mới."
    }

    private func save() {
        account.name = name
        account.openingBalance = Money.parse(opening)
        store.book.put(account, isDefault: isDefault)
        dismiss()
    }
}
