import Foundation

// Chỉ import Foundation: tools/logic-test biên dịch file này trên Linux.

enum Kind: String, Codable, CaseIterable {
    case expense, income, transfer

    var name: String {
        switch self {
        case .expense: "Chi tiêu"
        case .income: "Thu nhập"
        case .transfer: "Chuyển khoản"
        }
    }
}

/// Tiền là số đồng nguyên; số lượng là phần nghìn (1,5 → 1500) để không dính sai số thập phân.
/// Số dư và báo cáo tính theo `actual` (thành tiền thực tế).
struct Transaction: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: Kind
    var name: String
    var categoryID: String
    var accountID: UUID
    var toAccountID: UUID?
    var date: Date
    var price: Int
    var quantityMilli: Int
    var total: Int
    var actual: Int
}

struct Account: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var openingBalance = 0
    /// nil = chưa chọn (file của bản 1.03 không có trường này).
    var symbol: String?

    var icon: String { symbol ?? (name == "Tiền mặt" ? "banknote.fill" : "building.columns.fill") }
}

struct Category: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var symbol: String
    /// Vị trí trong Theme.palette.
    var color: Int
    var kind: Kind

    /// Danh mục mặc định; id phải giữ nguyên vì file của bản 1.03 tham chiếu tới chúng.
    static let defaults = [
        Category(id: "food", name: "Ăn uống", symbol: "fork.knife", color: 0, kind: .expense),
        Category(id: "transport", name: "Di chuyển", symbol: "car.fill", color: 1, kind: .expense),
        Category(id: "shopping", name: "Mua sắm", symbol: "bag.fill", color: 2, kind: .expense),
        Category(id: "household", name: "Gia dụng", symbol: "basket.fill", color: 3, kind: .expense),
        Category(id: "housing", name: "Nhà ở", symbol: "house.fill", color: 10, kind: .expense),
        Category(id: "bills", name: "Hóa đơn", symbol: "doc.text.fill", color: 4, kind: .expense),
        Category(id: "electricity", name: "Điện", symbol: "bolt.fill", color: 5, kind: .expense),
        Category(id: "water", name: "Nước", symbol: "drop.fill", color: 6, kind: .expense),
        Category(id: "phone", name: "Điện thoại", symbol: "phone.fill", color: 7, kind: .expense),
        Category(id: "entertainment", name: "Giải trí", symbol: "gamecontroller.fill", color: 8, kind: .expense),
        Category(id: "health", name: "Sức khỏe", symbol: "cross.case.fill", color: 9, kind: .expense),
        Category(id: "beauty", name: "Làm đẹp", symbol: "sparkles", color: 8, kind: .expense),
        Category(id: "clothes", name: "Quần áo", symbol: "tshirt.fill", color: 3, kind: .expense),
        Category(id: "education", name: "Giáo dục", symbol: "book.fill", color: 10, kind: .expense),
        Category(id: "travel", name: "Du lịch", symbol: "airplane", color: 1, kind: .expense),
        Category(id: "pets", name: "Thú cưng", symbol: "pawprint.fill", color: 5, kind: .expense),
        Category(id: "gifts", name: "Quà tặng", symbol: "gift.fill", color: 9, kind: .expense),
        Category(id: "salary", name: "Lương", symbol: "banknote.fill", color: 10, kind: .income),
        Category(id: "bonus", name: "Thưởng", symbol: "star.fill", color: 2, kind: .income),
        Category(id: "sales", name: "Bán hàng", symbol: "cart.fill", color: 1, kind: .income),
        Category(id: "investment", name: "Đầu tư", symbol: "chart.line.uptrend.xyaxis", color: 4, kind: .income),
        Category(id: "received", name: "Được tặng", symbol: "gift.fill", color: 8, kind: .income),
    ]
    /// Dùng chung cho thu và chi, luôn có, không nằm trong Book nên không sửa/xóa được.
    static let other = Category(id: "other", name: "Khác", symbol: "square.grid.2x2.fill", color: 11, kind: .expense)
}

/// Giao dịch lặp lại. Lần thứ n luôn tính từ ngày gốc (31/1 → 28/2 → 31/3), không cộng dồn từ lần trước.
struct Recurring: Codable, Identifiable, Equatable {
    enum Every: String, Codable, CaseIterable {
        case week, month
        var name: String { self == .week ? "Hằng tuần" : "Hằng tháng" }
    }

