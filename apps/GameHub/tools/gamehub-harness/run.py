#!/usr/bin/env python3
"""Mở game bằng chính server + script của GameHub (gamehub-harness) trong WebKit
của Playwright giả lập iPhone ngang, rồi ghi lại: ảnh chụp theo thời gian, console,
lỗi JS, request lỗi, RAM tiến trình web. Kết quả: <out>/report.md + mỗi game một thư mục.

  tools/gamehub-harness/run.py [thư-mục-game ...] [--wait 45] [--out DIR] [--headed]

Không truyền game → mọi game trong ~/Documents/Game/{1-ChoiDungTrucTiep,2-DaBuildLai}.
Cần: pip playwright + `python3 -m playwright install webkit` (xem README.md cùng thư mục).
"""
import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from datetime import datetime

from PIL import Image
from playwright.sync_api import sync_playwright

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, ".build", "release", "gamehub-harness")
REPO = os.path.abspath(os.path.join(HERE, "../../../.."))
GAME_ROOTS = [os.path.expanduser("~/Documents/Game/1-ChoiDungTrucTiep"),
              os.path.expanduser("~/Documents/Game/2-DaBuildLai"),
              os.path.expanduser("~/Documents/Game/2-DaBuildLai/DaChoiDuoc"),
              os.path.expanduser("~/Documents/Game/2-DaBuildLai/ChuaChoiDuoc")]
GROUP_DIRS = {"DaChoiDuoc", "ChuaChoiDuoc"}  # nhóm con của 2-DaBuildLai, không phải game
# WebKit treo 100% CPU khi fontconfig phải xét hàng nghìn font của máy → chỉ cho vài bộ font.
FONTS_CONF = os.path.join(HERE, "fonts.conf")

# iPhone 15/16 nằm ngang (điểm CSS). UA giống WKWebView: không có "Version/… Safari".
VIEWPORT = {"width": 852, "height": 393}
USER_AGENT = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
              "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148")
SHOT_TIMES = (5, 15, 30)


def build():
    sources = glob.glob(os.path.join(HERE, "Sources", "gamehub-harness", "*.swift"))
    newest = max(os.path.getmtime(os.path.realpath(p)) for p in sources)
    if os.path.exists(BIN) and os.path.getmtime(BIN) >= newest:
        return
    print("… build gamehub-harness", flush=True)
    toolchain = os.environ.get("IOS_TOOLCHAIN", os.path.expanduser("~/swift-dev"))
    swift = shutil.which("swift") or os.path.join(toolchain, "usr", "bin", "swift")
    subprocess.run([swift, "build", "-c", "release", "--package-path", HERE], check=True)


def slug(name):
    return re.sub(r"[^\w.-]+", "_", name).strip("_")[:80]


def frame_stats(png):
    """(tỉ lệ điểm ảnh không gần đen, độ lệch chuẩn độ sáng). Lệch chuẩn ~0 = màn một màu
    (canvas Unity trống, trang trắng) dù không đen."""
    px = Image.open(png).convert("L").resize((160, 74)).tobytes()
    mean = sum(px) / len(px)
    std = (sum((v - mean) ** 2 for v in px) / len(px)) ** 0.5
    return sum(1 for v in px if v > 24) / len(px), std


def web_process_rss(browser_pid):
    """Tổng RSS (MB) các tiến trình WPEWebProcess con của trình duyệt."""
    total = 0
    for stat in glob.glob("/proc/[0-9]*/stat"):
        try:
            with open(stat) as f:
                fields = f.read().rsplit(")", 1)[1].split()
            pid = stat.split("/")[2]
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                cmd = f.read()
        except OSError:
            continue
        if b"WPEWebProcess" in cmd and _is_descendant(int(pid), browser_pid):
            total += int(fields[21]) * os.sysconf("SC_PAGE_SIZE")
    return total // (1024 * 1024)


def _is_descendant(pid, ancestor):
    while pid > 1:
        if pid == ancestor:
            return True
        try:
            with open(f"/proc/{pid}/stat") as f:
                pid = int(f.read().rsplit(")", 1)[1].split()[1])
        except OSError:
            return False
    return False


