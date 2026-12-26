#!/usr/bin/env python3
"""
Phân loại game trong ~/Documents/Game vào 2 nhóm:

    1-ChoiDungTrucTiep/   — chạy được ngay (RPG Maker, TyranoBuilder, HTML5,
                            Godot/KiriKiri/Flash/Ren'Py 8.3 bản gốc nhờ runtime
                            trong app, game NW.js đóng gói trong .exe)
    3-ChuaChoiDuoc/       — chưa chơi được (Unity, GameMaker, BGI…)

Không còn nhóm "cần build lại": app chỉ chơi game chơi được trực tiếp.

Dùng:
    python3 tools/organize_games.py              # xem kế hoạch (mặc định)
    python3 tools/organize_games.py --apply      # di chuyển thật
    python3 tools/organize_games.py --status     # chỉ báo game MỚI / ĐỔI NHÓM

Nguyên tắc:
  • Game mới thả vào `~/Documents/Game/` (gốc) → sẽ tự được phân loại.
  • Game đã nằm trong nhóm → giữ nguyên, trừ khi detector đổi kết luận
    (ví dụ bạn nâng cấp detector) thì sẽ được chuyển sang nhóm đúng.
  • Không bao giờ xoá game.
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
APPLY = "--apply" in sys.argv
STATUS = "--status" in sys.argv

GROUPS = ("1-ChoiDungTrucTiep", "3-ChuaChoiDuoc")
GROUP_PREFIX = ("1-", "2-", "3-")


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


def classify(row):
    """→ (nhóm, engine, lý do). `row`: kết quả detector-cli của `path`."""
    if row is None:
        return "3-ChuaChoiDuoc", "unknown", "detector-cli không trả kết quả"
    eng = row["engine"]
    if row["playable"]:
        reason = "chạy được ngay"
        if row["packed"]:
            reason += " (đóng gói .asar / zip trong .exe)"
        return "1-ChoiDungTrucTiep", eng, reason
    return "3-ChuaChoiDuoc", eng, row["reason"] or "chưa có runtime"


def scan():
    """→ mọi game, thay đổi cần làm

    Mỗi game: {"name", "path", "current", "target", "eng", "reason", "is_new"}
    """
    games = []
    pending = []
    for entry in sorted(os.listdir(GAMES_DIR)):
        p = os.path.join(GAMES_DIR, entry)
        if not os.path.isdir(p):
            continue

        if entry.startswith(GROUP_PREFIX):
            # Thư mục nhóm → game nằm bên trong
            for sub in sorted(os.listdir(p)):
                sp = os.path.join(p, sub)
                if not os.path.isdir(sp):
                    continue
                game = {"name": sub, "path": sp, "current": entry, "is_new": False}
                games.append(game)
                pending.append(game)
        else:
            # Game mới nằm ở gốc
            game = {"name": entry, "path": p, "current": None, "is_new": True}
            games.append(game)
            pending.append(game)

    rows = detect_all([g["path"] for g in pending])
    for g in pending:
        g["target"], g["eng"], g["reason"] = classify(rows.get(g["path"]))
    return games


def main():
    if not os.path.isdir(GAMES_DIR):
        print(f"❌ Không thấy {GAMES_DIR}")
        return 1

    games = scan()
    total = len(games)
    new = [g for g in games if g["is_new"]]
    changed = [g for g in games if g["current"] and g["current"] != g["target"]]

    # --- Báo cáo ---
    print(f"════════ {GAMES_DIR} ════════\n")
    print(f"  Tổng: {total} game   |   Mới: {len(new)}   |   Đổi nhóm: {len(changed)}\n")

    for group in GROUPS:
        items = [g for g in games if g["target"] == group]
        print(f"┌─ {group} ({len(items)} game)")
        by_eng = {}
        for g in items:
            by_eng.setdefault((g["eng"], g["reason"]), []).append(g)
        for (eng, reason), lst in sorted(by_eng.items(), key=lambda x: -len(x[1])):
            print(f"│  {eng} — {reason}")
            for g in lst:
                mark = "  ← MỚI" if g["is_new"] else (
                    f"  ← đổi từ {g['current']}" if g["current"] != g["target"] else "")
                print(f"│     • {g['name']}{mark}")
        print("└─\n")

    if STATUS:
        if not new and not changed:
            print("✅ Không có gì cần phân loại. Thư mục đã cập nhật.")
        return 0

    if not APPLY:
        if new or changed:
            print(f"→ Có {len(new)} game mới và {len(changed)} game cần đổi nhóm.")
            print("  Chạy lại với --apply để thực hiện.")
        else:
            print("✅ Không có gì cần phân loại.")
        return 0

    # --- Thực thi ---
    moved = 0
    for g in games:
        if g["current"] == g["target"]:
            continue  # đã đúng chỗ
        dest_root = os.path.join(GAMES_DIR, g["target"])
        os.makedirs(dest_root, exist_ok=True)
        dst = os.path.join(dest_root, g["name"])
        if os.path.exists(dst):
            print(f"⚠️  Bỏ qua (đích đã tồn tại): {g['name']}")
            continue
        shutil.move(g["path"], dst)
        print(f"✅ {g['name']} → {g['target']}/")
        moved += 1

    print(f"\n{'✅ Đã phân loại ' + str(moved) + ' game' if moved else '✅ Không có gì cần di chuyển'}!")
    for group in GROUPS:
        p = os.path.join(GAMES_DIR, group)
        n = len([x for x in os.listdir(p) if os.path.isdir(os.path.join(p, x))]) if os.path.isdir(p) else 0
        print(f"   {group}: {n} game")
    return 0


if __name__ == "__main__":
    sys.exit(main())
