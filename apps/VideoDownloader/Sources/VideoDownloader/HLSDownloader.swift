import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(iOS) || os(macOS)
@preconcurrency import AVFoundation
#endif

/// Tải HLS (m3u8) thành một file MP4 trên đĩa.
///
/// Background URLSession chỉ tải được một URL nên HLS phải tải từng segment ở đây:
/// master → variant tốt nhất (+ audio tách rời), media → segment, tải có headers/cookies
/// của trang, AES-128, EXT-X-MAP init, ghép lại rồi remux sang MP4 bằng AVFoundation.
/// TS local thì AVFoundation không đọc được nên giữ nguyên .ts.
///
/// Parser/tải/ghép chỉ import Foundation để test được trên Linux bằng fixture ffmpeg.
enum HLSDownloader {
    struct Options {
        var headers: [String: String] = [:]
        var cookies: [HTTPCookie] = []
        var userAgent = HTMLVideoExtractor.userAgent
        var referer: String?
        var maxConcurrentSegments = 4
    }

    struct Progress {
        var fraction: Double
        var downloaded: Int64
        var text: String
    }

    enum Output {
        case mp4(URL)
        /// Segment nối liền nhưng không remux được (thường là TS): giữ file thô.
        case raw(URL, fileExtension: String)
    }

    enum Failure: LocalizedError {
        case invalidPlaylist(String)
        case liveStream
        case drm
        case http(Int, URL)

        var errorDescription: String? {
            switch self {
            case .invalidPlaylist(let detail): return "Playlist HLS không hợp lệ: \(detail)"
            case .liveStream: return "Đây là livestream (không có #EXT-X-ENDLIST) — chỉ tải được video đã phát xong"
            case .drm: return "Video có DRM (SAMPLE-AES/FairPlay) nên không tải được"
            case .http(let code, let url): return "Máy chủ trả \(code) cho \(url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent)"
            }
        }
    }

    /// Item đang tải HLS → Task, để nút Dừng huỷ được.
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var runningTasks: [UUID: Task<Output, Swift.Error>] = [:]

    static func cancel(itemID: UUID) {
        let task = takeTask(itemID)
        task?.cancel()
    }

    /// NSLock không dùng trực tiếp được trong async context (Swift 6): gói trong hàm đồng bộ.
    private static func takeTask(_ itemID: UUID) -> Task<Output, Swift.Error>? {
        registryLock.lock()
        defer { registryLock.unlock() }
        return runningTasks.removeValue(forKey: itemID)
    }

    private static func storeTask(_ task: Task<Output, Swift.Error>, itemID: UUID) {
        registryLock.lock()
        runningTasks[itemID] = task
        registryLock.unlock()
    }

    /// Tải playlist HLS vào `directory`, file kết quả đặt tên theo `name`.
    @discardableResult
    static func download(itemID: UUID, playlistURL: URL, directory: URL, name: String, options: Options,
                         progress: @escaping (Progress) -> Void) async throws -> Output {
        let task = Task { () throws -> Output in
            try await run(playlistURL: playlistURL, directory: directory, name: name, options: options, progress: progress)
        }
        storeTask(task, itemID: itemID)
        defer { _ = takeTask(itemID) }
        return try await task.value
    }

