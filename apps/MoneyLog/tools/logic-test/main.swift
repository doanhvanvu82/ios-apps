import Foundation

func check<T: Equatable>(_ got: T, _ want: T, _ what: String, line: Int = #line) {
    guard got == want else {
        print("❌ dòng \(line): \(what): được \(got), cần \(want)")
        exit(1)
    }
}

let cash = Account(name: "Tiền mặt", openingBalance: 100_000)
let bank = Account(name: "Ngân \"hàng\", A")

extension EntryDraft {
    mutating func type(_ field: Field, _ keys: String) {
        select(field)
        for c in keys { press(c == "," ? .comma : c == "<" ? .backspace : c == "k" ? .tripleZero : c == "h" ? .doubleZero : .digit(c.wholeNumberValue!)) }
    }
    var numbers: [Int] { [price, quantityMilli, total, actual] }
}

// Số lượng mặc định 1, sửa đơn giá → cả hai thành tiền
var d = EntryDraft(accountID: cash.id)
check(d.numbers, [0, 1000, 0, 0], "mặc định")
d.type(.price, "2k")
check(d.numbers, [2000, 1000, 2000, 2000], "đơn giá")
d.type(.quantity, "4")
check(d.numbers, [2000, 4000, 8000, 8000], "số lượng gõ đè số 1")
// Sửa riêng từng ô
d.type(.actual, "7k")
check(d.numbers, [2000, 4000, 8000, 7000], "chỉ đổi thực tế")
d.type(.quantity, "5")
check(d.numbers, [2000, 5000, 10000, 7000], "giữ thực tế đã gõ tay")
d.type(.total, "9k")
check(d.numbers, [2000, 5000, 9000, 7000], "chỉ đổi thành tiền")
// Mở lại giao dịch: không tính lại, vẫn nhớ ô đã sửa
var again = EntryDraft(d.transaction)
check(again.transaction, d.transaction, "mở lại giữ nguyên")
check([again.totalEdited, again.actualEdited], [true, true], "cờ đã sửa")
again.reset()
check(again.numbers, [2000, 5000, 10000, 10000], "tính lại")
d.type(.price, "3k")
check(d.numbers, [3000, 5000, 15000, 15000], "sửa đơn giá luôn tính lại cả hai")

// Số lượng lẻ, làm tròn, xoá
d.type(.quantity, "1,255")
check(d.quantityText, "1,255", "tối đa 3 số lẻ")
d.press(.digit(9))
check(d.numbers, [3000, 1255, 3765, 3765], "số lẻ thứ 4 bị bỏ")
d.type(.price, "333")
check(d.total, 418, "làm tròn 417,915")
d.type(.quantity, "<<<<<<<")
check([d.quantityMilli, d.total], [0, 0], "xoá hết")
check(d.problem != nil, true, "số lượng 0 không lưu được")
d.type(.quantity, ",5")
check([d.quantityMilli, d.total], [500, 167], "0,5")
check([1000, 1500, 50, 1_234_000].map(Money.quantity), ["1", "1,5", "0,05", "1.234"], "hiện số lượng")

// Phím 00
var hundreds = EntryDraft(accountID: cash.id)
hundreds.type(.price, "h15h")
check(hundreds.numbers, [1500, 1000, 1500, 1500], "00 ở ô tiền")
hundreds.type(.price, "9999999999h")
check(hundreds.price, 999_999_999_900, "00 vừa đủ 12 chữ số")
hundreds.press(.doubleZero)
check(hundreds.price, 999_999_999_900, "00 quá dài thì bỏ qua")

// Tràn số: phím bị bỏ qua, không crash
d.type(.quantity, "999999")
d.type(.price, "999999999999")
check(d.total < 1_000_000_000_000, true, "chặn tràn")
check(d.problem, nil, "vẫn hợp lệ")

// Chỉ gõ thành tiền
var only = EntryDraft(accountID: cash.id)
check(only.problem != nil, true, "trống")
only.type(.total, "50k")
check(only.actual, 0, "không lan khi đang gõ")
check(only.transaction.actual, 50_000, "lưu thì thực tế = thành tiền")
only.type(.actual, "0")
check(only.transaction.actual, 0, "miễn phí do người dùng gõ 0")

