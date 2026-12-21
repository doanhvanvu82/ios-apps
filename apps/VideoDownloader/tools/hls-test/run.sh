#!/usr/bin/env bash
# Biên dịch các file Foundation-only của app (HLS parser, tải, AES, MediaCandidate…) cho Linux
# và chạy test. Fixture HLS thật sinh bằng ffmpeg: fMP4, TS và AES-128, phục vụ qua HTTP.
# Linux không có CommonCrypto nên AES-128 test qua openssl; iOS dùng CommonCrypto thật.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
SRC=../../Sources/VideoDownloader
FIXTURE="$OUT/hls"
mkdir -p "$FIXTURE/fmp4" "$FIXTURE/ts"

# --- Fixture HLS (ffmpeg) ---
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=size=320x180:rate=25:duration=6 -f lavfi -i sine=frequency=440:duration=6 \
    -c:v libx264 -g 25 -c:a aac -shortest \
    -f hls -hls_time 2 -hls_playlist_type vod -hls_segment_type fmp4 \
    -hls_fmp4_init_filename init.mp4 -hls_segment_filename "$FIXTURE/fmp4/seg_%d.m4s" "$FIXTURE/fmp4/index.m3u8"

# TS + AES-128 (khoá cố định 16 byte, IV do ffmpeg sinh theo sequence)
# URI trong playlist là tương đối với thư mục playlist (ts/) → key nằm cạnh playlist
printf '0123456789abcdef' > "$FIXTURE/ts/enc.key"
printf 'enc.key\n%s\n' "$FIXTURE/ts/enc.key" > "$FIXTURE/keyinfo"
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=size=320x180:rate=25:duration=6 -f lavfi -i sine=frequency=440:duration=6 \
    -c:v libx264 -g 25 -c:a aac -shortest \
    -f hls -hls_time 2 -hls_playlist_type vod -hls_segment_type mpegts -hls_key_info_file "$FIXTURE/keyinfo" \
    -hls_segment_filename "$FIXTURE/ts/seg_%d.ts" "$FIXTURE/ts/index.m3u8"

# Master playlist: variant fMP4 bandwidth cao + TS thấp → HLSDownloader chọn fMP4
cat > "$FIXTURE/master.m3u8" <<'EOF'
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=200000
ts/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=900000
fmp4/index.m3u8
EOF

# http.server không in port ra file (buffer) khi chạy nền → tự chọn port trống trước
PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
(cd "$FIXTURE" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1) &
SERVER_PID=$!
trap 'kill $SERVER_PID 2>/dev/null; rm -rf "$OUT"' EXIT
sleep 1

"${IOS_TOOLCHAIN:-$HOME/swift-dev}/usr/bin/swiftc" \
    "$SRC/HLSPlaylist.swift" "$SRC/HLSDownloader.swift" "$SRC/AES128CBC.swift" "$SRC/MediaCandidate.swift" \
    "$SRC/HTMLVideoExtractor.swift" main.swift -o "$OUT/test"
VD_HLS_BASE_URL="http://127.0.0.1:$PORT" "$OUT/test"