def browser_pid():
    """PID tiến trình MiniBrowser mới nhất (Playwright không lộ PID của WebKit)."""
    pids = []
    for cmdline in glob.glob("/proc/[0-9]*/cmdline"):
        try:
            with open(cmdline, "rb") as f:
                if b"MiniBrowser" in f.read().split(b"\0")[0]:
                    pids.append(int(cmdline.split("/")[2]))
        except OSError:
            pass
    return max(pids) if pids else 0


def init_script(script):
    """Giả lập WKUserScript `atDocumentStart`: WebKit iOS chạy script khi đã có
    `document.documentElement`, còn init script của Playwright chạy sớm hơn (chưa có
    phần tử gốc, localStorage chưa dùng được). Chờ phần tử gốc rồi chạy bằng eval gián
    tiếp (giữ biến toàn cục như script gốc) — trước mọi script của trang vì parser chạy
    microtask trước khi thực thi script. `mainFrameOnly` → chỉ chạy ở khung chính.
    Bỏ qua about:blank mà Playwright mở trước (app nạp thẳng URL game)."""
    guard = "window === window.top" if script["mainFrameOnly"] else "true"
    return ("(function(run) {\n"
            f"  if (!({guard}) || location.protocol.indexOf('http') !== 0) return;\n"
            "  if (document.documentElement) { run(); return; }\n"
            "  new MutationObserver(function(_, o) {\n"
            "    if (document.documentElement) { o.disconnect(); run(); }\n"
            "  }).observe(document, { childList: true });\n"
            "})(function() { (0, eval)(" + json.dumps(script["source"]) + "); });")


