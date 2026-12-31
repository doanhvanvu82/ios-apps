import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // tools/logic-test biên dịch file này trên Linux
#endif

/// Một bản sao lưu trên Google Drive.
struct DriveFile: Decodable, Identifiable {
    var id: String
    var createdTime: Date
    var modifiedTime: Date
    var appProperties: [String: String]?

    /// Số giao dịch trong bản sao lưu, để chọn đúng bản khi khôi phục.
    var count: String { appProperties?["count"] ?? "?" }
}

struct DriveError: LocalizedError {
    var status = 0
    var message: String
    var errorDescription: String? { message }
}

/// Các lệnh Google Drive v3 cần cho sao lưu. Quyền `drive.file` nên chỉ thấy file do app tạo.
struct DriveAPI {
    static let keep = 30

    let token: String

    /// Các bản cần dọn: chỉ giữ `keep` bản mới nhất.
    static func outdated(_ files: [DriveFile]) -> [DriveFile] {
        Array(files.sorted { $0.createdTime > $1.createdTime }.dropFirst(keep))
    }

    /// File được ghi đè: đúng file máy này đã tạo trong hôm nay. Mọi trường hợp khác phải tạo file mới.
    static func reusable(_ files: [DriveFile], id: String?, now: Date = Date()) -> DriveFile? {
        files.first { $0.id == id && Calendar.current.isDate($0.createdTime, inSameDayAs: now) }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            // Drive trả "2026-12-31T02:17:00.123Z"; `.iso8601` có thể không nhận phần lẻ của giây.
            let text = try d.singleValueContainer().decode(String.self)
            let format = ISO8601DateFormatter()
            if let date = format.date(from: text) { return date }
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = format.date(from: text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: text))
            }
            return date
        }
        return try decoder.decode(type, from: data)
    }

    static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Body: Decodable {
                struct Detail: Decodable { var message: String }
                var error: Detail
            }
            let detail = (try? JSONDecoder().decode(Body.self, from: data))?.error.message
            throw DriveError(status: status, message: "Google Drive báo lỗi \(status). \(detail ?? "")")
        }
        return data
    }

    private func call(
        _ method: String, _ path: String, _ query: [String: String] = [:], body: Data? = nil,
        type: String = "application/json; charset=UTF-8"
    ) async throws -> Data {
        var url = URLComponents(string: "https://www.googleapis.com" + path)!
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: url.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue(type, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return try await Self.send(request)
    }

    // MARK: Thư mục, danh sách

    private struct Item: Decodable { var id: String }
    private struct List<T: Decodable>: Decodable { var files: [T] }

    /// Nhận ra thư mục bằng dấu riêng, nên người dùng đổi tên hoặc chuyển chỗ vẫn tìm thấy.
    func findFolder() async throws -> String? {
        let data = try await call("GET", "/drive/v3/files", [
            "q": "mimeType = 'application/vnd.google-apps.folder' and trashed = false and appProperties has { key='moneylog' and value='backup' }",
            "fields": "files(id)", "orderBy": "createdTime",
        ])
        return try Self.decode(List<Item>.self, data).files.first?.id
    }

    func createFolder() async throws -> String {
        let meta: [String: Any] = [
            "name": "MoneyLog", "mimeType": "application/vnd.google-apps.folder", "appProperties": ["moneylog": "backup"],
        ]
        let data = try await call(
            "POST", "/drive/v3/files", ["fields": "id"], body: JSONSerialization.data(withJSONObject: meta))
        return try Self.decode(Item.self, data).id
    }

    /// Mới nhất trước.
    func list(in folder: String) async throws -> [DriveFile] {
        let data = try await call("GET", "/drive/v3/files", [
            "q": "'\(folder)' in parents and trashed = false",
            "fields": "files(id,createdTime,modifiedTime,appProperties)", "orderBy": "createdTime desc", "pageSize": "100",
        ])
        return try Self.decode(List<DriveFile>.self, data).files
    }

    // MARK: File

    static func multipart(meta: [String: Any], json: Data, boundary: String) throws -> Data {
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += try JSONSerialization.data(withJSONObject: meta)
        body += Data("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".utf8)
        body += json
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        return body
    }

    /// `replacing` nil = tạo file mới. Trả về id của file.
    func upload(_ json: Data, count: Int, name: String, folder: String, replacing id: String?) async throws -> String {
        var meta: [String: Any] = ["appProperties": ["count": "\(count)"]]
        if id == nil {
            meta["name"] = name
            meta["parents"] = [folder]
        }
        let boundary = UUID().uuidString
        let data = try await call(
            id == nil ? "POST" : "PATCH", "/upload/drive/v3/files" + (id.map { "/" + $0 } ?? ""),
            ["uploadType": "multipart", "fields": "id"],
            body: Self.multipart(meta: meta, json: json, boundary: boundary),
            type: "multipart/related; boundary=\(boundary)")
        return try Self.decode(Item.self, data).id
    }

    func download(_ id: String) async throws -> Data {
        try await call("GET", "/drive/v3/files/\(id)", ["alt": "media"])
    }

    /// Vào thùng rác của Drive (còn lấy lại được 30 ngày), không xóa hẳn.
    func trash(_ id: String) async throws {
        _ = try await call("PATCH", "/drive/v3/files/\(id)", body: Data(#"{"trashed":true}"#.utf8))
    }
}