    var id = UUID()
    var every: Every
    var template: Transaction
    var nextIndex = 1

    var nextDate: Date {
        Calendar.current.date(byAdding: every == .week ? .weekOfYear : .month, value: nextIndex, to: template.date)
            ?? .distantFuture
    }

    /// Lưu từ màn sửa; `new.date` là ngày của lần tới. Không đổi lịch thì giữ ngày gốc (31/1 vẫn là cuối tháng).
    func updated(every newEvery: Every, template new: Transaction) -> Recurring {
        var rule = self
        rule.template = new
        if newEvery == every, Calendar.current.isDate(new.date, inSameDayAs: nextDate) {
            rule.template.date = template.date
        } else {
            rule.every = newEvery
            rule.nextIndex = 0
        }
        return rule
    }
}

enum BookError: LocalizedError {
    case newerVersion, invalid(String)

    var errorDescription: String? {
        switch self {
        case .newerVersion: "File được tạo bởi bản MoneyLog mới hơn. Hãy cập nhật app."
        case .invalid(let reason): reason
        }
    }
}

/// Toàn bộ dữ liệu của app, lưu thành một file JSON.
struct Book: Codable, Equatable {
    static let currentVersion = 2

    var schemaVersion = Book.currentVersion
    var accounts = [Account(name: "Tiền mặt"), Account(name: "Ngân hàng")]
    var transactions: [Transaction] = []
    var categories = Category.defaults
    var recurring: [Recurring] = []
    var monthlyBudget: Int?
    /// Có thể trỏ tới tài khoản đã xóa; đọc qua `entryAccountID`.
    var defaultAccountID: UUID?

    /// Tài khoản chọn sẵn khi thêm giao dịch: mặc định, chưa đặt thì theo khoản ghi gần nhất.
    var entryAccountID: UUID {
        accounts.first { $0.id == defaultAccountID }?.id ?? transactions.last?.accountID ?? accounts[0].id
    }

