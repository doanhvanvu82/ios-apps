import Charts
import SwiftUI

struct ReportView: View {
    @EnvironmentObject private var store: Store
    @Binding var month: Date
    @State private var kind = Kind.expense

    var body: some View {
        let rows = store.book.breakdown(kind, in: month.month)
        let sum = rows.reduce(0) { $0 + $1.amount }
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("Loại", selection: $kind) {
                        Text(Kind.expense.name).tag(Kind.expense)
                        Text(Kind.income.name).tag(Kind.income)
                    }
                    .pickerStyle(.segmented)
                    summary(sum, rows)
                    TrendCard(kind: kind, month: month)
                    if rows.isEmpty {
                        ContentUnavailableView(
                            "Chưa có dữ liệu", systemImage: "chart.pie",
                            description: Text("Tháng này chưa có khoản \(kind.name.lowercased()) nào."))
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Theo danh mục").font(.headline)
                            ForEach(rows, id: \.category.id) { row in
                                NavigationLink {
                                    CategoryDetail(category: row.category, kind: kind, interval: month.month)
                                } label: {
                                    line(row.category, row.amount, sum)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .card()
                    }
                }
                .padding(16)
            }
            .screen()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .principal) { MonthBar(month: $month) } }
        }
    }

    // MARK: Tổng + vòng tròn

    private func summary(_ sum: Int, _ rows: [(category: Category, amount: Int)]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Tổng \(kind.name.lowercased())").font(.subheadline).foregroundStyle(Theme.muted)
                Text(Money.text(sum)).font(.money(.largeTitle)).lineLimit(1).minimumScaleFactor(0.5)
                if let change = store.book.change(kind, month: month) {
                    Label(
                        change == 0 ? "Bằng kỳ trước" : "\(change > 0 ? "Tăng" : "Giảm") \(abs(change))% so với kỳ trước",
                        systemImage: change > 0 ? "arrow.up.right" : change < 0 ? "arrow.down.right" : "equal")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }
            }
            .accessibilityElement(children: .combine)
            // Một danh mục thì vòng tròn không nói thêm được gì.
            if rows.count > 1 { donut(slices(rows), sum) }
        }
        .card()
    }

    /// Tối đa 6 lát: 5 danh mục lớn nhất, phần còn lại gộp chung.
    private func slices(_ rows: [(category: Category, amount: Int)]) -> [(name: String, amount: Int, tint: Color)] {
        let top = rows.prefix(rows.count > 6 ? 5 : 6).map { (name: $0.category.name, amount: $0.amount, tint: $0.category.tint) }
        let rest = rows.dropFirst(top.count).reduce(0) { $0 + $1.amount }
        return top + (rest > 0 ? [(name: "Còn lại", amount: rest, tint: Theme.rest)] : [])
    }

    private func donut(_ slices: [(name: String, amount: Int, tint: Color)], _ sum: Int) -> some View {
        HStack(spacing: 20) {
            Chart(Array(slices.enumerated()), id: \.offset) { _, slice in
                SectorMark(angle: .value("Số tiền", slice.amount), innerRadius: .ratio(0.62), angularInset: 1.5)
                    .cornerRadius(4)
                    .foregroundStyle(slice.tint)
            }
            .frame(width: 132, height: 132)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(slices.enumerated()), id: \.offset) { _, slice in
                    HStack(spacing: 8) {
                        Circle().fill(slice.tint).frame(width: 10, height: 10)
                        Text(slice.name).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(percent(slice.amount, sum)).monospacedDigit().foregroundStyle(Theme.muted)
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func percent(_ amount: Int, _ sum: Int) -> String {
        (Double(amount) / Double(sum)).formatted(
            .percent.precision(.fractionLength(0...1)).locale(Locale(identifier: "vi_VN")))
    }

    // MARK: Danh mục

    private func line(_ category: Category, _ amount: Int, _ sum: Int) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: category.symbol, tint: category.tint)
            VStack(spacing: 6) {
                HStack {
                    Text(category.name).font(.body.weight(.medium))
                    Spacer()
                    Text(Money.text(amount)).font(.money(.body))
                }
                HStack(spacing: 8) {
                    ProgressView(value: Double(amount) / Double(sum)).tint(category.tint)
                    Text(percent(amount, sum)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            .lineLimit(1)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.muted).accessibilityHidden(true)
        }
        .frame(minHeight: 56)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Cột chồng theo danh mục; chạm một cột để xem riêng kỳ đó, chạm lại để về tổng.
private struct TrendCard: View {
    @EnvironmentObject private var store: Store
    let kind: Kind
    let month: Date
    @State private var span = Span.month
    @State private var count = Span.month.counts[1]
    @State private var selected: DateInterval?

    /// Đang xem tháng này thì kết thúc ở hôm nay, tháng khác thì ở ngày cuối tháng.
    private var end: Date {
        let interval = month.month
        let now = Date()
        return now >= interval.start && now < interval.end ? now : interval.end.addingTimeInterval(-1)
    }

    var body: some View {
        let trend = Trend(store.book, kind, span.periods(count, until: end))
        // Đổi khoảng xem thì kỳ đã chọn có thể không còn trong biểu đồ.
        let index = trend.periods.firstIndex { $0 == selected }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Xu hướng").font(.headline)
                Spacer()
                Menu {
                    Picker("Số kỳ", selection: $count) {
                        ForEach(span.counts, id: \.self) { Text("\($0) \(span.name.lowercased())").tag($0) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(count) \(span.name.lowercased())")
                        Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.brand)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
            }
            Picker("Chia theo", selection: Binding(
                get: { span }, set: { (span, count) = ($0, $0.counts[1]) })
            ) {
                ForEach(Span.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            heading(trend, index)
            chart(trend, index)
            details(trend, index)
        }
        .card()
    }

    private func heading(_ trend: Trend, _ index: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let shown = trend.periods.count
            let total = "Tổng \(shown) \(span.name.lowercased())"
                + (shown < count ? ", từ \(span.label(trend.periods[0]))" : "")
            Text(index.map { span.title(trend.periods[$0]) } ?? total)
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
            Text(Money.text(index.map { trend.totals[$0] } ?? trend.totals.reduce(0, +)))
                .font(.money(.title2))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let average = trend.average {
                Text("Trung bình \(Money.text(average))/\(span.name.lowercased())")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(_ trend: Trend, _ index: Int?) -> some View {
        let labels = trend.periods.map(span.label)
        // Tối đa khoảng 6 nhãn, luôn có nhãn của kỳ cuối.
        let step = (labels.count + 5) / 6
        let shown = Set(labels.indices.filter { (labels.count - 1 - $0) % step == 0 }.map { labels[$0] })
        return Chart {
            ForEach(trend.periods.indices, id: \.self) { i in
                ForEach(trend.slices.indices, id: \.self) { s in
                    BarMark(x: .value("Kỳ", labels[i]), y: .value("Số tiền", trend.slices[s].amounts[i]))
                        .foregroundStyle(tint(trend.slices[s].category))
                        .opacity(index == nil || index == i ? 1 : 0.3)
                        .accessibilityLabel("\(span.title(trend.periods[i])), \(name(trend.slices[s].category))")
                        .accessibilityValue(Money.text(trend.slices[s].amounts[i]))
                }
            }
            if let average = trend.average, average > 0 {
                RuleMark(y: .value("Trung bình", average))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Theme.muted)
            }
        }
        .chartXScale(domain: labels)
        .chartXAxis {
            // Trục chữ vẫn vẽ mọi nhãn dù chỉ truyền `shown` vào `values`, nên phải lọc ở đây.
            AxisMarks(values: labels) { value in
                if let label = value.as(String.self), shown.contains(label) {
                    AxisValueLabel { Text(label).fixedSize().foregroundStyle(Theme.muted) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Theme.border)
                AxisValueLabel {
                    if let amount = value.as(Int.self) { Text(Money.short(amount)).foregroundStyle(Theme.muted) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(.rect).onTapGesture { point in
                    guard let plot = proxy.plotFrame,
                          let label = proxy.value(atX: point.x - geometry[plot].minX, as: String.self),
                          let i = labels.firstIndex(of: label) else { return }
                    selected = i == index ? nil : trend.periods[i]
                }
            }
        }
        .frame(height: 190)
    }

    @ViewBuilder private func details(_ trend: Trend, _ index: Int?) -> some View {
        let interval = index.map { trend.periods[$0] }
            ?? DateInterval(start: trend.periods[0].start, end: trend.periods.last!.end)
        let rows = trend.slices
            .map { slice in (category: slice.category, amount: index.map { slice.amounts[$0] } ?? slice.amounts.reduce(0, +)) }
            .filter { $0.amount > 0 }
        if rows.isEmpty {
            Text("Không có khoản \(kind.name.lowercased()) nào.").font(.subheadline).foregroundStyle(Theme.muted)
        }
        VStack(spacing: 0) {
            ForEach(rows, id: \.category?.id) { row in
                if let category = row.category {
                    NavigationLink { CategoryDetail(category: category, kind: kind, interval: interval) } label: {
                        line(row.category, row.amount)
                    }
                    .buttonStyle(.plain)
                } else {
                    line(nil, row.amount)
                }
            }
        }
    }

    private func line(_ category: Category?, _ amount: Int) -> some View {
        HStack(spacing: 8) {
            Circle().fill(tint(category)).frame(width: 10, height: 10)
            Text(name(category))
            Spacer(minLength: 8)
            Text(Money.text(amount)).monospacedDigit()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
                .opacity(category == nil ? 0 : 1)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .lineLimit(1)
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func name(_ category: Category?) -> String { category?.name ?? "Còn lại" }
    private func tint(_ category: Category?) -> Color { category?.tint ?? Theme.rest }
}

private struct CategoryDetail: View {
    @EnvironmentObject private var store: Store
    let category: Category
    let kind: Kind
    let interval: DateInterval
    @State private var draft: EntryDraft?

    var body: some View {
        TransactionList(
            items: store.book.transactions(in: interval).filter {
                $0.kind == kind && store.book.category($0.categoryID).id == category.id
            },
            draft: $draft
        ) { EmptyView() }
            .navigationTitle(category.name)
            .navigationBarTitleDisplayMode(.inline)
    }
}
