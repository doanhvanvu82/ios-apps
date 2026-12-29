#!/usr/bin/env python3
"""
Phân loại game trong ~/Documents/Game/Games:

    game chơi được  → chuyển sang ~/Documents/Game/Not copied/
    game chưa chơi được → giữ nguyên ở Games/

(`Copied/` do người dùng tự chuyển sang sau khi copy lên iPhone — script không đụng.)

Quét bằng chính EngineDetector.swift của app (tools/detector-cli).
Không bao giờ xoá game.

Dùng:
    python3 tools/organize_games.py            # phân loại và di chuyển luôn
    python3 tools/organize_games.py --dry-run  # xem kế hoạch, không di chuyển
"""
import glob
import json
import os
import shutil
import subprocess
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
# Nhận diện bằng chính EngineDetector.swift của app (tools/detector-cli) — trước
# đây dùng bản Python viết lại nên lệch mỗi khi app thêm loại game mới.
DETECTOR_PKG = os.path.join(_HERE, "detector-cli")
DETECTOR_BIN = os.path.join(DETECTOR_PKG, ".build", "release", "detector-cli")

GAMES_DIR = os.path.expanduser("~/Documents/Game")
INCOMING, WAITING, COPIED = "Games", "Not copied", "Copied"

DRY_RUN = "--dry-run" in sys.argv or "--status" in sys.argv


def ensure_detector():
    """Build detector-cli nếu chưa có hoặc mã nhận diện của app mới hơn."""
    sources = glob.glob(os.path.join(DETECTOR_PKG, "Sources", "detector-cli", "*.swift"))
    newest = max(os.path.getmtime(os.path.realpath(f)) for f in sources)
    if os.path.isfile(DETECTOR_BIN) and os.path.getmtime(DETECTOR_BIN) >= newest:
        return
    print("… build tools/detector-cli (EngineDetector của app)", flush=True)
    # Cùng toolchain với build.sh — swift không nằm trong PATH.
    toolchain = os.environ.get("IOS_TOOLCHAIN", os.path.expanduser("~/swift-dev"))
    swift = shutil.which("swift") or os.path.join(toolchain, "usr", "bin", "swift")
    subprocess.run([swift, "build", "-c", "release", "--package-path", DETECTOR_PKG],
                   check=True, stdout=subprocess.DEVNULL)


def detect_all(paths):
    """→ {path: {"engine", "name", "playable", "reason", "entry", "packed"}}"""
    if not paths:
        return {}
    ensure_detector()
    out = subprocess.run([DETECTOR_BIN, *paths], check=True, capture_output=True, text=True).stdout
    rows = [json.loads(line) for line in out.splitlines() if line.strip()]
    return {r["path"]: r for r in rows}


def list_dirs(path):
    if not os.path.isdir(path):
        return []
    return sorted(e for e in os.listdir(path) if os.path.isdir(os.path.join(path, e)))


def _video_codec(path):
    """Codec video của file (vd 'av1', 'h264', 'vp9') — '' nếu không đọc được."""
    if shutil.which("ffprobe") is None:
        return ""
    r = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0",
         "-show_entries", "stream=codec_name", "-of", "csv=p=0", path],
        capture_output=True, text=True)
    return r.stdout.strip().lower()


def transcode_videos(game_path):
    """iPhone WebKit không phát được:
    - video VP8/OGV (.ogv)           → transcode sang .mp4 cùng tên
    - video AV1 trong .mp4           → transcode sang H.264, ghi đè cùng tên
      (giữ bản AV1 ở `<tên>.av1.mp4`)
    Cả hai trường hợp đều để server app trả H.264 khi game xin file gốc troops."""
    if shutil.which("ffmpeg") is None:
        return 0
    done = 0
    for dp, _dns, fns in os.walk(game_path):
        for fn in fns:
            low = fn.lower()
            if low.endswith(".ogv"):
                src = os.path.join(dp, fn)
                dst = src[:-4] + ".mp4"
                if os.path.exists(dst) and os.path.getmtime(dst) >= os.path.getmtime(src):
                    continue
                print(f"  ⏳ transcode {os.path.relpath(src, game_path)} …", flush=True)
                r = subprocess.run(
                    ["ffmpeg", "-y", "-v", "error", "-i", src, "-c:v", "libx264", "-preset", "fast",
                     "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-c:a", "aac", dst],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                if r.returncode == 0:
                    done += 1
                else:
                    os.path.exists(dst) and os.remove(dst)
                    print(f"  ⚠️ transcode lỗi: {os.path.relpath(src, game_path)}")
            elif low.endswith(".mp4"):
                src = os.path.join(dp, fn)
                if _video_codec(src) != "av1":
                    continue
                bak = src[:-4] + ".av1.mp4"
                tmp = src[:-4] + ".h264.mp4"
                print(f"  ⏳ transcode AV1 {os.path.relpath(src, game_path)} …", flush=True)
                r = subprocess.run(
                    ["ffmpeg", "-y", "-v", "error", "-i", src, "-c:v", "libx264", "-preset", "medium", "-crf", "20",
                     "-pix_fmt", "yuv420p", "-profile:v", "high", "-level", "4.2",
                     "-movflags", "+faststart", "-c:a", "aac", "-b:a", "192k", tmp],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                if r.returncode == 0 and os.path.getsize(tmp) > 1000:
                    if not os.path.exists(bak):
                        os.rename(src, bak)
                    os.rename(tmp, src)
                    done += 1
                else:
                    os.path.exists(tmp) and os.remove(tmp)
                    print(f"  ⚠️ transcode AV1 lỗi: {os.path.relpath(src, game_path)}")
    return done


def move(path, group):
    src_root = os.path.dirname(path)
    name = os.path.basename(path)
    dest_root = os.path.join(GAMES_DIR, group)
    dst = os.path.join(dest_root, name)
    if os.path.abspath(src_root) == os.path.abspath(dest_root):
        return False
    if os.path.exists(dst):
        print(f"⚠️  Bỏ qua (đích đã tồn tại): {name} → {group}/")
        return False
    if DRY_RUN:
        print(f"  (dry-run) {name} → {group}/")
        return True
    os.makedirs(dest_root, exist_ok=True)
    shutil.move(path, dst)
    print(f"✅ {name} → {group}/")
    if group == WAITING:
        if transcode_videos(dst):
            print(f"   ↳ đã transcode video (OGV/AV1) → H.264")
    return True


def main():
    if not os.path.isdir(GAMES_DIR):
        print(f"❌ Không thấy {GAMES_DIR}")
        return 1

    incoming_root = os.path.join(GAMES_DIR, INCOMING)
    os.makedirs(incoming_root, exist_ok=True)
    os.makedirs(os.path.join(GAMES_DIR, WAITING), exist_ok=True)

    incoming = [os.path.join(incoming_root, n) for n in list_dirs(incoming_root)]
    rows = detect_all(incoming)
    for path in incoming:
        row = rows.get(path)
        if row and row["playable"]:
            move(path, WAITING)
        else:
            eng = row["engine"] if row else "unknown"
            print(f"  • {os.path.basename(path)} — chưa chơi được ({eng})")

    print()
    for group in (INCOMING, WAITING, COPIED):
        print(f"   {group}: {len(list_dirs(os.path.join(GAMES_DIR, group)))} game")
    return 0


if __name__ == "__main__":
    sys.exit(main())
