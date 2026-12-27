import Foundation

/// Bản build Windows của TyranoBuilder thường đặt `;configSave=file` trong
/// `data/system/Config.tjs` (dòng `;key=value` là setting đang bật). Chế độ đó
/// ghi file .sav qua `require('electron').remote` + `fs` — không có trong
/// WKWebView, engine bắt lỗi rồi trả chuỗi "null" → `sf = null` → crash.
/// Phục vụ bản Config.tjs đã đổi sang `webstorage` (localStorage, bền vững vì
/// port server cố định theo game).
enum TyranoPatch {
    static let configPath = "data/system/Config.tjs"

    static func applyWebStorageSave(to root: GameResourceRoot) {
        guard let source = root.source(for: configPath),
              let data = source.read(offset: 0, count: source.fileSize) else { return }
        var patched = webStorageConfig(data)
        // iPhone (WebKit) không phát được .m4a (error 4) nhưng phát được .ogg
        // (Vorbis) → ép mediaFormatDefault=ogg để Howler dùng đúng .ogg có sẵn.
        if let ogg = oggConfig(patched ?? data) { patched = ogg }
        guard let patched else { return }
        root.virtualFiles[configPath] = patched
        AppLog.info("Tyrano: configSave=file → webstorage + mediaFormatDefault=ogg")
    }

    /// Trả nil nếu không cần sửa. Xử lý theo byte (Latin-1) để giữ nguyên
    /// encoding gốc (UTF-8 / Shift_JIS).
    static func webStorageConfig(_ data: Data) -> Data? {
        guard let text = String(data: data, encoding: .isoLatin1) else { return nil }
        let patched = text.replacingOccurrences(
            of: #"(?m)^(\s*;\s*configSave\s*=\s*)file(\s*)$"#,
            with: "$1webstorage$2",
            options: .regularExpression)
        return patched == text ? nil : patched.data(using: .isoLatin1)
    }

    /// Đổi mọi dòng `;mediaFormatDefault=...` thành `ogg` (m4a không phát được
    /// trên WebKit iOS). Trả nil nếu không có dòng cần đổi.
    static func oggConfig(_ data: Data) -> Data? {
        guard let text = String(data: data, encoding: .isoLatin1) else { return nil }
        let patched = text.replacingOccurrences(
            of: #"(?m)^(\s*;\s*mediaFormatDefault\s*=\s*)\w+(\s*)$"#,
            with: "$1ogg$2",
            options: .regularExpression)
        return patched == text ? nil : patched.data(using: .isoLatin1)
    }
}
