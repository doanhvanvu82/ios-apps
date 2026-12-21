// Test phần HLS (parser, IV, AES-128, ghép file) trên Linux: tools/hls-test/run.sh
// Fixture thật sinh bằng ffmpeg (fMP4 + TS + AES-128) và so với ffprobe.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : " — \(detail)"))
    if !ok { failures += 1 }
}

// MARK: - MediaCandidate

check("kind m3u8", MediaCandidate.kind(of: URL(string: "https://x/a/master.m3u8?t=1")!) == .hls)
check("kind mpd", MediaCandidate.kind(of: URL(string: "https://x/a.mpd")!) == .dash)
check("kind mp4", MediaCandidate.kind(of: URL(string: "https://x/a.mp4")!) == .fileFront)
check("kind tiktok query", MediaCandidate.kind(of: URL(string: "https://v16.tiktok.com/v/?mime_type=video_mp4&x=1")!) == .fileFront)

let candidates = [
    MediaCandidate(url: URL(string: "https://x/preroll.mp4")!),
    MediaCandidate(url: URL(string: "https://x/low.mp4")!),
    MediaCandidate(url: URL(string: "https://x/master.m3u8")!),
    MediaCandidate(url: URL(string: "https://x/seg1.ts")!),
]
check("best: HLS master > mp4, bỏ segment", MediaCandidate.best(from: candidates)?.url.absoluteString == "https://x/master.m3u8")
let adVsHLS = [MediaCandidate(url: URL(string: "https://x/ads/preroll.m3u8")!), MediaCandidate(url: URL(string: "https://x/video.mp4")!)]
check("best: tránh URL quảng cáo", MediaCandidate.best(from: adVsHLS)?.url.absoluteString == "https://x/video.mp4")
let elementVsScript = [MediaCandidate(url: URL(string: "https://x/a.mp4")!),
                       MediaCandidate(url: URL(string: "https://x/b.mp4")!, fromElement: true)]
check("best: thẻ <video> thắng script", MediaCandidate.best(from: elementVsScript)?.url.absoluteString == "https://x/b.mp4")
check("best: rỗng → nil", MediaCandidate.best(from: []) == nil)

// MARK: - HLS playlist parser

let base = URL(string: "https://cdn.example.com/hls/index.m3u8")!
let masterText = """
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",DEFAULT=YES,URI="audio/en.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Vietnamese",URI="audio/vi.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="aud"
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720,AUDIO="aud"
high/index.m3u8
"""
let master = HLSPlaylist.parseMaster(masterText, base: base)
check("master: 2 variant", master.variants.count == 2, "\(master.variants.count)")
let picked = HLSPlaylist.fetchMaster(master)
check("master: chọn bandwidth cao nhất", picked?.variant.url.absoluteString == "https://cdn.example.com/hls/high/index.m3u8", picked?.variant.url.absoluteString ?? "nil")
check("master: audio DEFAULT", picked?.audio?.absoluteString == "https://cdn.example.com/hls/audio/en.m3u8", picked?.audio?.absoluteString ?? "nil")

let mediaText = """
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:4
#EXT-X-MEDIA-SEQUENCE:10
#EXT-X-MAP:URI="init.mp4"
#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x0102030405060708090a0b0c0d0e0f10
#EXTINF:4.0,
seg10.m4s
#EXTINF:4.0,
https://other.example.com/seg11.m4s
#EXT-X-KEY:METHOD=NONE
#EXTINF:2.5,
seg12.m4s
#EXT-X-ENDLIST
"""
let media = HLSPlaylist.parseMedia(mediaText, base: base)
check("media: 3 segment + ended", media.segments.count == 3 && media.ended)
check("media: resolve tương đối", media.segments[0].url.absoluteString == "https://cdn.example.com/hls/seg10.m4s")
check("media: giữ URL tuyệt đối", media.segments[1].url.absoluteString == "https://other.example.com/seg11.m4s")
check("media: sequence tăng", media.segments.map(\.sequence) == [10, 11, 12])
check("media: init map", media.maps.count == 1 && media.segments[0].mapLine != nil && media.segments[2].mapLine != nil)
check("media: key áp cho 2 segment đầu", media.segments[0].keyLine != nil && media.segments[1].keyLine != nil && media.segments[2].keyLine == nil)
if let key = media.segments[0].keyLine.flatMap({ media.keys[$0] }) {
    check("media: key AES-128 + IV", key.kind == .aes128 && key.iv == Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]))
} else {
    check("media: key AES-128 + IV", false, "không có key")
}
check("media: live không ENDLIST", !HLSPlaylist.parseMedia("#EXTM3U\n#EXTINF:4,\na.ts\n", base: base).ended)
check("media: EXT-X-KEY SAMPLE-AES", HLSPlaylist.parseMedia(
    "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\"\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n", base: base
).keys.values.first?.kind == .sampleAES)

// MARK: - IV mặc định

let iv = HLSDownloader.defaultIV(sequence: 258)
check("IV mặc định = sequence big-endian", iv == Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2]), "\(Array(iv))")

// MARK: - AES-128 (Linux: giải mã qua openssl, mã hoá bằng openssl để so)

