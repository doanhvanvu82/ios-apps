import Foundation

/// Chuẩn bị mở một game: gốc tài nguyên (gắn runtime/patch theo engine) + trang đầu.
///
/// Chỉ dùng Foundation để bộ test trên máy (`tools/gamehub-harness`) chạy đúng
/// mã này trên Linux — không có bản chép lại nào lệch với app.
struct GameLaunch {
    let root: GameResourceRoot
    /// Đường dẫn + query của trang đầu, vd `/index.html?webdavUrl=/&loadMode=lazy`.
    let entry: String
    /// Game Tyrano có tự viết `clickdetect()` (functions.ks đọc offset
    /// để phân vùng Home/Next/Prv) — cần vá click nặng riêng (xem
    /// PageScripts.tyranoRealClickFix). Game Tyrano thường không cần.
    var tyranoClickdetect: Bool = false

    enum Failure: LocalizedError {
        case resource(String)
        case missingIndex(entryPath: String?, engine: EngineKind)
        case renpy(String)

        var errorDescription: String? {
            switch self {
            case .resource(let reason):
                return "Không mở được tài nguyên game: \(reason)"
            case .missingIndex(let entryPath, _):
                return "Không tìm thấy index.html trong game (entry: \(entryPath ?? "-"))."
            case .renpy(let message):
                return message
            }
        }
    }

    /// - Parameters:
    ///   - gameDir: thư mục game (cấp người dùng thấy trong thư viện).
    ///   - folderName: tên thư mục game — tiêu đề trang runtime Godot/Flash/KiriKiri.
    ///   - title: tên hiển thị — tiêu đề trang Ren'Py.
    static func prepare(gameDir: URL, engine: EngineKind, entryPath: String?, isAsar: Bool,
                        folderName: String, title: String) throws -> GameLaunch {
        let hasEntryDir = entryPath != nil && entryPath != "."
        let effectiveDir = hasEntryDir ? gameDir.appendingPathComponent(entryPath!, isDirectory: true) : gameDir

        let root: GameResourceRoot
        do {
            root = isAsar ? try GameResourceRoot(packedGameIn: gameDir) : try GameResourceRoot(gameDirectory: effectiveDir)
        } catch {
            AppLog.error("resourceRoot lỗi: \(error)")
            throw Failure.resource(isAsar ? "Không tìm thấy gói game (.asar hoặc zip trong .exe)." : error.localizedDescription)
        }

        switch engine {
        case .godotNative, .kirikiNative, .flashNative:
            configureRuntime(root: root, gameDir: effectiveDir, engine: engine, title: folderName)
        case .tyranoBuilder:
            TyranoPatch.applyWebStorageSave(to: root)
        case .rpgMakerMV:
            root.runtimeDirectory = ElectronShim.compatDirectory
        case .renpyNative:
            do {
                try RenPyNative.configure(root: root, gameDir: gameDir, title: title)
            } catch {
                AppLog.error("Ren'Py: \(error.localizedDescription)")
                throw Failure.renpy(error.localizedDescription)
            }
        default:
            break
        }

        // Game Tyrano tự viết clickdetect() trong functions.ks (vd Underground
        // Idol) → cần script vá click nặng ở PageScripts. Game Tyrano khác
        // không có hàm này nên không cần.
        var tyranoClickdetect = false
        if engine == .tyranoBuilder,
           let src = root.source(for: "data/scenario/functions.ks"),
           let data = src.read(offset: 0, count: src.fileSize),
           let text = String(data: data, encoding: .utf8) {
            tyranoClickdetect = text.contains("clickdetect")
        }

        // Game .asar: index.html nằm ở gốc archive.
        if !isAsar, root.customIndexHTML == nil, root.source(for: "index.html") == nil {
            AppLog.error("Không có index.html — entry: \(entryPath ?? "-"), engine: \(engine.rawValue)")
            throw Failure.missingIndex(entryPath: entryPath, engine: engine)
        }

        var entry = "/index.html"
        // Runtime KiriKiri (kirikiroid2-web) tự nạp game qua tham số URL.
        // - .kirikiWeb: game đã đóng gói sẵn thành game.zip
        // - .kirikiNative: quét thư mục game gốc qua WebDAV PROPFIND
        if engine == .kirikiWeb {
            entry += "?game=/game.zip&loadMode=eager"
        } else if engine == .kirikiNative {
            // loadMode=lazy: đọc .xp3 theo HTTP Range khi cần. eager tải/ghi
            // cả game vào bộ nhớ trình duyệt trước → game vài GB (Hold Me
            // Tight: patch.xp3 4.4 GB) làm WebKit hết RAM.
            // renderer=software: tránh WebGL của WebKit iOS (Godot đã mất WebGL
            // context vì nó). entry: khởi động thẳng data.xp3, bỏ màn chọn
            // archive (chọn nhầm archive khác là game không chạy).
            entry += "?webdavUrl=/&loadMode=lazy&renderer=software"
            if root.source(for: "data.xp3") != nil { entry += "&entry=data.xp3" }
        }
        return GameLaunch(root: root, entry: entry, tyranoClickdetect: tyranoClickdetect)
    }

