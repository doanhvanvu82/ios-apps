import Foundation

/// Trạng thái màn nhập giao dịch + bàn phím số. Chỉ import Foundation (test trên Linux).
///
/// - Sửa Đơn giá: Thành tiền = Thành tiền thực tế = Đơn giá × Số lượng.
/// - Sửa Số lượng: tính lại như trên, trừ ô nào người dùng đã tự gõ.
/// - Sửa Thành tiền / Thành tiền thực tế: chỉ đổi đúng ô đó.
struct EntryDraft: Identifiable {
    enum Field: CaseIterable { case price, quantity, total, actual }
    enum Key: Hashable { case digit(Int), doubleZero, tripleZero, comma, backspace }

    let id: UUID
    private(set) var kind = Kind.expense
    var name = ""
    var categoryID = Category.other.id
    var accountID: UUID
    var toAccountID: UUID?
    var date = Date()

    private(set) var price = 0
    private(set) var quantityText = "1"
    private(set) var total = 0
    private(set) var actual = 0
    private(set) var totalEdited = false
    private(set) var actualEdited = false
    private(set) var field = Field.price
    /// Vừa chọn ô: phím số đầu tiên thay giá trị cũ thay vì nối vào.
    private(set) var replacesOnType = true

    init(accountID: UUID) {
        id = UUID()
        self.accountID = accountID
    }

    /// `copy`: khoản mới giống `t`, ghi vào hôm nay.
    init(_ t: Transaction, copy: Bool = false) {
        id = copy ? UUID() : t.id
        kind = t.kind
        name = t.name
        categoryID = t.categoryID
        accountID = t.accountID
        toAccountID = t.toAccountID
        date = copy ? Date() : t.date
        price = t.price
        quantityText = Money.quantity(t.quantityMilli).replacingOccurrences(of: ".", with: "")
        total = t.total
        actual = t.actual
        totalEdited = total != computed
        actualEdited = actual != computed
        field = kind == .transfer ? .actual : .price
    }