let key = Data((0..<16).map { UInt8($0) })
let ivBytes = Data((0..<16).map { UInt8(15 - $0) })
let plaintext = Data("Đây là đoạn video giả để test AES-128-CBC!".utf8)
func openssl(_ args: [String], input: Data) -> (Int32, Data) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    process.arguments = args
    let inPipe = Pipe(), outPipe = Pipe()
    process.standardInput = inPipe
    process.standardOutput = outPipe
    process.standardError = FileHandle.nullDevice
    try! process.run()
    inPipe.fileHandleForWriting.write(input)
    try! inPipe.fileHandleForWriting.close()
    let out = outPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, out)
}
let hex = { (data: Data) in data.map { String(format: "%02x", $0) }.joined() }
let (encStatus, ciphertext) = openssl(["enc", "-aes-128-cbc", "-K", hex(key), "-iv", hex(ivBytes)], input: plaintext)
check("openssl mã hoá fixture", encStatus == 0 && ciphertext.count > plaintext.count)
let decrypted = AES128CBC.decrypt(ciphertext, key: key, iv: ivBytes)
check("AES-128 giải mã đúng", decrypted == plaintext, "\(decrypted?.count ?? -1) byte")

// MARK: - Ghép file (nhận diện TS vs fMP4)

let temp = FileManager.default.temporaryDirectory.appendingPathComponent("hls-test-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temp) }

let tsPacket = Data([0x47] + [UInt8](repeating: 0, count: 187))
let tsFile = temp.appendingPathComponent("a.ts")
try! (tsPacket + tsPacket + tsPacket).write(to: tsFile)
let (tsJoined, tsExt) = try! HLSPlaylist.join(initFile: nil, segments: [tsFile, tsFile], into: temp.appendingPathComponent("joined"))
check("ghép TS → .ts", tsExt == "ts" && (try! Data(contentsOf: tsJoined)).count == 6 * 188)

let initFile = temp.appendingPathComponent("init.mp4")
try! Data("ftyp-init".utf8).write(to: initFile)
let mp4Seg = temp.appendingPathComponent("s1.m4s")
try! Data("moof-mdat".utf8).write(to: mp4Seg)
let (mp4Joined, mp4Ext) = try! HLSPlaylist.join(initFile: initFile, segments: [mp4Seg], into: temp.appendingPathComponent("joined2"))
check("ghép fMP4 (init trước) → .mp4", mp4Ext == "mp4" && (try! Data(contentsOf: mp4Joined)) == Data("ftyp-initmoof-mdat".utf8))

// MARK: - End-to-end: tải qua HTTP (run.sh dựng fixture ffmpeg + server)

if let base = ProcessInfo.processInfo.environment["VD_HLS_BASE_URL"].flatMap(URL.init(string:)) {
    let outDir = temp.appendingPathComponent("download", isDirectory: true)
    let semaphore = DispatchSemaphore(value: 0)
    var resultText = ""
    Task {
        do {
            let output = try await HLSDownloader.download(itemID: UUID(), playlistURL: base.appendingPathComponent("master.m3u8"),
                                                          directory: outDir, name: "e2e", options: HLSDownloader.Options()) { _ in }
            switch output {
            case .mp4(let url): resultText = "mp4 " + url.path
            case .raw(let url, let ext): resultText = "raw \(ext) " + url.path
            }
        } catch {
            resultText = "error \(error.localizedDescription)"
        }
        semaphore.signal()
    }
    _ = semaphore.wait(timeout: .now() + 120)
    check("e2e: tải HLS xong", resultText.hasPrefix("mp4 ") || resultText.hasPrefix("raw "), resultText)
    let outputPath = resultText.split(separator: " ").dropFirst(2).joined(separator: " ")
    let outputData = (try? Data(contentsOf: URL(fileURLWithPath: outputPath))) ?? Data()
    // fMP4 ghép từ init + segment phải bắt đầu bằng box ftyp và có dữ liệu thật (ffprobe đọc được)
    check("e2e: file kết quả là MP4 hợp lệ", outputData.count > 50_000 && String(decoding: outputData[4..<8], as: UTF8.self) == "ftyp",
          "\(outputData.count) byte")
    print("E2E_RESULT: \(resultText)")

    // AES-128 + TS: tải playlist mã hoá trực tiếp (không qua master)
    var aesText = ""
    let aesSemaphore = DispatchSemaphore(value: 0)
    Task {
        do {
            let output = try await HLSDownloader.download(itemID: UUID(), playlistURL: base.appendingPathComponent("ts/index.m3u8"),
                                                          directory: outDir, name: "aes", options: HLSDownloader.Options()) { _ in }
            switch output {
            case .mp4(let url): aesText = "mp4 " + url.path
            case .raw(let url, let ext): aesText = "raw \(ext) " + url.path
            }
        } catch {
            aesText = "error \(error.localizedDescription)"
        }
        aesSemaphore.signal()
    }
    _ = aesSemaphore.wait(timeout: .now() + 120)
    check("e2e AES-128: tải xong", aesText.hasPrefix("raw ts ") || aesText.hasPrefix("mp4 "), aesText)
    let aesPath = aesText.split(separator: " ").dropFirst(2).joined(separator: " ")
    let aesData = (try? Data(contentsOf: URL(fileURLWithPath: aesPath))) ?? Data()
    // TS đã giải mã: sync byte 0x47 mỗi 188 byte ở đầu file
    check("e2e AES-128: TS giải mã đúng", aesData.count > 50_000 && aesData[0] == 0x47 && aesData[188] == 0x47, "\(aesData.count) byte")
}

exit(failures == 0 ? 0 : 1)
