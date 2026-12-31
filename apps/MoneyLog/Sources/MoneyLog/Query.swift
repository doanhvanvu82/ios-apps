import Foundation

// Chỉ import Foundation: tools/logic-test biên dịch file này trên Linux.

extension Calendar {
    /// Tuần luôn bắt đầu từ thứ Hai, kể cả khi máy đặt vùng khác.
    static var mondayFirst: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }
}

extension DateInterval {
    /// "31/12/2026" hoặc "28/12 – 3/1/2027"; `end` là mốc không tính.
    var dayText: String {
        let calendar = Calendar.current
        func parts(_ date: Date) -> (short: String, year: Int) {
            let c = calendar.dateComponents([.day, .month, .year], from: date)
            return ("\(c.day!)/\(c.month!)", c.year!)
        }
        let (first, last) = (parts(start), parts(end.addingTimeInterval(-1)))
        if first == last { return "\(first.short)/\(first.year)" }
        return first.short + (first.year == last.year ? "" : "/\(first.year)") + " – \(last.short)/\(last.year)"
    }
}

// MARK: - Bộ lọc

enum Period: CaseIterable {
    case all, today, yesterday, thisWeek, lastWeek, last7, last30, thisMonth, lastMonth
    case last3Months, last6Months, thisYear, lastYear, custom

    var name: String {
        switch self {
        case .all: "Toàn bộ thời gian"
        case .today: "Hôm nay"
        case .yesterday: "Hôm qua"
        case .thisWeek: "Tuần này"
        case .lastWeek: "Tuần trước"
        case .last7: "7 ngày qua"
        case .last30: "30 ngày qua"
        case .thisMonth: "Tháng này"
        case .lastMonth: "Tháng trước"
        case .last3Months: "3 tháng qua"
        case .last6Months: "6 tháng qua"
        case .thisYear: "Từ đầu năm"
        case .lastYear: "Năm trước"
        case .custom: "Tùy chọn"
        }
    }

    /// nil với `all` và `custom`.
    func interval(now: Date = Date()) -> DateInterval? {
        let calendar = Calendar.mondayFirst
        let today = calendar.startOfDay(for: now)
        func add(_ unit: Calendar.Component, _ n: Int, _ date: Date) -> Date { calendar.date(byAdding: unit, value: n, to: date)! }
        func whole(_ unit: Calendar.Component, _ offset: Int) -> DateInterval {
            calendar.dateInterval(of: unit, for: add(unit, offset, calendar.dateInterval(of: unit, for: now)!.start))!
        }
        let tomorrow = add(.day, 1, today)
        switch self {
        case .all, .custom: return nil
        case .today: return DateInterval(start: today, end: tomorrow)
        case .yesterday: return DateInterval(start: add(.day, -1, today), end: today)
        case .thisWeek: return whole(.weekOfYear, 0)
        case .lastWeek: return whole(.weekOfYear, -1)
        case .last7: return DateInterval(start: add(.day, -6, today), end: tomorrow)
        case .last30: return DateInterval(start: add(.day, -29, today), end: tomorrow)
        case .thisMonth: return whole(.month, 0)
        case .lastMonth: return whole(.month, -1)
        case .last3Months: return DateInterval(start: whole(.month, -2).start, end: whole(.month, 0).end)
        case .last6Months: return DateInterval(start: whole(.month, -5).start, end: whole(.month, 0).end)
        case .thisYear: return DateInterval(start: whole(.year, 0).start, end: tomorrow)
        case .lastYear: return whole(.year, -1)
        }
    }
}

struct TransactionFilter: Equatable {
    /// "Khác" dùng chung cho thu và chi nên phải kèm loại.
    struct CategoryKey: Hashable {
        var kind: Kind
        var id: String
    }

    var text = ""
    var period = Period.all
    /// Hai ngày của `Period.custom`, tính cả hai.
    var from = Date()
    var to = Date()
    var accountID: UUID?
    var kind: Kind? {
        didSet { if let kind { categories = categories.filter { $0.kind == kind } } }
    }
    /// Rỗng = mọi danh mục.
    var categories: Set<CategoryKey> = []

    /// Số điều kiện đặt trong màn Bộ lọc.
    var count: Int { (kind == nil ? 0 : 1) + categories.count }
    var isActive: Bool { count > 0 || period != .all || accountID != nil }

    func interval(now: Date = Date()) -> DateInterval? {
        guard period == .custom else { return period.interval(now: now) }
        let calendar = Calendar.current
        let last = calendar.startOfDay(for: max(from, to))
        return DateInterval(start: calendar.startOfDay(for: min(from, to)), end: calendar.date(byAdding: .day, value: 1, to: last)!)
    }

