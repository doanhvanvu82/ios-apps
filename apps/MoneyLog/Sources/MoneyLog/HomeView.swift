import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: Store
    @Binding var month: Date
    @State private var draft: EntryDraft?
    @State private var editsBudget = false

    var body: some View {
        NavigationStack {
            TransactionList(
                items: store.book.transactions(in: month.month), draft: $draft,
                emptyHint: "Bấm nút + để ghi khoản đầu tiên của tháng."
            ) {
                Section { hero.headerRow() }
                Section { budget.headerRow() }
            }
            .overlay(alignment: .bottomTrailing) { addButton }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { MonthBar(month: $month) }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SearchView() } label: { Image(systemName: "magnifyingglass") }
                        .accessibilityLabel("Tìm giao dịch")
                }
            }
            .budgetEditor(isPresented: $editsBudget)
        }
    }

    // MARK: Tổng quan tháng

    private var hero: some View {
        let income = store.book.sum(.income, in: month.month)
        let expense = store.book.sum(.expense, in: month.month)
        let changes = (store.book.change(.income, month: month), store.book.change(.expense, month: month))
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Thu trừ chi trong tháng").font(.subheadline).opacity(0.85)
                Text(Money.text(income - expense))
                    .font(.money(.largeTitle))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .accessibilityElement(children: .combine)
            HStack(alignment: .top, spacing: 12) {
                figure(.income, "arrow.down.left", income, changes.0)
                figure(.expense, "arrow.up.right", expense, changes.1)
            }
            if changes.0 != nil || changes.1 != nil {
                Text(Calendar.current.isDate(month, equalTo: Date(), toGranularity: .month)
                    ? "So với cùng kỳ tháng trước" : "So với tháng trước")
                    .font(.caption)
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.hero, in: .rect(cornerRadius: 24))
    }

    private func figure(_ kind: Kind, _ symbol: String, _ amount: Int, _ change: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // Không dùng Label: trong List nó chừa cột icon rộng.
            HStack(spacing: 6) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(kind.name)
            }
            .font(.footnote)
            .opacity(0.85)
            Text(Money.text(amount)).font(.money(.headline)).minimumScaleFactor(0.6)
            if let change {
                Text(change == 0 ? "Không đổi" : "\(change > 0 ? "Tăng" : "Giảm") \(abs(change))%").font(.caption)
            }
        }
        .lineLimit(1)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.14), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    // MARK: Ngân sách

    private var budget: some View {
        Button { editsBudget = true } label: {
            if let limit = store.book.monthlyBudget {
                let spent = store.book.sum(.expense, in: month.month)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Ngân sách tháng").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(spent > limit ? "Vượt \(Money.text(spent - limit))" : "Còn \(Money.text(limit - spent))")
                            .font(.money(.subheadline))
                            .foregroundStyle(spent > limit ? Theme.expense : Theme.brand)
                    }
                    ProgressView(value: min(Double(spent) / Double(limit), 1))
                        .tint(spent > limit ? Theme.expense : Theme.brand)
                    Text("Đã chi \(Money.text(spent)) trên \(Money.text(limit))")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }
                .card()
            } else {
                HStack(spacing: 12) {
                    IconTile(symbol: "target")
                    Text("Đặt ngân sách tháng").font(.body.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                }
                .card()
            }
        }
        .buttonStyle(.plain)
    }

    private var addButton: some View {
        Button { draft = store.newDraft() } label: {
            Image(systemName: "plus")
                .font(.title2.bold())
                .foregroundStyle(.white)
                .frame(width: 60, height: 60)
                .background(Theme.action, in: .circle)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
        }
        .accessibilityLabel("Thêm giao dịch")
        .padding(16)
    }
}

extension View {
    /// Thẻ tự vẽ nền, đặt trong List.
    func headerRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Hộp nhập ngân sách, mở từ Trang chủ và Cài đặt.
private struct BudgetEditor: ViewModifier {
    @EnvironmentObject private var store: Store
    @Binding var isPresented: Bool
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) {
                if isPresented { text = store.book.monthlyBudget.map(String.init) ?? "" }
            }
            .alert("Ngân sách tháng", isPresented: $isPresented) {
                TextField("Số tiền (đồng)", text: $text).keyboardType(.numberPad)
                Button("Lưu") {
                    let value = Money.parse(text)
                    store.book.monthlyBudget = value > 0 ? value : nil
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Mức chi tối đa mỗi tháng. Để trống để bỏ ngân sách.")
            }
    }
}

extension View {
    func budgetEditor(isPresented: Binding<Bool>) -> some View {
        modifier(BudgetEditor(isPresented: isPresented))
    }
}