// Chuyển khoản
var move = EntryDraft(accountID: cash.id)
move.type(.price, "30k")
move.setKind(.transfer)
check(move.actual, 30_000, "giữ số tiền khi đổi loại")
check(move.problem != nil, true, "thiếu tài khoản nhận")
move.toAccountID = cash.id
check(move.problem != nil, true, "trùng tài khoản")
move.toAccountID = bank.id
check(move.problem, nil, "chuyển khoản hợp lệ")
var back = move
back.setKind(.expense)
check(back.numbers, [30_000, 1000, 30_000, 30_000], "đổi lại chi tiêu")
check(back.toAccountID, nil, "bỏ tài khoản nhận")

// Số dư + báo cáo tính theo thực tế, chuyển khoản không tính vào thu/chi
var spend = EntryDraft(accountID: cash.id)
spend.categoryID = "food"
spend.name = "Cay \"cay\", x4"
spend.type(.price, "2k")
spend.type(.quantity, "4")
spend.type(.actual, "7k")
var earn = EntryDraft(accountID: bank.id)
earn.setKind(.income)
earn.type(.price, "500k")
var book = Book(accounts: [cash, bank], transactions: [spend, move, earn].map(\.transaction))
let month = Calendar.current.dateInterval(of: .month, for: Date())!
check(book.accounts.map(book.balance), [63_000, 530_000], "số dư")
check([book.sum(.expense, in: month), book.sum(.income, in: month)], [7000, 500_000], "thu chi")
check(book.breakdown(.expense, in: month).map(\.amount), [7000], "theo danh mục")
let previous = Calendar.current.dateInterval(of: .month, for: month.start.addingTimeInterval(-1))!
book.transactions[0].date = month.start
check(book.sum(.expense, in: previous), 0, "0h ngày 1 thuộc tháng mới")
check(book.csv().contains("\"Cay \"\"cay\"\", x4\",\"Ăn uống\",\"Tiền mặt\",,2000,4,8000,7000"), true, "CSV")

// File: ghi/đọc lại, file hỏng được giữ lại
let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }
let file = dir.appendingPathComponent("MoneyLog.json")
check(try Book.load(from: file).book.accounts.count, 2, "lần mở đầu")
try book.save(to: file)
check(try Book.load(from: file).book, book, "đọc lại")
try Data("hỏng".utf8).write(to: file)
let moved = try Book.load(from: file).movedTo
check(try String(contentsOf: moved!, encoding: .utf8), "hỏng", "giữ file hỏng")

// Chuyển file từ Documents sang chỗ app Tệp không thấy
let visible = dir.appendingPathComponent("Documents.json")
let hidden = dir.appendingPathComponent("Support/MoneyLog.json")
check(try Book.load(from: hidden, movingFrom: visible).book.transactions.count, 0, "cài mới, chưa có file nào")
try book.save(to: hidden)   // thư mục đã được tạo
try FileManager.default.removeItem(at: hidden)
try book.save(to: visible)
check(try Book.load(from: hidden, movingFrom: visible).book, book, "chuyển chỗ giữ nguyên dữ liệu")
check(FileManager.default.fileExists(atPath: visible.path), false, "không còn file ở chỗ cũ")
try Book().save(to: visible)
check(try Book.load(from: hidden, movingFrom: visible).book, book, "đã chuyển rồi thì không nhận file ở chỗ cũ")
try Data("hỏng".utf8).write(to: hidden)
let kept = try Book.load(from: hidden, movingFrom: visible).movedTo
check(kept?.deletingLastPathComponent().path, dir.path, "file hỏng giữ ở chỗ người dùng thấy")

// File của bản 1.03 (v1): đọc được, có sẵn danh mục
let v1 = """
{"schemaVersion":1,"accounts":[{"id":"\(cash.id)","name":"Tiền mặt","openingBalance":5}],"transactions":[{"id":"\(UUID())",\
"kind":"expense","name":"","categoryID":"food","accountID":"\(cash.id)","date":788918400,"price":2000,"quantityMilli":1000,"total":2000,"actual":2000}]}
"""
try Data(v1.utf8).write(to: file)
let old = try Book.load(from: file)
check(old.movedTo, nil, "v1 không bị coi là hỏng")
check(old.book.title(old.book.transactions[0]), "Ăn uống", "danh mục v1")
check([old.book.schemaVersion, old.book.categories.count, old.book.balance(of: old.book.accounts[0])], [2, 22, -1995], "nâng cấp v1")

