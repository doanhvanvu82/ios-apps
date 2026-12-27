import Foundation

/// Một link media ứng viên bắt được từ trang (thẻ <video>, fetch/XHR, performance entries…).
/// Chỉ import Foundation để test được trên Linux.
struct MediaCandidate: Equatable {
    enum Kind: Int, Comparable {
        case unknown = 0
        case fileFront = 1     // mp4/webm…: file tải thẳng được, chất lượng thường thấp
        case dash = 2          // .mpd: thường tách audio/video
        case hls = 3           // .m3u8: master playlist có nhiều chất lượng

        static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let url: URL
    let kind: Kind
    /// Đến từ thẻ <video> đang phát (đáng tin hơn script nhét URL quảng cáo)
    let fromElement: Bool

    init(url: URL, fromElement: Bool = false) {
        self.url = url
        self.kind = Self.kind(of: url)
        self.fromElement = fromElement
    }

    static func kind(of url: URL) -> Kind {
        let s = url.absoluteString.lowercased()
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") || s.contains("mime_type=video_hls") || s.contains("format=m3u8") || s.contains(".m3u8?") { return .hls }
        if path.hasSuffix(".mpd") || s.contains("mime_type=video_dash") || s.contains(".mpd?") { return .dash }
        if path.hasSuffix(".mp4") || path.hasSuffix(".webm") || path.hasSuffix(".mov") || path.hasSuffix(".m4v") ||
            s.contains("mime_type=video_mp4") || s.contains("get_file") { return .fileFront }
        // Douyin/TikTok CDN (aweme.snssdk.com): URL không có extension, tải thẳng .mp4
        if s.contains("snssdk.com") && s.contains("play") { return .fileFront }
        return .unknown
    }

    /// URL segment/init rời của HLS/DASH (.ts, .m4s, .mp4 init…) không phải link tải cả video.
    var isLikelySegment: Bool {
        let path = url.path.lowercased()
        if path.hasSuffix(".ts") || path.hasSuffix(".m4s") || path.contains("init") && path.hasSuffix(".mp4") { return true }
        return kind == .unknown && !path.isEmpty && url.pathExtension.lowercased() == "mp4"
    }

    /// Nhận dạng heuristis quảng cáo/preroll (xếp hạng thấp, không loại hẳn).
    var looksLikeAd: Bool {
        let s = url.absoluteString.lowercased()
        let adHints = ["/ads/", "advert", "preroll", "doubleclick", "/vast", "imas", "aniview", "spotx", "adserver", "trailer"]
        return adHints.contains { s.contains($0) }
    }

    /// Chọn link tốt nhất trong danh sách: HLS master > DASH > file trực tiếp; ưu tiên thẻ <video>.
    static func best(from candidates: [MediaCandidate]) -> MediaCandidate? {
        let usable = candidates.filter { !$0.isLikelySegment && $0.kind != .unknown }
        return usable.max { a, b in
            if a.looksLikeAd != b.looksLikeAd { return a.looksLikeAd }   // không quảng cáo thắng
            if a.kind != b.kind { return a.kind < b.kind }
            return !a.fromElement && b.fromElement
        }
    }
}