    private static func run(playlistURL: URL, directory: URL, name: String, options: Options,
                            progress: @escaping (Progress) -> Void) async throws -> Output {
        let fm = FileManager.default
        let workDir = directory.appendingPathComponent(".hls-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // 1. Playlist gốc → master hay media?
        let original = try await fetchText(playlistURL, options: options)
        var mediaURL = playlistURL
        var mediaText = original
        var audioURL: URL?
        if original.contains("#EXT-X-STREAM-INF") {
            guard let picked = HLSPlaylist.fetchMaster(HLSPlaylist.parseMaster(original, base: playlistURL)) else {
                throw Failure.invalidPlaylist("master không có variant nào")
            }
            mediaURL = picked.variant.url
            audioURL = picked.audio
            mediaText = try await fetchText(mediaURL, options: options)
        }

        let media = HLSPlaylist.parseMedia(mediaText, base: mediaURL)
        guard !media.segments.isEmpty else { throw Failure.invalidPlaylist("không có segment nào") }
        guard media.ended else { throw Failure.liveStream }
        if media.keys.values.contains(where: { $0.kind == .sampleAES }) { throw Failure.drm }

        // 2. Khoá AES + init map: mỗi thứ tải một lần
        var keyData: [String: Data] = [:]
        for (line, key) in media.keys where key.kind == .aes128 {
            guard let keyURL = key.url else { throw Failure.invalidPlaylist("EXT-X-KEY thiếu URI") }
            keyData[line] = try await fetchBytes(keyURL, options: options, byteRange: nil)
        }
        var mapFiles: [String: URL] = [:]
        for (index, entry) in media.maps.enumerated() {
            let file = workDir.appendingPathComponent("init\(index).mp4")
            try await fetchBytes(entry.value, options: options, byteRange: nil).write(to: file)
            mapFiles[entry.key] = file
        }

        // 3. Tải segment song song có giới hạn; file đã có thì dùng lại
        let total = media.segments.count
        var files = [URL?](repeating: nil, count: total)
        var downloaded: Int64 = 0
        var completed = 0

        try await withThrowingTaskGroup(of: (Int, URL, Int64).self) { group in
            var next = 0
            let limit = max(1, options.maxConcurrentSegments)
            func addTask(_ index: Int) {
                let segment = media.segments[index]
                group.addTask {
                    let file = workDir.appendingPathComponent(String(format: "seg%05d", index))
                    if let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? Int64, size > 0 {
                        return (index, file, size)
                    }
                    var data = try await fetchBytes(segment.url, options: options, byteRange: segment.byteRange)
                    if let keyLine = segment.keyLine, let key = media.keys[keyLine], key.kind == .aes128 {
                        guard let keyBytes = keyData[keyLine] else { throw Failure.invalidPlaylist("thiếu khoá AES") }
                        guard let decrypted = AES128CBC.decrypt(data, key: keyBytes, iv: key.iv ?? defaultIV(sequence: segment.sequence)) else {
                            throw Failure.invalidPlaylist("giải mã AES-128 thất bại")
                        }
                        data = decrypted
                    }
                    try data.write(to: file)
                    return (index, file, Int64(data.count))
                }
            }
            while next < min(limit, total) { addTask(next); next += 1 }
            for try await (index, file, size) in group {
                files[index] = file
                completed += 1
                downloaded += size
                progress(Progress(fraction: Double(completed) / Double(total), downloaded: downloaded,
                                  text: "\(completed)/\(total) đoạn · \(megabytes(downloaded))"))
                if next < total { addTask(next); next += 1 }
            }
        }

        try Task.checkCancellation()

        // 4. Ghép (video + audio tách rời thì ghép thêm) rồi remux
        let initFile = media.segments.first?.mapLine.flatMap { mapFiles[$0] }
        let (joined, ext) = try HLSPlaylist.join(initFile: initFile, segments: files.compactMap { $0 },
                                                into: workDir.appendingPathComponent("joined"))
        var finalJoined = joined
        if let audioURL, ext == "mp4" {
            let audioText = try await fetchText(audioURL, options: options)
            let audioMedia = HLSPlaylist.parseMedia(audioText, base: audioURL)
            if !audioMedia.segments.isEmpty {
                var audioFiles: [URL] = []
                for (index, segment) in audioMedia.segments.enumerated() {
                    let file = workDir.appendingPathComponent(String(format: "audio%05d", index))
                    try await fetchBytes(segment.url, options: options, byteRange: segment.byteRange).write(to: file)
                    audioFiles.append(file)
                }
                let audioInit = audioMedia.segments.first?.mapLine.flatMap { line in
                    audioMedia.maps[line]
                }.flatMap { try? Data(contentsOf: $0) }
                if let audioInit {
                    try audioInit.write(to: workDir.appendingPathComponent("audio-init.mp4"))
                }
                let (audioJoined, _) = try HLSPlaylist.join(
                    initFile: audioInit != nil ? workDir.appendingPathComponent("audio-init.mp4") : nil,
                    segments: audioFiles, into: workDir.appendingPathComponent("audio-joined"))
                finalJoined = joined
                #if os(iOS) || os(macOS)
                let muxed = directory.appendingPathComponent("\(name).mp4")
                if await mux(video: joined, audio: audioJoined, output: muxed) {
                    return .mp4(muxed)
                }
                #endif
                _ = audioJoined
            }
        }

        let output = directory.appendingPathComponent("\(name).mp4")
        if ext == "mp4" {
            #if os(iOS) || os(macOS)
            if await remux(input: joined, output: output) { return .mp4(output) }
            #endif
        }
        let raw = directory.appendingPathComponent("\(name).\(ext)")
        try? fm.removeItem(at: raw)
        try fm.moveItem(at: finalJoined, to: raw)
        return .raw(raw, fileExtension: ext)
    }

    /// IV mặc định của HLS khi không có EXT-X-KEY IV: số thứ tự segment (128-bit big-endian).
    static func defaultIV(sequence: Int) -> Data {
        var iv = Data(repeating: 0, count: 16)
        let big = UInt64(sequence).bigEndian
        withUnsafeBytes(of: big) { bytes in
            iv.replaceSubrange(8..<16, with: bytes)
        }
        return iv
    }

    static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    // MARK: - HTTP

    static func makeRequest(_ url: URL, options: Options, byteRange: (offset: Int, length: Int)?) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(options.userAgent, forHTTPHeaderField: "User-Agent")
        if let referer = options.referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        for (key, value) in options.headers { request.setValue(value, forHTTPHeaderField: key) }
        if !options.cookies.isEmpty {
            for (key, value) in HTTPCookie.requestHeaderFields(with: options.cookies) {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        if let byteRange {
            request.setValue("bytes=\(byteRange.offset)-\(byteRange.offset + byteRange.length - 1)", forHTTPHeaderField: "Range")
        }
        return request
    }

    static func fetchBytes(_ url: URL, options: Options, byteRange: (offset: Int, length: Int)?) async throws -> Data {
        let request = makeRequest(url, options: options, byteRange: byteRange)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw Failure.http(http.statusCode, url)
        }
        return data
    }

    static func fetchText(_ url: URL, options: Options) async throws -> String {
        let data = try await fetchBytes(url, options: options, byteRange: nil)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw Failure.invalidPlaylist("không đọc được \(url.lastPathComponent)")
        }
        return text
    }