    func apply(to book: Book, now: Date = Date()) -> [Transaction] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // "165.000", "165000đ" → tìm theo số tiền; có chữ khác thì chỉ tìm theo tên.
        let isAmount = query.allSatisfy { "0123456789.,đ ".contains($0) }
        let digits = isAmount ? query.filter { ("0"..."9").contains($0) } : ""
        return (interval(now: now).map(book.transactions(in:)) ?? book.transactions).filter { t in
            if let kind, t.kind != kind { return false }
            if let accountID, t.accountID != accountID, t.toAccountID != accountID { return false }
            if !categories.isEmpty,
               t.kind == .transfer || !categories.contains(CategoryKey(kind: t.kind, id: book.category(t.categoryID).id)) {
                return false
            }
            if query.isEmpty { return true }
            if !digits.isEmpty, [t.actual, t.total].contains(where: { String($0).contains(digits) }) { return true }
            var names = [book.title(t), book.accountName(t.accountID)]
            names.append(t.kind == .transfer ? book.accountName(t.toAccountID) : book.category(t.categoryID).name)
            return names.contains { $0.localizedStandardContains(query) }
        }
    }
}

// MARK: - Xu hướng

enum Span: CaseIterable {
    case day, week, month, year

    var name: String {
        switch self {
        case .day: "Ngày"
        case .week: "Tuần"
        case .month: "Tháng"
        case .year: "Năm"
        }
    }

    /// Các lựa chọn số kỳ; mặc định là lựa chọn thứ hai.
    var counts: [Int] {
        switch self {
        case .day: [7, 14, 30]
        case .week: [4, 8, 12, 26]
        case .month: [3, 6, 12, 24]
        case .year: [2, 3, 5]
        }
    }

    private var unit: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }

    /// `count` kỳ liền nhau, kỳ cuối chứa `date`.
    func periods(_ count: Int, until date: Date) -> [DateInterval] {
        let calendar = Calendar.mondayFirst
        let last = calendar.dateInterval(of: unit, for: date)!.start
        return (0..<count).reversed().map {
            calendar.dateInterval(of: unit, for: calendar.date(byAdding: unit, value: -$0, to: last)!)!
        }
    }

    func title(_ period: DateInterval) -> String {
        let c = Calendar.current.dateComponents([.month, .year], from: period.start)
        switch self {
        case .day, .week: return period.dayText
        case .month: return "Tháng \(c.month!)/\(c.year!)"
        case .year: return "Năm \(c.year!)"
        }
    }

    /// Nhãn dưới cột.
    func label(_ period: DateInterval) -> String {
        let c = Calendar.current.dateComponents([.day, .month, .year], from: period.start)
        switch self {
        case .day, .week: return "\(c.day!)/\(c.month!)"
        case .month: return "\(c.month!)/\(String(c.year! % 100 + 100).dropFirst())"
        case .year: return "\(c.year!)"
        }
    }
}

struct Trend {
    static let maxSlices = 6
    /// Bỏ kỳ trống ở đầu nhưng giữ ít nhất chừng này cột.
    static let minPeriods = 6

    let periods: [DateInterval]
    /// Lớn nhất trước; `category` nil là phần gộp "Còn lại". `amounts` xếp theo `periods`.
    let slices: [(category: Category?, amounts: [Int])]
    let totals: [Int]
    /// Trung bình các kỳ đã kết thúc, bỏ những kỳ trước khi bắt đầu ghi chép; nil khi chưa có kỳ nào như vậy.
    let average: Int?

    init(_ book: Book, _ kind: Kind, _ requested: [DateInterval], now: Date = Date()) {
        let first = book.transactions.map(\.date).min() ?? now
        let unused = requested.prefix { $0.end <= first }.count
        let periods = Array(requested.dropFirst(min(unused, max(0, requested.count - Self.minPeriods))))
        self.periods = periods
        let rows = periods.map { book.breakdown(kind, in: $0) }
        let totals = rows.map { $0.reduce(0) { $0 + $1.amount } }
        self.totals = totals

        var byCategory: [String: (category: Category?, amounts: [Int])] = [:]
        for (i, row) in rows.enumerated() {
            for (category, amount) in row {
                byCategory[category.id, default: (category, Array(repeating: 0, count: periods.count))].amounts[i] = amount
            }
        }
        let sorted = byCategory.sorted {
            ($0.value.amounts.reduce(0, +), $1.key) > ($1.value.amounts.reduce(0, +), $0.key)
        }.map(\.value)
        let top = Array(sorted.prefix(sorted.count > Self.maxSlices ? Self.maxSlices - 1 : Self.maxSlices))
        let rest = totals.indices.map { i in totals[i] - top.reduce(0) { $0 + $1.amounts[i] } }
        slices = top + (sorted.count > top.count ? [(category: nil, amounts: rest)] : [])

        let complete = periods.indices.filter { periods[$0].end <= now && periods[$0].end > first }
        average = complete.isEmpty ? nil : complete.reduce(0) { $0 + totals[$1] } / complete.count
    }
}
