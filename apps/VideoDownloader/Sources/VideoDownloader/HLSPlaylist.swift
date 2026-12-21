import Foundation

/// Phân tích playlist HLS (RFC 8216). Chỉ Foundation để test được trên Linux.
enum HLSPlaylist {
    struct Master {
        struct Variant {
            var url: URL
            var bandwidth: Int
            var audioGroup: String?
        }
        struct Rendition {
            var type: String
            var groupID: String
            var isDefault: Bool
            var url: URL?
        }
        var variants: [Variant] = []
        var renditions: [Rendition] = []
    }

    struct Segment {
        var url: URL
        var duration: Double
        var byteRange: (offset: Int, length: Int)?
        var sequence: Int
        var keyLine: String?
        var mapLine: String?
    }

    struct Key {
        enum Kind { case aes128, sampleAES, identity }
        var kind: Kind
        var url: URL?
        var iv: Data?
    }

    struct Media {
        var segments: [Segment] = []
        var targetDuration: Double = 0
        var ended = false
        var keys: [String: Key] = [:]     // theo dòng #EXT-X-KEY gốc
        var maps: [String: URL] = [:]     // theo dòng #EXT-X-MAP gốc
    }

    static func resolve(_ line: String, base: URL) -> URL? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    /// Attribute list của tag (`KEY=value,KEY="value"`).
    static func attributes(_ line: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in splitAttributes(line) {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = String(part[..<eq]).trimmingCharacters(in: .whitespaces).uppercased()
            var value = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }

    /// Tách tại dấu phẩy nằm ngoài dấu nháy (URI có thể chứa dấu phẩy).
    private static func splitAttributes(_ line: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == ",", !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    static func parseMaster(_ text: String, base: URL) -> Master {
        var master = Master()
        var pendingBandwidth = 0
        var pendingAudioGroup: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attrs = attributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
                pendingBandwidth = Int(attrs["BANDWIDTH"] ?? attrs["AVERAGE-BANDWIDTH"] ?? "0") ?? 0
                pendingAudioGroup = attrs["AUDIO"]
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                let attrs = attributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
                guard let type = attrs["TYPE"], let groupID = attrs["GROUP-ID"] else { continue }
                master.renditions.append(Master.Rendition(
                    type: type.uppercased(),
                    groupID: groupID,
                    isDefault: (attrs["DEFAULT"] ?? "").uppercased() == "YES",
                    url: attrs["URI"].flatMap { resolve($0, base: base) }
                ))
            } else if !line.isEmpty, !line.hasPrefix("#"), let url = resolve(line, base: base) {
                master.variants.append(Master.Variant(url: url, bandwidth: pendingBandwidth, audioGroup: pendingAudioGroup))
                pendingBandwidth = 0
                pendingAudioGroup = nil
            }
        }
        return master
    }

    static func parseMedia(_ text: String, base: URL) -> Media {
        var media = Media()
        var sequence = 0
        var pendingDuration = 0.0
        var pendingRange: (Int, Int)?
        var currentKeyLine: String?
        var currentMapLine: String?

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                media.targetDuration = Double(line.dropFirst("#EXT-X-TARGETDURATION:".count)) ?? 0
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first ?? ""
                pendingDuration = Double(value) ?? 0
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let spec = line.dropFirst("#EXT-X-BYTERANGE:".count).split(separator: "@")
                if let length = Int(spec.first ?? "") {
                    pendingRange = (spec.count > 1 ? Int(spec[1]) ?? 0 : 0, length)
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = attributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                if let uri = attrs["URI"].flatMap({ resolve($0, base: base) }) {
                    media.maps[line] = uri
                    currentMapLine = line
                }
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let attrs = attributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                let method = (attrs["METHOD"] ?? "NONE").uppercased()
                if method == "NONE" {
                    currentKeyLine = nil
                } else {
                    let kind: Key.Kind = method == "SAMPLE-AES" ? .sampleAES : (method == "AES-128" ? .aes128 : .identity)
                    media.keys[line] = Key(kind: kind, url: attrs["URI"].flatMap { resolve($0, base: base) }, iv: attrs["IV"].flatMap(parseIV))
                    currentKeyLine = line
                }
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0
            } else if line == "#EXT-X-ENDLIST" {
                media.ended = true
            } else if !line.hasPrefix("#"), let url = resolve(line, base: base) {
                media.segments.append(Segment(url: url, duration: pendingDuration, byteRange: pendingRange,
                                              sequence: sequence + media.segments.count,
                                              keyLine: currentKeyLine, mapLine: currentMapLine))
                pendingDuration = 0
                pendingRange = nil
            }
        }
        return media
    }

    static func parseIV(_ hex: String) -> Data? {
        var cleaned = hex
        if cleaned.hasPrefix("0x") || cleaned.hasPrefix("0X") { cleaned = String(cleaned.dropFirst(2)) }
        if cleaned.count % 2 == 1 { cleaned = "0" + cleaned }
        var data = Data()
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        // IV luôn 16 byte: pad 0 ở đầu
        while data.count < 16 { data.insert(0, at: 0) }
        return data.count == 16 ? data : nil
    }

    /// Nối init map + các segment thành một file. Trả (file, extension): "ts" nếu là MPEG-TS,
    /// "mp4" nếu là fMP4 (AVFoundation remux được).
    @discardableResult
    static func join(initFile: URL?, segments: [URL], into outputBase: URL, fileManager: FileManager = .default) throws -> (URL, String) {
        let temp = outputBase.appendingPathExtension("tmp")
        try? fileManager.removeItem(at: temp)
        guard fileManager.createFile(atPath: temp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: temp)
        var sawTS = false
        var isFirst = true
        var sources: [URL] = []
        if let initFile { sources.append(initFile) }
        sources.append(contentsOf: segments)
        do {
            for source in sources {
                let data = try Data(contentsOf: source, options: .mappedIfSafe)
                // Sync byte 0x47 mỗi 188 byte = MPEG-TS (kiểm tra 2 lần để tránh nhầm)
                if isFirst, data.count > 376, data[0] == 0x47, data[188] == 0x47 { sawTS = true }
                isFirst = false
                try handle.write(contentsOf: data)
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        let ext = sawTS ? "ts" : "mp4"
        let output = outputBase.appendingPathExtension(ext)
        try? fileManager.removeItem(at: output)
        try fileManager.moveItem(at: temp, to: output)
        return (output, ext)
    }

    // MARK: - Tải playlist

    static func fetchMaster(_ master: Master) -> (variant: Master.Variant, audio: URL?)? {
        guard let variant = master.variants.max(by: { $0.bandwidth < $1.bandwidth }) else { return nil }
        var audio: URL?
        if let group = variant.audioGroup {
            let renditions = master.renditions.filter { $0.type == "AUDIO" && $0.groupID == group && $0.url != nil }
            audio = (renditions.first(where: { $0.isDefault }) ?? renditions.first)?.url
        }
        return (variant, audio)
    }
}