    /// Godot export "Embed PCK": pck nằm cuối `.exe` → phục vụ đoạn đó dưới
    /// tên `game.pck`, không chép ra đĩa (có game pck > 1 GB).
    private static func configureEmbeddedGodot(root: GameResourceRoot, gameDir: URL, items: [String], title: String) {
        guard let exe = items.first(where: {
            $0.lowercased().hasSuffix(".exe") && GodotPack.embeddedPack(in: gameDir.appendingPathComponent($0)) != nil
        }) else { return }
        let exeURL = gameDir.appendingPathComponent(exe)
        guard let pack = GodotPack.embeddedPack(in: exeURL) else { return }
        let version = GodotPack.version(of: exeURL, offset: pack.offset)
        let runtime = GodotPack.runtime(for: version)
        let packName = "game.pck"
        root.virtualSources[packName] = FileSliceSource(fileURL: exeURL, offset: pack.offset,
                                                        size: pack.size, relativePath: packName)
        root.runtimeDirectory = EngineRuntime.directory(for: runtime)
        root.customIndexHTML = EngineRuntime.indexHTML(for: runtime, packSize: Int64(pack.size),
                                                       packName: packName, title: title)
        AppLog.info("Godot \(version.map { "\($0.major).\($0.minor).\($0.patch)" } ?? "?") — pck nhúng trong \(exe) (\(pack.size / 1_048_576) MB)")
    }

    /// Gắn runtime engine đi kèm app vào gốc tài nguyên của game gốc Windows —
    /// nhờ vậy Godot (.pck) / Flash (.swf) / KiriKiri (.xp3) chạy được mà không
    /// cần build lại game trên máy tính.
    private static func configureRuntime(root: GameResourceRoot, gameDir: URL, engine: EngineKind, title: String) {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(atPath: gameDir.path)) ?? []

        switch engine {
        case .godotNative:
            // Chọn file .pck CHÍNH: ưu tiên pck trùng tên .exe (vd Game.pck cho
            // Game.exe); nếu không có thì pck lớn nhất. Các pck phụ (DLC, patch)
            // sẽ được nạp bởi chính game.
            let candidates = items.filter { $0.hasSuffix(".pck") }
            guard !candidates.isEmpty else {
                configureEmbeddedGodot(root: root, gameDir: gameDir, items: items, title: title)
                return
            }
            let exeNames = Set(items.filter { $0.hasSuffix(".exe") }.map {
                ($0 as NSString).deletingPathExtension
            })
            let mainPck = candidates.first { exeNames.contains(($0 as NSString).deletingPathExtension) }
                ?? candidates.max { p1, p2 in
                    let s1 = (try? fm.attributesOfItem(atPath: gameDir.appendingPathComponent(p1).path)[.size] as? NSNumber)?.int64Value ?? 0
                    let s2 = (try? fm.attributesOfItem(atPath: gameDir.appendingPathComponent(p2).path)[.size] as? NSNumber)?.int64Value ?? 0
                    return s1 < s2
                }!
            let packURL = gameDir.appendingPathComponent(mainPck)
            let size = (try? fm.attributesOfItem(atPath: packURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let version = GodotPack.version(of: packURL)
            let actualRuntime = GodotPack.runtime(for: version)
            root.runtimeDirectory = EngineRuntime.directory(for: actualRuntime)
            root.customIndexHTML = EngineRuntime.indexHTML(
                for: actualRuntime,
                packSize: size,
                packName: mainPck,
                title: title
            )

        case .flashNative:
            let swf: String
            if let projector = FlashProjector.entry(in: gameDir, items: items) {
                swf = "game_entry.swf"
                root.virtualSources[swf] = FileSliceSource(fileURL: gameDir.appendingPathComponent(projector.exe),
                                                           offset: projector.offset, size: projector.size,
                                                           relativePath: swf)
                AppLog.info("Flash — SWF chính nhúng trong \(projector.exe) (\(projector.size / 1024) KB)")
            } else if let first = items.first(where: { $0.hasSuffix(".swf") }) {
                swf = first
                AppLog.info("Flash — không có projector .exe trong \(gameDir.lastPathComponent)/, chạy \(first)")
            } else {
                return
            }
            root.runtimeDirectory = EngineRuntime.directory(for: .ruffle)
            root.customIndexHTML = EngineRuntime.indexHTML(
                for: .ruffle,
                packSize: 0,
                title: title,
                swfName: swf
            )

        case .kirikiNative:
            // Runtime KiriKiri quét thư mục game qua WebDAV PROPFIND và đọc
            // file .xp3 lazy qua HTTP Range → KHÔNG cần nén game.zip.
            root.runtimeDirectory = EngineRuntime.directory(for: .kiriki)
            root.customIndexHTML = EngineRuntime.indexHTML(for: .kiriki, packSize: 0, title: title)
            root.virtualFiles = KiriKiriPatch.virtualFiles(gameDir: gameDir, runtimeDir: root.runtimeDirectory)

        default:
            break
        }
    }
}