    // MARK: - Remux / mux (iOS)

    #if os(iOS) || os(macOS)
    /// Remux fMP4 đã nối thành .mp4 (passthrough: nhanh, không mất chất lượng).
    static func remux(input: URL, output: URL) async -> Bool {
        let asset = AVURLAsset(url: input)
        guard asset.tracks(withMediaType: .video).first != nil || asset.tracks(withMediaType: .audio).first != nil,
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return false }
        guard session.supportedFileTypes.contains(.mp4) else { return false }
        try? FileManager.default.removeItem(at: output)
        return await export(session, to: output)
    }

    private static func export(_ session: AVAssetExportSession, to output: URL) async -> Bool {
        session.outputURL = output
        session.outputFileType = .mp4
        // AVAssetExportSession không Sendable; completion của nó chạy trên queue nền của chính nó
        // và không truy cập dữ liệu chia sẻ nào khác ngoài session.
        nonisolated(unsafe) let exportSession = session
        return await withCheckedContinuation { continuation in
            exportSession.exportAsynchronously {
                continuation.resume(returning: exportSession.status == .completed)
            }
        }
    }

    /// Ghép video + audio tách rời (HLS thường có audio riêng) thành một .mp4.
    static func mux(video: URL, audio: URL, output: URL) async -> Bool {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        let videoTracks = videoAsset.tracks(withMediaType: .video)
        let audioTracks = audioAsset.tracks(withMediaType: .audio)
        guard let videoTrack = videoTracks.first, let audioTrack = audioTracks.first,
              let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return false
        }
        let videoRange = CMTimeRange(start: .zero, duration: videoTrack.timeRange.duration)
        let audioRange = CMTimeRange(start: .zero, duration: min(audioTrack.timeRange.duration, videoRange.duration))
        do {
            try compositionVideo.insertTimeRange(videoRange, of: videoTrack, at: .zero)
            try compositionAudio.insertTimeRange(audioRange, of: audioTrack, at: .zero)
        } catch {
            return false
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { return false }
        try? FileManager.default.removeItem(at: output)
        return await export(session, to: output)
    }
    #endif
}