    var quantityMilli: Int {
        let parts = quantityText.split(separator: ",", omittingEmptySubsequences: false)
        let decimals = parts.count > 1 ? String(parts[1]) : ""
        return (Int(parts[0]) ?? 0) * 1000 + (Int(decimals.padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0)
    }

    /// Đơn giá × Số lượng, làm tròn tới đồng; nil khi vượt giới hạn số chữ số.
    private var computed: Int? {
        let (product, overflow) = price.multipliedReportingOverflow(by: quantityMilli)
        guard !overflow, product < Self.moneyLimit * 1000 else { return nil }
        return (product + 500) / 1000
    }
    private static let moneyLimit = 1_000_000_000_000   // Money.maxDigits chữ số

    var canReset: Bool { price > 0 && (totalEdited || actualEdited) }

    /// Đã gõ gì đáng giữ chưa; chỉ chọn loại, danh mục, tài khoản, ngày thì chưa tính.
    var hasInput: Bool {
        !transaction.name.isEmpty || price > 0 || total > 0 || actual > 0 || quantityMilli != 1000
    }

    mutating func reset() {
        guard let value = computed else { return }
        (total, actual) = (value, value)
        (totalEdited, actualEdited) = (false, false)
        replacesOnType = true
    }

    mutating func select(_ field: Field) {
        self.field = field
        replacesOnType = true
    }

    mutating func selectNext() {
        guard kind != .transfer else { return }
        let all = Field.allCases
        select(all[(all.firstIndex(of: field)! + 1) % all.count])
    }

    /// Chuyển khoản chỉ có một số tiền: dùng ô `actual`, đơn giá = số tiền, số lượng = 1.
    mutating func setKind(_ new: Kind, categoryID: String = Category.other.id) {
        guard new != kind else { return }
        if new == .transfer || kind == .transfer {
            (price, quantityText, total) = (actual, "1", actual)
            (totalEdited, actualEdited) = (false, false)
        }
        kind = new
        if new != .transfer { toAccountID = nil }
        self.categoryID = categoryID
        select(new == .transfer ? .actual : .price)
    }

    /// Điền theo một khoản cũ cùng tên: danh mục và đơn giá; số lượng giữ nguyên.
    mutating func fill(from t: Transaction) {
        name = t.name
        categoryID = t.categoryID
        guard t.price > 0 else { return }
        var next = self
        next.price = t.price
        guard next.computed != nil else { return }
        next.reset()
        self = next
    }

    mutating func press(_ key: Key) {
        var next = self
        guard next.apply(key) else { return }
        next.replacesOnType = false
        self = next
    }

    /// false = phím không hợp lệ (quá dài, tràn số…) → bỏ qua cả thao tác.
    private mutating func apply(_ key: Key) -> Bool {
        switch field {
        case .price:
            guard let value = typed(key, into: price) else { return false }
            price = value
            guard let result = computed else { return false }
            (total, actual) = (result, result)
            (totalEdited, actualEdited) = (false, false)
        case .quantity:
            guard let text = typedQuantity(key) else { return false }
            quantityText = text
            guard let result = computed else { return false }
            // Chưa có đơn giá thì không có gì để tính.
            if price > 0 {
                if !totalEdited { total = result }
                if !actualEdited { actual = result }
            }
        case .total:
            guard let value = typed(key, into: total) else { return false }
            total = value
            totalEdited = true
        case .actual:
            guard let value = typed(key, into: actual) else { return false }
            actual = value
            if kind == .transfer {
                (price, total) = (value, value)
            } else {
                actualEdited = true
            }
        }
        return true
    }

    private func typed(_ key: Key, into value: Int) -> Int? {
        let base = replacesOnType ? 0 : value
        let result: Int
        switch key {
        case .digit(let d): result = base * 10 + d
        case .doubleZero: result = base * 100
        case .tripleZero: result = base * 1000
        case .comma: return nil
        case .backspace: result = value / 10
        }
        return result < Self.moneyLimit ? result : nil
    }

    private func typedQuantity(_ key: Key) -> String? {
        let base = replacesOnType ? "" : quantityText
        var text: String
        switch key {
        case .digit(let d): text = base == "0" ? "\(d)" : base + "\(d)"
        case .doubleZero: text = base.isEmpty || base == "0" ? "0" : base + "00"
        case .tripleZero: text = base.isEmpty || base == "0" ? "0" : base + "000"
        case .comma:
            guard !base.contains(",") else { return nil }
            text = base.isEmpty ? "0," : base + ","
        case .backspace: text = String(quantityText.dropLast())
        }
        if text.isEmpty { text = "0" }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts[0].count <= 6, parts.count < 2 || parts[1].count <= 3 else { return nil }
        return text
    }

    /// Lý do chưa lưu được; nil = hợp lệ.
    var problem: String? {
        if kind == .transfer {
            if actual == 0 { return "Nhập số tiền cần chuyển." }
            if toAccountID == nil { return "Chọn tài khoản nhận." }
            if toAccountID == accountID { return "Tài khoản nhận phải khác tài khoản chuyển." }
            return nil
        }
        if quantityMilli == 0 { return "Số lượng phải lớn hơn 0." }
        if total == 0, actual == 0 { return "Nhập đơn giá hoặc thành tiền." }
        return nil
    }

    var transaction: Transaction {
        var t = Transaction(
            id: id, kind: kind, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            categoryID: categoryID, accountID: accountID, toAccountID: toAccountID, date: date,
            price: price, quantityMilli: quantityMilli, total: total, actual: actual)
        // Không có đơn giá, chỉ gõ một trong hai ô thành tiền → ô còn lại lấy theo.
        if price == 0 {
            if !actualEdited, actual == 0 { t.actual = total }
            if !totalEdited, total == 0 { t.total = actual }
        }
        return t
    }
}