    mutating func put(_ account: Account, isDefault: Bool) {
        if let i = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[i] = account
        } else {
            accounts.append(account)
        }
        if isDefault {
            defaultAccountID = account.id
        } else if defaultAccountID == account.id {
            defaultAccountID = nil
        }
    }

    func category(_ id: String) -> Category {
        categories.first { $0.id == id } ?? .other
    }

    /// Luôn có ít nhất "Khác".
    func categories(for kind: Kind) -> [Category] {
        categories.filter { $0.kind == kind } + [.other]
    }

    mutating func deleteCategory(_ id: String) {
        categories.removeAll { $0.id == id }
        for i in transactions.indices where transactions[i].categoryID == id {
            transactions[i].categoryID = Category.other.id
        }
        for i in recurring.indices where recurring[i].template.categoryID == id {
            recurring[i].template.categoryID = Category.other.id
        }
    }

    func title(_ t: Transaction) -> String {
        if !t.name.isEmpty { return t.name }
        return t.kind == .transfer ? t.kind.name : category(t.categoryID).name
    }

    /// Các khoản gần nhất có tên chứa `text`, mỗi tên một khoản.
    func suggestions(_ text: String, kind: Kind) -> [Transaction] {
        var seen = Set<String>()
        return Array(transactions.filter { $0.kind == kind && !$0.name.isEmpty && $0.name != text }
            .filter { text.isEmpty || $0.name.localizedStandardContains(text) }
            .sorted { $0.date > $1.date }
            .filter { seen.insert($0.name.lowercased()).inserted }
            .prefix(6))
    }

    /// Thêm các giao dịch định kỳ đã tới ngày, trả về số giao dịch đã thêm.
    /// Mỗi lần tối đa 120 khoản một quy tắc; phần còn lại thêm ở lần gọi sau.
    mutating func addDueRecurring(now: Date = Date()) -> Int {
        var added = 0
        for i in recurring.indices {
            for _ in 0..<120 {
                let date = recurring[i].nextDate
                guard Calendar.current.startOfDay(for: date) <= now else { break }
                var t = recurring[i].template
                t.id = UUID()
                t.date = date
                transactions.append(t)
                recurring[i].nextIndex += 1
                added += 1
            }
        }
        return added
    }

    func accountName(_ id: UUID?) -> String {
        accounts.first { $0.id == id }?.name ?? "?"
    }

    func isUsed(_ account: Account) -> Bool {
        transactions.contains { $0.accountID == account.id || $0.toAccountID == account.id }
            || recurring.contains { $0.template.accountID == account.id || $0.template.toAccountID == account.id }
    }

    func balance(of account: Account) -> Int {
        transactions.reduce(account.openingBalance) { sum, t in
            var sum = sum
            if t.accountID == account.id { sum += t.kind == .income ? t.actual : -t.actual }
            if t.kind == .transfer, t.toAccountID == account.id { sum += t.actual }
            return sum
        }
    }

    func transactions(in month: DateInterval) -> [Transaction] {
        // DateInterval.contains tính cả mốc cuối → giao dịch 0h ngày 1 sẽ lọt vào hai tháng.
        transactions.filter { $0.date >= month.start && $0.date < month.end }
    }

    func sum(_ kind: Kind, in month: DateInterval) -> Int {
        transactions(in: month).filter { $0.kind == kind }.reduce(0) { $0 + $1.actual }
    }

    /// Kỳ để so sánh: tháng trước; nếu `month` là tháng này thì chỉ tới cùng ngày với hôm nay.
    static func previousPeriod(of month: Date, now: Date = Date()) -> DateInterval {
        let calendar = Calendar.current
        let current = calendar.dateInterval(of: .month, for: month)!
        let start = calendar.date(byAdding: .month, value: -1, to: current.start)!
        guard now >= current.start, now < current.end else { return DateInterval(start: start, end: current.start) }
        let end = calendar.date(byAdding: .day, value: calendar.component(.day, from: now), to: start)!
        return DateInterval(start: start, end: min(end, current.start))
    }

    /// Phần trăm thay đổi so với kỳ trước; nil khi kỳ trước chưa có gì để so.
    func change(_ kind: Kind, month: Date, now: Date = Date()) -> Int? {
        let before = sum(kind, in: Self.previousPeriod(of: month, now: now))
        guard before > 0 else { return nil }
        let after = sum(kind, in: Calendar.current.dateInterval(of: .month, for: month)!)
        return Int((Double(after - before) / Double(before) * 100).rounded())
    }

    func breakdown(_ kind: Kind, in month: DateInterval) -> [(category: Category, amount: Int)] {
        Dictionary(grouping: transactions(in: month).filter { $0.kind == kind }, by: { category($0.categoryID).id })
            .map { (category: category($0.key), amount: $0.value.reduce(0) { $0 + $1.actual }) }
            .filter { $0.amount > 0 }
            .sorted { ($0.amount, $1.category.id) > ($1.amount, $0.category.id) }
    }

    func csv() -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm"
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let rows = transactions.sorted { $0.date < $1.date }.map { t in
            [
                format.string(from: t.date), t.kind.name, quote(t.name),
                t.kind == .transfer ? "" : quote(category(t.categoryID).name),
                quote(accountName(t.accountID)), t.toAccountID == nil ? "" : quote(accountName(t.toAccountID)),
                "\(t.price)", Money.quantity(t.quantityMilli).replacingOccurrences(of: ",", with: "."),
                "\(t.total)", "\(t.actual)",
            ].joined(separator: ",")
        }
        // BOM để Excel đọc đúng tiếng Việt.
        return "\u{FEFF}Ngày,Loại,Tên,Danh mục,Tài khoản,Đến tài khoản,Đơn giá,Số lượng,Thành tiền,Thành tiền thực tế\n"
            + rows.map { $0 + "\n" }.joined()
    }

    /// File hỏng được đổi tên giữ lại chứ không bị ghi đè; đổi tên không được thì ném lỗi để app không ghi.
    /// `old` là chỗ lưu của bản 1.20 trở về trước: file ở đó được chuyển sang `url` nếu `url` chưa có; file hỏng cũng giữ ở đó.
    static func load(from url: URL, movingFrom old: URL? = nil) throws -> (book: Book, movedTo: URL?) {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let old, !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: old.path) {
            try FileManager.default.moveItem(at: old, to: url)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return (Book(), nil) }
        do {
            return (try JSONDecoder().decode(Book.self, from: Data(contentsOf: url)), nil)
        } catch BookError.newerVersion {
            throw BookError.newerVersion   // file tốt, chỉ là app cũ: không đụng vào
        } catch {
            let backup = (old ?? url).deletingPathExtension()
                .appendingPathExtension("loi-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: url, to: backup)
            return (Book(), backup)
        }
    }

    func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// Đọc file sao lưu do người dùng chọn; ném lỗi thay vì nhận dữ liệu sai.
    static func restore(_ data: Data) throws -> Book {
        let book: Book
        do {
            book = try JSONDecoder().decode(Book.self, from: data)
        } catch is DecodingError {
            throw BookError.invalid("Đây không phải file sao lưu của MoneyLog.")
        }
        if let problem = book.problem { throw BookError.invalid("File sao lưu bị lỗi: \(problem)") }
        return book
    }

    private var problem: String? {
        func duplicated<ID: Hashable>(_ ids: [ID]) -> Bool { Set(ids).count != ids.count }
        if duplicated(accounts.map(\.id)) || duplicated(transactions.map(\.id))
            || duplicated(categories.map(\.id)) || duplicated(recurring.map(\.id)) {
            return "có mục bị trùng."
        }
        let money = 0..<1_000_000_000_000
        let accountIDs = Set(accounts.map(\.id))
        for t in transactions + recurring.map(\.template) {
            if !accountIDs.contains(t.accountID) { return "có giao dịch thuộc tài khoản không tồn tại." }
            if t.kind == .transfer {
                guard let to = t.toAccountID, to != t.accountID, accountIDs.contains(to) else {
                    return "có khoản chuyển sai tài khoản nhận."
                }
            }
            // Ngoài khoảng này thì cộng dồn có thể tràn số và làm app crash.
            guard [t.price, t.total, t.actual].allSatisfy(money.contains), (0..<1_000_000_000).contains(t.quantityMilli),
                  abs(t.date.timeIntervalSince1970) < 100_000_000_000
            else { return "có giao dịch với số tiền, số lượng hoặc ngày không hợp lệ." }
        }
        guard accounts.allSatisfy({ money.contains(abs($0.openingBalance.clamped)) }), money.contains(monthlyBudget ?? 0),
              recurring.allSatisfy({ (0..<100_000).contains($0.nextIndex) })
        else { return "có số dư, ngân sách hoặc lịch lặp không hợp lệ." }
        return nil
    }
}