def run_game(pw, game_dir, out_dir, wait, headed, taps=()):
    name = os.path.basename(game_dir.rstrip("/"))
    gdir = os.path.join(out_dir, slug(name))
    os.makedirs(gdir, exist_ok=True)
    result = {"game": name, "dir": game_dir, "status": "?", "errors": [], "http_errors": [],
              "console_errors": 0, "shots": [], "peak_rss_mb": 0}

    server_log = open(os.path.join(gdir, "server.log"), "w")
    server = subprocess.Popen([BIN, game_dir], stdout=subprocess.PIPE, stderr=server_log, text=True)
    try:
        info = json.loads(server.stdout.readline() or "{}")
        result.update(engine=info.get("engine", "?"), playable=info.get("playable", False))
        if not info.get("playable"):
            result["status"] = "UNSUPPORTED"
            result["errors"].append(info.get("reason", ""))
            return result

        browser = pw.webkit.launch(headless=not headed,
                                   env={**os.environ, "FONTCONFIG_FILE": FONTS_CONF})
        bpid = browser_pid()
        context = browser.new_context(viewport=VIEWPORT, device_scale_factor=3, is_mobile=True,
                                      has_touch=True, user_agent=USER_AGENT)
        for script in info["scripts"]:
            context.add_init_script(init_script(script))
        with open(os.path.join(HERE, "wpe_shims.js")) as fh:  # lỗi riêng của WebKit Linux, xem file
            context.add_init_script(init_script({"source": fh.read(), "mainFrameOnly": False}))
        if os.environ.get("GAMEHUB_HARNESS_INJECT"):  # script gỡ lỗi thêm, chạy sau script của app
            with open(os.environ["GAMEHUB_HARNESS_INJECT"]) as fh:
                context.add_init_script(init_script({"source": fh.read(), "mainFrameOnly": True}))
        page = context.new_page()

        log = open(os.path.join(gdir, "console.log"), "w")
        started = time.time()
        stamp = lambda: f"[{time.time() - started:6.1f}s]"
        requests = {"count": 0, "last": started}

        def on_console(msg):
            log.write(f"{stamp()} {msg.type}: {msg.text}\n")
            if msg.type == "error":
                result["console_errors"] += 1
                if len(result["errors"]) < 20:
                    result["errors"].append(msg.text[:300])

        def on_pageerror(err):
            log.write(f"{stamp()} PAGEERROR: {err}\n")
            if len(result["errors"]) < 20:
                result["errors"].append(f"pageerror: {str(err)[:300]}")

        def on_response(resp):
            requests["count"] += 1
            requests["last"] = time.time()
            if resp.status >= 400:
                result["http_errors"].append(f"{resp.status} {resp.url.split('/', 3)[-1][:150]}")

        def on_crash(_):
            log.write(f"{stamp()} CRASH: tiến trình web chết\n")
            result["crashed"] = True

        page.on("console", on_console)
        page.on("pageerror", on_pageerror)
        page.on("response", on_response)
        page.on("requestfailed", lambda r: result["http_errors"].append(f"FAILED {r.url.split('/', 3)[-1][:150]} {r.failure}"))
        page.on("crash", on_crash)

        stop = threading.Event()

        def sample_rss():
            while not stop.wait(1.0):
                result["peak_rss_mb"] = max(result["peak_rss_mb"], web_process_rss(bpid))
        threading.Thread(target=sample_rss, daemon=True).start()

        try:
            page.goto(info["url"], wait_until="commit", timeout=30000)
        except Exception as e:  # noqa: BLE001 — ghi lỗi vào báo cáo, chạy tiếp game khác
            result["errors"].append(f"goto: {e}")

        def shot(label):
            save(result, gdir)  # bị watchdog giết giữa chừng vẫn còn kết quả tới lúc đó
            path = os.path.join(gdir, f"{label}.png")
            try:
                page.screenshot(path=path, timeout=15000)
                lit, std = frame_stats(path)
                result["shots"].append({"label": label, "lit": round(lit, 3), "std": round(std, 1)})
            except Exception as e:  # noqa: BLE001
                result["shots"].append({"label": label, "lit": None, "error": str(e)[:200]})

        for t in SHOT_TIMES + (wait,):
            if t > wait:
                continue
            delay = started + t - time.time()
            if delay > 0:
                page.wait_for_timeout(delay * 1000)
            shot(f"t{t:03d}")
            if result.get("crashed"):
                break

        if not result.get("crashed"):
            # Thử tương tác: chạm giữa màn, Enter, chạm lần nữa.
            try:
                page.touchscreen.tap(VIEWPORT["width"] // 2, VIEWPORT["height"] // 2)
                page.wait_for_timeout(3000)
                page.keyboard.press("Enter")
                page.wait_for_timeout(3000)
                page.mouse.click(VIEWPORT["width"] // 2, VIEWPORT["height"] // 2)
                page.wait_for_timeout(4000)
            except Exception as e:  # noqa: BLE001
                result["errors"].append(f"input: {e}")
            shot("after-input")
            # --taps: kịch bản "x,y" (chạm, toạ độ CSS khung 852×393) hoặc "k:<phím>"; mỗi bước chờ 4 s rồi chụp.
            for n, step in enumerate(taps, 1):
                try:
                    if isinstance(step, str):
                        page.keyboard.press(step)
                    else:
                        page.mouse.click(*step)
                    page.wait_for_timeout(4000)
                except Exception as e:  # noqa: BLE001
                    result["errors"].append(f"tap {n}: {e}")
                shot(f"tap{n:02d}")
            try:
                result["page"] = page.evaluate("""() => {
                  const c = document.querySelector('canvas');
                  // Màn tải của runtime còn hiện = game chưa vào được (Unity, Godot).
                  const shown = el => {
                    if (!el || el.offsetParent === null) return false;
                    for (let e = el; e; e = e.parentElement) {
                      const st = getComputedStyle(e);
                      if (st.visibility === 'hidden' || +st.opacity === 0) return false;
                    }
                    return true;
                  };
                  const loader = ['#unity-loading-bar', '#status', '#loading']
                    .find(sel => shown(document.querySelector(sel))) || null;
                  return { title: document.title, readyState: document.readyState,
                           canvas: c ? c.width + 'x' + c.height : null, loader,
                           crossOriginIsolated: self.crossOriginIsolated };
                }""")
            except Exception as e:  # noqa: BLE001
                result["errors"].append(f"evaluate: {e}")

        stop.set()
        result["requests"] = requests["count"]
        result["idle_s"] = round(time.time() - requests["last"], 1)
        log.close()
        browser.close()

        shots = [s for s in result["shots"] if s["lit"] is not None]
        final = shots[-1]["lit"] if shots else 0
        flat = shots[-1]["std"] < 4 if shots else True
        if result.get("crashed"):
            result["status"] = "CRASH"
        elif final < 0.01:
            result["status"] = "BLACK"
        elif (result.get("page") or {}).get("loader"):
            result["status"] = "STUCK-LOADING"
        elif flat:
            result["status"] = "BLANK"
        elif any(e.startswith("pageerror") for e in result["errors"]):
            result["status"] = "JS-ERROR"
        else:
            result["status"] = "OK"
        return result
    finally:
        server.kill()
        server_log.close()
        save(result, gdir)


def save(result, gdir):
    with open(os.path.join(gdir, "result.json"), "w") as f:
        json.dump(result, f, ensure_ascii=False, indent=2)


def write_report(out_dir, results):
    lines = ["# GameHub harness — " + datetime.now().strftime("%Y-%m-%d %H:%M"), "",
             "| Game | Engine | Kết quả | Sáng (5/15/30/cuối/sau input) | Lỗi console | HTTP lỗi | RAM đỉnh | Lỗi đầu |",
             "|---|---|---|---|---|---|---|---|"]
    for r in results:
        lit = "/".join("-" if s["lit"] is None else f"{s['lit']:.2f}" for s in r["shots"])
        first = (r["errors"][0] if r["errors"] else "").replace("|", "\\|").replace("\n", " ")[:120]
        lines.append(f"| {r['game']} | {r.get('engine', '?')} | {r['status']} | {lit} | "
                     f"{r['console_errors']} | {len(r['http_errors'])} | {r['peak_rss_mb']} MB | {first} |")
    path = os.path.join(out_dir, "report.md")
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")
    return path


def run_isolated(game, args):
    """Mỗi game một tiến trình con + hạn giờ: tiến trình web chết có khi làm Playwright
    treo vĩnh viễn — giết cả nhóm tiến trình (server, WebKit) rồi chạy game kế."""
    cmd = [sys.executable, os.path.abspath(__file__), "--one", "--wait", str(args.wait), "--out", args.out,
           "--taps", args.taps, game]
    if args.headed:
        cmd.append("--headed")
    proc = subprocess.Popen(cmd, start_new_session=True)
    try:
        proc.wait(timeout=args.wait + 150 + 6 * (args.taps.count(";") + 1))
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, 9)
        proc.wait()
    path = os.path.join(args.out, slug(os.path.basename(game.rstrip("/"))), "result.json")
    try:
        with open(path) as f:
            r = json.load(f)
        if r["status"] == "?":
            r["status"] = "HANG"
        return r
    except (OSError, ValueError):
        return {"game": os.path.basename(game.rstrip("/")), "status": "HANG", "errors": [],
                "http_errors": [], "console_errors": 0, "shots": [], "peak_rss_mb": 0}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("games", nargs="*")
    ap.add_argument("--wait", type=int, default=45, help="giây chờ trước khi thử tương tác")
    ap.add_argument("--out", default=os.path.join(REPO, ".state", "harness",
                                                  datetime.now().strftime("%Y%m%d-%H%M%S")))
    ap.add_argument("--headed", action="store_true")
    ap.add_argument("--taps", default="", help='chạm thêm sau khi chờ, vd "290,212;426,300"')
    ap.add_argument("--one", action="store_true", help=argparse.SUPPRESS)
    args = ap.parse_args()

    if args.one:  # tiến trình con: một game, kết quả ở <out>/<game>/result.json
        with sync_playwright() as pw:
            taps = [t[2:] if t.startswith("k:") else tuple(int(v) for v in t.split(","))
                    for t in args.taps.split(";") if t.strip()]
            run_game(pw, os.path.abspath(args.games[0]), args.out, args.wait, args.headed, taps)
        return 0

    games = args.games or sorted(d for root in GAME_ROOTS for d in glob.glob(os.path.join(root, "*"))
                                 if os.path.isdir(d) and os.path.basename(d) not in GROUP_DIRS)
    build()
    os.makedirs(args.out, exist_ok=True)
    results = []
    for i, game in enumerate(games, 1):
        name = os.path.basename(game.rstrip("/"))
        print(f"[{i}/{len(games)}] {name}", flush=True)
        r = run_isolated(game, args)
        print(f"    → {r['status']} · RAM {r['peak_rss_mb']} MB · lỗi {r['console_errors']}", flush=True)
        results.append(r)
        write_report(args.out, results)
    print("Báo cáo:", os.path.join(args.out, "report.md"))


if __name__ == "__main__":
    sys.exit(main())