// File của bản mới hơn: từ chối và không đụng vào
let v3 = v1.replacingOccurrences(of: ":1,\"acc", with: ":3,\"acc")
try Data(v3.utf8).write(to: file)
do { _ = try Book.load(from: file); check(true, false, "phải từ chối v3") } catch BookError.newerVersion {}
check(try String(contentsOf: file, encoding: .utf8), v3, "file v3 còn nguyên")

// Khôi phục
func rejected(_ change: (inout Book) -> Void) -> Bool {
    var bad = book
    change(&bad)
    return (try? Book.restore(JSONEncoder().encode(bad))) == nil
}
check(rejected { _ in }, false, "bản sao lưu tốt")
check(rejected { $0.transactions[0].accountID = UUID() }, true, "tài khoản lạ")
check(rejected { $0.transactions[1].toAccountID = cash.id }, true, "chuyển cho chính nó")
check(rejected { $0.transactions.append($0.transactions[0]) }, true, "trùng id")
check(rejected { $0.transactions[0].actual = .max }, true, "số quá lớn")
check(rejected { $0.accounts[0].openingBalance = .min }, true, "số dư quá lớn")
check((try? Book.restore(Data("[]".utf8))) == nil, true, "không phải file sao lưu")

// Danh mục
var edited = book
edited.recurring = [Recurring(every: .month, template: book.transactions[0])]
edited.deleteCategory("food")
check([edited.transactions[0].categoryID, edited.recurring[0].template.categoryID], ["other", "other"], "xóa danh mục")
check(edited.breakdown(.expense, in: month).map(\.category.name), ["Khác"], "báo cáo sau khi xóa danh mục")

