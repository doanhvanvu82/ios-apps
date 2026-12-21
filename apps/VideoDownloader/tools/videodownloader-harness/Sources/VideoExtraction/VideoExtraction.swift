import Foundation

/// Kết quả trích xuất (app + harness dùng chung).
public struct ExtractionResult: Sendable, Codable {
    public let videoURL: URL
    public let hlsURL: URL?
    public let title: String
    public let thumbnailURL: URL?
    public let duration: TimeInterval?

    public init(videoURL: URL, hlsURL: URL? = nil, title: String, thumbnailURL: URL? = nil, duration: TimeInterval? = nil) {
        self.videoURL = videoURL
        self.hlsURL = hlsURL
        self.title = title
        self.thumbnailURL = thumbnailURL
        self.duration = duration
    }

    public static func failure(_ error: String) -> ExtractionResult {
        ExtractionResult(videoURL: URL(string: "about:blank")!, title: error)
    }

    public var isSuccess: Bool {
        videoURL.scheme != nil && videoURL.host != nil && videoURL.absoluteString != "about:blank"
    }

    /// URL ưu tiên: HLS cho adaptive quality, fallback MP4
    public var preferredURL: URL {
        hlsURL ?? videoURL
    }
}