private extension Int {
    /// abs(Int.min) sẽ crash.
    var clamped: Int { Swift.max(self, -Int.max) }
}

extension Book {
    /// File v1 chưa có danh mục, định kỳ, ngân sách.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .schemaVersion) <= Self.currentVersion else { throw BookError.newerVersion }
        self.init(
            accounts: try c.decode([Account].self, forKey: .accounts),
            transactions: try c.decode([Transaction].self, forKey: .transactions),
            categories: try c.decodeIfPresent([Category].self, forKey: .categories) ?? Category.defaults,
            recurring: try c.decodeIfPresent([Recurring].self, forKey: .recurring) ?? [],
            monthlyBudget: try c.decodeIfPresent(Int.self, forKey: .monthlyBudget),
            defaultAccountID: try c.decodeIfPresent(UUID.self, forKey: .defaultAccountID))
        // App luôn cần một tài khoản để ghi vào.
        if accounts.isEmpty { accounts = Book().accounts }
    }
}

enum Money {
    static let maxDigits = 12

    static func text(_ value: Int) -> String { grouped(value) + "đ" }

    static func grouped(_ value: Int) -> String {
        var out = ""
        for (i, c) in String(value.magnitude).reversed().enumerated() {
            if i > 0, i % 3 == 0 { out.append(".") }
            out.append(c)
        }
        return (value < 0 ? "-" : "") + String(out.reversed())
    }

    /// Dạng ngắn cho trục biểu đồ: 1,2tr.
    static func short(_ value: Int) -> String {
        for (unit, suffix) in [(1_000_000_000, "tỷ"), (1_000_000, "tr"), (1000, "k")] where value.magnitude >= unit {
            return quantity(value / (unit / 10) * 100) + suffix
        }
        return grouped(value)
    }

    /// Đọc số tiền gõ tự do ("-1.200.000đ"); chuỗi không có chữ số là 0.
    static func parse(_ text: String) -> Int {
        let digits = text.filter { ("0"..."9").contains($0) }.prefix(maxDigits)
        return (Int(digits) ?? 0) * (text.hasPrefix("-") ? -1 : 1)
    }

    static func quantity(_ milli: Int) -> String {
        guard milli % 1000 != 0 else { return grouped(milli / 1000) }
        var decimals = String(String(milli % 1000 + 1000).dropFirst())
        while decimals.hasSuffix("0") { decimals.removeLast() }
        return "\(grouped(milli / 1000)),\(decimals)"
    }
}