// Định kỳ
func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date { Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
var rent = book.transactions[0]
rent.date = day(2026, 1, 31)
var monthly = Book(accounts: [cash, bank], recurring: [Recurring(every: .month, template: rent)])
check(monthly.addDueRecurring(now: day(2026, 2, 27)), 0, "chưa tới ngày")
check(monthly.addDueRecurring(now: day(2026, 6, 30, 1)), 5, "bù 5 tháng, tính cả hôm nay")
check(monthly.addDueRecurring(now: day(2026, 6, 30)), 0, "không thêm trùng")
check(monthly.transactions.map(\.date), [day(2026, 2, 28), day(2026, 3, 31), day(2026, 4, 30), day(2026, 5, 31), day(2026, 6, 30)], "ngày cuối tháng")
check(monthly.isUsed(cash), true, "tài khoản đang dùng")
var weekly = Book(accounts: [cash], recurring: [Recurring(every: .week, template: rent)])
check(weekly.addDueRecurring(now: day(2036, 1, 1)), 120, "giới hạn mỗi lần")

// Lịch tạo từ màn định kỳ: lần đầu đúng ngày đã chọn
var fresh = Book(accounts: [cash], recurring: [Recurring(every: .month, template: rent, nextIndex: 0).updated(every: .month, template: rent)])
check(fresh.addDueRecurring(now: day(2026, 1, 31)), 1, "ghi ngay lần đầu")
check(fresh.transactions.map(\.date), [day(2026, 1, 31)], "ngày bắt đầu")
// Sửa số tiền: lịch giữ nguyên, 28/2 vẫn quay lại 31/3
let rule = fresh.recurring[0]
var changedRent = rent
(changedRent.date, changedRent.actual) = (rule.nextDate, 9000)
fresh.recurring[0] = rule.updated(every: .month, template: changedRent)
check(fresh.addDueRecurring(now: day(2026, 3, 31)), 2, "sửa số tiền không ghi trùng")
check(fresh.transactions.map(\.date), [day(2026, 1, 31), day(2026, 2, 28), day(2026, 3, 31)], "giữ ngày cuối tháng")
check(fresh.transactions.map(\.actual), [7000, 9000, 9000], "số tiền mới chỉ áp dụng về sau")
// Đổi ngày hoặc chu kỳ: tính lại từ ngày mới
changedRent.date = day(2026, 4, 10)
check(rule.updated(every: .month, template: changedRent).nextDate, day(2026, 4, 10), "đổi ngày")
changedRent.date = rule.nextDate
let toWeekly = rule.updated(every: .week, template: changedRent)
check([toWeekly.nextDate, toWeekly.template.date], [day(2026, 2, 28), day(2026, 2, 28)], "đổi chu kỳ")

// So với kỳ trước: tháng này chỉ so tới cùng ngày, tháng cũ so cả tháng
func spent(_ amount: Int, _ date: Date) -> Transaction {
    var t = book.transactions[0]
    (t.id, t.actual, t.date) = (UUID(), amount, date)
    return t
}
let compared = Book(accounts: [cash, bank], transactions: [
    spent(100, day(2026, 2, 10, 23)), spent(300, day(2026, 2, 11, 0)), spent(150, day(2026, 3, 5)),
])
check(compared.change(.expense, month: day(2026, 3, 1), now: day(2026, 3, 10)), 50, "cùng kỳ")
check(compared.change(.expense, month: day(2026, 3, 1), now: day(2026, 5, 1)), -63, "cả tháng")
check(compared.change(.expense, month: day(2026, 2, 1), now: day(2026, 3, 10)), nil, "kỳ trước trống")
check(Book.previousPeriod(of: day(2026, 3, 1), now: day(2026, 3, 31)).end, day(2026, 3, 1, 0), "31/3 so hết tháng 2")

// Chỉ chọn loại, danh mục, tài khoản, ngày thì chưa coi là đã nhập
var untouched = EntryDraft(accountID: cash.id)
for kind in [Kind.income, .transfer, .expense] {
    untouched.setKind(kind)
    check(untouched.hasInput, false, "chuyển sang \(kind.name)")
}
(untouched.categoryID, untouched.accountID, untouched.date) = ("food", bank.id, day(2026, 1, 1))
untouched.name = "  "
check(untouched.hasInput, false, "chưa nhập gì")
var named = untouched
named.name = "Cay cay"
check(named.hasInput, true, "có tên")
for field in EntryDraft.Field.allCases {
    var typed = untouched
    typed.type(field, "2")
    check(typed.hasInput, true, "có số ở \(field)")
}

// Tài khoản mặc định: chỉ một, chuyển được, bỏ được, xóa tài khoản thì quay về cách cũ
var preferred = Book(accounts: [cash, bank])
check(preferred.entryAccountID, cash.id, "chưa đặt, chưa có giao dịch")
preferred.transactions = [spent(1, day(2026, 1, 1))]
preferred.put(bank, isDefault: true)
check(preferred.entryAccountID, bank.id, "mặc định thắng khoản gần nhất")
check(try JSONDecoder().decode(Book.self, from: JSONEncoder().encode(preferred)), preferred, "lưu mặc định")
preferred.put(cash, isDefault: true)
check(preferred.defaultAccountID, cash.id, "chuyển mặc định")
preferred.put(bank, isDefault: false)
check(preferred.defaultAccountID, cash.id, "lưu tài khoản khác không làm mất mặc định")
preferred.put(cash, isDefault: false)
check(preferred.defaultAccountID, nil, "bỏ mặc định")
let extra = Account(name: "Ví")
preferred.put(extra, isDefault: true)
check([preferred.accounts.count, preferred.entryAccountID == extra.id ? 1 : 0], [3, 1], "tài khoản mới làm mặc định")
preferred.accounts.removeAll { $0.id == extra.id }
check(preferred.entryAccountID, cash.id, "mặc định đã bị xóa")

// Google Drive: đọc ngày có/không có phần lẻ giây, chỉ ghi đè file hôm nay của máy này, giữ 30 bản
struct Listing: Decodable { var files: [DriveFile] }
let listing = try DriveAPI.decode(Listing.self, Data("""
{"files":[{"id":"a","createdTime":"2026-12-31T02:17:00.123Z","modifiedTime":"2026-12-31T02:18:00Z","appProperties":{"count":"12"}},\
{"id":"b","createdTime":"2026-12-30T02:17:00.123Z","modifiedTime":"2026-12-30T02:17:00.123Z"}]}
""".utf8)).files
check(listing.map(\.count), ["12", "?"], "số giao dịch")
check(listing[0].modifiedTime.timeIntervalSince(listing[1].createdTime) > 86400, true, "ngày của Drive")
let today = listing[0].createdTime
check(DriveAPI.reusable(listing, id: "a", now: today)?.id, "a", "ghi đè bản hôm nay")
check(DriveAPI.reusable(listing, id: "b", now: today)?.id, nil, "không đè bản hôm qua")
check(DriveAPI.reusable(listing, id: nil, now: today)?.id, nil, "vừa cài lại thì tạo file mới")
check(DriveAPI.reusable(listing, id: "c", now: today)?.id, nil, "file đã bị xóa trên Drive")
let many = (0..<32).map { DriveFile(id: "\($0)", createdTime: today.addingTimeInterval(Double($0)), modifiedTime: today) }
check(DriveAPI.outdated(many).map(\.id), ["1", "0"], "dọn bản cũ nhất")
check(DriveAPI.outdated(listing).count, 0, "chưa đủ 30 bản thì không dọn")
check(String(decoding: try DriveAPI.multipart(meta: ["a": 1], json: Data("{}".utf8), boundary: "X"), as: UTF8.self),
      "--X\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"a\":1}\r\n--X\r\nContent-Type: application/json\r\n\r\n{}\r\n--X--\r\n", "multipart")

// Mốc thời gian: thứ Năm 31/12/2026
let now = day(2026, 12, 31)
func range(_ p: Period, _ at: Date = now) -> String { p.interval(now: at)!.dayText }
check(Period.all.interval(now: now), nil, "toàn bộ")
check([.today, .yesterday, .thisWeek, .lastWeek].map { range($0) },
      ["31/12/2026", "30/12/2026", "28/12/2026 – 3/1/2027", "21/12 – 27/12/2026"], "ngày, tuần từ thứ Hai")
check([.last7, .last30, .thisMonth, .lastMonth].map { range($0) },
      ["25/12 – 31/12/2026", "2/12 – 31/12/2026", "1/12 – 31/12/2026", "1/11 – 30/11/2026"], "tháng")
check([.last3Months, .last6Months, .thisYear, .lastYear].map { range($0) },
      ["1/10 – 31/12/2026", "1/7 – 31/12/2026", "1/1 – 31/12/2026", "1/1 – 31/12/2025"], "nhiều tháng, năm")
check(range(.lastMonth, day(2026, 3, 31)), "1/2 – 28/2/2026", "tháng trước của 31/3")

// Bộ lọc
func entry(_ kind: Kind, _ name: String, _ category: String, _ amount: Int, _ date: Date, to: UUID? = nil) -> Transaction {
    Transaction(kind: kind, name: name, categoryID: category, accountID: cash.id, toAccountID: to, date: date,
                price: amount, quantityMilli: 1000, total: amount, actual: amount)
}
let ledger = Book(accounts: [cash, bank], transactions: [
    entry(.expense, "Lẩu ếch", "food", 165_000, day(2026, 12, 30)),
    entry(.expense, "Linh tinh", "other", 20_000, day(2026, 12, 31, 0)),
    entry(.income, "Bo thêm", "other", 230, day(2026, 11, 30, 23)),
    entry(.transfer, "", "other", 50_000, day(2026, 12, 1), to: bank.id),
    entry(.income, "", "salary", 7_200_000, day(2026, 12, 5)),
])
func found(_ change: (inout TransactionFilter) -> Void) -> [Int] {
    var filter = TransactionFilter()
    change(&filter)
    return filter.apply(to: ledger, now: now).map(\.actual)
}
check(found { _ in }.count, 5, "không lọc")
check(found { $0.text = " lẩu " }, [165_000], "tên")
check([found { $0.text = "165.000" }, found { $0.text = "165000đ" }], [[165_000], [165_000]], "số tiền")
check(found { $0.text = "lương" }, [7_200_000], "tên danh mục")
check(found { $0.text = "khác" }, [20_000, 230], "chuyển khoản không có danh mục Khác")
check(found { $0.period = .today }, [20_000], "hôm nay tính từ 0h")
check(found { ($0.period, $0.from, $0.to) = (.custom, day(2026, 12, 1), day(2026, 11, 30)) }, [230, 50_000], "ngày chọn ngược")
check(found { $0.accountID = bank.id }, [50_000], "tài khoản nhận chuyển khoản")
check(found { $0.kind = .transfer }, [50_000], "loại")
check(found { $0.categories = [.init(kind: .income, id: "other")] }, [230], "Khác của thu, không lẫn chi")
check(found { $0.categories = [.init(kind: .expense, id: "food"), .init(kind: .income, id: "salary")] }, [165_000, 7_200_000], "nhiều danh mục")
var switched = TransactionFilter(categories: [.init(kind: .expense, id: "food")])
switched.kind = .income
check([switched.categories.count, switched.count], [0, 1], "đổi loại thì bỏ danh mục của loại khác")

// Xu hướng
check(Span.month.periods(3, until: now).map(Span.month.label), ["10/26", "11/26", "12/26"], "nhãn tháng")
check(Span.week.periods(2, until: now).map(Span.week.label), ["21/12", "28/12"], "nhãn tuần")
for span in Span.allCases {
    for n in span.counts {
        let periods = span.periods(n, until: now)
        check(Set(periods.map(span.label)).count, n, "nhãn không trùng: \(n) \(span.name)")
        check(zip(periods, periods.dropFirst()).allSatisfy { $0.end == $1.start }, true, "kỳ liền nhau: \(n) \(span.name)")
        check(now >= periods[n - 1].start && now < periods[n - 1].end, true, "kỳ cuối chứa hôm nay")
    }
}
let trendBook = Book(accounts: [cash], transactions: [
    entry(.expense, "", "food", 100, day(2026, 10, 9)), entry(.expense, "", "water", 300, day(2026, 11, 9)),
    entry(.expense, "", "food", 900, day(2026, 12, 9)),
])
let trend = Trend(trendBook, .expense, Span.month.periods(6, until: now), now: now)
check(trend.totals, [0, 0, 0, 100, 300, 900], "tổng từng kỳ")
check(trend.slices.map { $0.category?.id }, ["food", "water"], "danh mục lớn trước")
check(trend.slices.map(\.amounts), [[0, 0, 0, 100, 0, 900], [0, 0, 0, 0, 300, 0]], "từng danh mục")
check(trend.average, 200, "trung bình bỏ tháng này và các tháng chưa ghi chép")
check(Trend(trendBook, .expense, Span.month.periods(24, until: now), now: now).totals, trend.totals, "bỏ kỳ trống ở đầu, giữ ít nhất 6")
var longer = trendBook
longer.transactions.append(entry(.income, "", "salary", 5, day(2026, 3, 26)))
let cut = Trend(longer, .expense, Span.month.periods(24, until: now), now: now)
check([cut.periods.count, cut.totals.reduce(0, +)], [10, 1300], "24 tháng nhưng ghi từ tháng 3")
check(cut.periods.first.map(Span.month.label), "3/26", "bắt đầu từ tháng ghi đầu tiên")
let wide = Book(accounts: [cash], transactions: Category.defaults.prefix(8).enumerated().map {
    entry(.expense, "", $1.id, 100 - $0, day(2026, 12, 9))
})
let folded = Trend(wide, .expense, Span.month.periods(1, until: now), now: now)
check([folded.slices.count, folded.slices[5].amounts[0]], [6, 95 + 94 + 93], "gộp phần còn lại")
check(folded.slices[5].category?.id, nil, "phần còn lại không phải danh mục")
check(folded.average, nil, "chưa có kỳ nào kết thúc")

// Gợi ý + nhân bản
check(book.suggestions("CAY", kind: .expense).map(\.price), [2000], "gợi ý theo tên")
var filled = EntryDraft(accountID: cash.id)
filled.type(.quantity, "3")
filled.fill(from: book.transactions[0])
check(filled.numbers, [2000, 3000, 6000, 6000], "điền theo gợi ý")
let copy = EntryDraft(book.transactions[0], copy: true)
check([copy.numbers, [copy.id == book.transactions[0].id ? 1 : 0]], [[2000, 4000, 8000, 7000], [0]], "nhân bản")

check([950, 1500, 1_250_000, 2_000_000_000, -300_000].map(Money.short), ["950", "1,5k", "1,2tr", "2tỷ", "-300k"], "dạng ngắn")
check(["-1.200.000đ", "", "5k"].map(Money.parse), [-1_200_000, 0, 5], "đọc số tiền")
check(Money.text(-1_234_567), "-1.234.567đ", "hiện số tiền")
print("✅ MoneyLog logic OK")
