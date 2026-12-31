#!/usr/bin/env bash
# Biên dịch phần logic (chỉ dùng Foundation) cho Linux và chạy test.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
SRC=../../Sources/MoneyLog
"${IOS_TOOLCHAIN:-$HOME/swift-dev}/usr/bin/swiftc" -swift-version 5 \
    "$SRC/Book.swift" "$SRC/EntryDraft.swift" "$SRC/DriveAPI.swift" "$SRC/Query.swift" main.swift -o "$OUT/test"
"$OUT/test"
