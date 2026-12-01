#!/usr/bin/env bash
# Biên dịch HTMLVideoExtractor.swift (chỉ Foundation) cho Linux và chạy test.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
"${IOS_TOOLCHAIN:-$HOME/swift-dev}/usr/bin/swiftc" \
    ../../Sources/VideoDownloader/HTMLVideoExtractor.swift main.swift -o "$OUT/test"
"$OUT/test"
