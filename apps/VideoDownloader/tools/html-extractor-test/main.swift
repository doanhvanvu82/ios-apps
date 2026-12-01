// Test HTMLVideoExtractor trên Linux: tools/html-extractor-test/run.sh
import Foundation

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print((ok ? "PASS " : "FAIL ") + name)
    if !ok { failures += 1 }
}

let kvs = """
<script>var flashvars = { video_id: '1', video_title: 'Clip KVS',
  video_url: 'https://x.tv/get_file/9/real/1.mp4/?v-acctoken=a',
  preview_url: 'https://x.tv/preview.jpg',
  event_reporting2: 'https://x.tv/get_file/9/beacon/1.mp4/?v-acctoken=b' };
kt_player('kt_player', 'https://x.tv/player/kt_player.swf', '100%', '100%', flashvars);</script>
"""
let kvsFound = HTMLVideoExtractor.extract(html: kvs)
check("KVS lấy video_url, không lấy event_reporting", kvsFound?.videoURL.absoluteString == "https://x.tv/get_file/9/real/1.mp4/?v-acctoken=a")
check("KVS lấy title + preview", kvsFound?.title == "Clip KVS" && kvsFound?.thumbnail?.absoluteString == "https://x.tv/preview.jpg")

let beaconOnly = "<script>var flashvars = { event_reporting2: 'https://x.tv/get_file/9/abc/1.mp4/?t=1' };</script>"
check("chỉ có beacon → nil", HTMLVideoExtractor.extract(html: beaconOnly) == nil)

let alt = "var flashvars = { video_url: 'https://x.tv/low.mp4', video_alt_url: 'https://x.tv/hd.mp4' };"
check("ưu tiên video_alt_url", HTMLVideoExtractor.extract(html: alt)?.videoURL.absoluteString == "https://x.tv/hd.mp4")

let og = #"<meta property="og:title" content="Clip"><meta property="og:video" content="https://cdn.x/v.mp4?a=1&amp;b=2">"#
let ogFound = HTMLVideoExtractor.extract(html: og)
check("og:video mp4 + giải &amp;", ogFound?.videoURL.absoluteString == "https://cdn.x/v.mp4?a=1&b=2" && ogFound?.title == "Clip")

let ogPlayer = #"<meta property="og:video" content="https://x.com/embed/123">"#
check("og:video không phải mp4 → nil", HTMLVideoExtractor.extract(html: ogPlayer) == nil)

exit(failures == 0 ? 0 : 1)
