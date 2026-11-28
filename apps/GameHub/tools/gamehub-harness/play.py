#!/usr/bin/env python3
"""Chơi tương tác một game trong harness: giữ WebKit mở, nhận lệnh theo lô.

    play.py start <thư-mục-game>          # chạy nền (setsid), sẵn sàng khi in "ready"
    play.py do "tap 291 214; wait 3; shot"  # một lô lệnh → in kết quả (ảnh, log mới, RAM, lỗi)
    play.py stop

Lệnh (toạ độ CSS của khung 852×393, giống iPhone ngang):
    tap X Y        chạm (touch)            click X Y    chuột trái     press X Y  giữ chuột 150 ms
    drag X1 Y1 X2 Y2                       key <Phím>   vd Enter, Escape, ArrowDown, Space
    wait <giây>    shot [tên]              eval <js>    chạy JS trong trang, in kết quả
Mỗi lô tự chụp một ảnh cuối nếu không có `shot`. Ảnh lưu ở /tmp/gh-play/shots/ (852×393).
"""
import json
import os
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run as R  # noqa: E402

DIR = "/tmp/gh-play"
SHOTS = os.path.join(DIR, "shots")


def resolve(game):
    """Nhận tên thư mục game (như các script khác) hoặc đường dẫn đầy đủ."""
    if os.path.isdir(game):
        return os.path.abspath(game)
    for root in R.GAME_ROOTS:
        p = os.path.join(root, game)
        if os.path.isdir(p):
            return p
    return os.path.abspath(game)


def serve(game):
    from playwright.sync_api import sync_playwright
    os.makedirs(SHOTS, exist_ok=True)
    R.build()
    server = subprocess.Popen([R.BIN, game], stdout=subprocess.PIPE, stderr=open(os.path.join(DIR, "server.log"), "w"), text=True)
    info = json.loads(server.stdout.readline())
    log_path = os.path.join(DIR, "console.log")
    log = open(log_path, "w", buffering=1)
    state = {"errors": 0, "crashed": False, "peak": 0, "n": 0}
    started = time.time()
    with sync_playwright() as pw:
        browser = pw.webkit.launch(env={**os.environ, "FONTCONFIG_FILE": R.FONTS_CONF})
        bpid = R.browser_pid()
        ctx = browser.new_context(viewport=R.VIEWPORT,
                                  device_scale_factor=float(os.environ.get("GAMEHUB_DSF", "3")),
                                  is_mobile=True,
                                  has_touch=True, user_agent=R.USER_AGENT)
        for s in info["scripts"]:
            ctx.add_init_script(R.init_script(s))
        with open(os.path.join(R.HERE, "wpe_shims.js")) as fh:  # lỗi riêng của WebKit Linux, xem file
            ctx.add_init_script(R.init_script({"source": fh.read(), "mainFrameOnly": False}))
        if os.environ.get("GAMEHUB_HARNESS_INJECT"):  # script gỡ lỗi thêm (như run.py)
            with open(os.environ["GAMEHUB_HARNESS_INJECT"]) as fh:
                ctx.add_init_script(R.init_script({"source": fh.read(), "mainFrameOnly": True}))
        page = ctx.new_page()

        def on_console(m):
            log.write(f"[{time.time() - started:6.1f}s] {m.type}: {m.text}\n")
            if m.type == "error":
                state["errors"] += 1
        page.on("console", on_console)
        page.on("pageerror", lambda e: (log.write(f"PAGEERROR: {e}\n"), state.__setitem__("errors", state["errors"] + 1)))
        page.on("crash", lambda _: state.__setitem__("crashed", True))
        page.on("response", lambda r: r.status >= 400 and log.write(f"[http] {r.status} {r.url}\n"))
        page.on("requestfailed", lambda r: log.write(f"[http] FAILED {r.url} {r.failure}\n"))
        page.on("request", lambda r: os.environ.get("GH_LOG_REQ") and log.write(f"[req] {r.url}\n"))
        stop = threading.Event()

        def sample():
            while not stop.wait(1.0):
                state["peak"] = max(state["peak"], R.web_process_rss(bpid))
        threading.Thread(target=sample, daemon=True).start()
        page.goto(info["url"], wait_until="commit")
        open(os.path.join(DIR, "ready"), "w").write(info["url"])

        while True:
            reqs = sorted(f for f in os.listdir(DIR) if f.startswith("cmd-") and f.endswith(".txt"))
            if not reqs:
                time.sleep(0.2)
                continue
            req = os.path.join(DIR, reqs[0])
            text = open(req).read()
            # Nhiều dòng → mỗi dòng một lệnh (để `eval` thoải mái dùng dấu ;).
            lines = [l.strip() for l in text.splitlines() if l.strip()]
            cmds = lines if len(lines) > 1 else [c.strip() for c in text.split(";") if c.strip()]
            os.remove(req)
            if cmds == ["stop"]:
                break
            shots, outputs, log_mark = [], [], os.path.getsize(log_path)
            for c in cmds:
                op, *a = c.split(" ", 1)
                args = a[0].split() if a else []
                try:
                    if op == "tap":
                        page.touchscreen.tap(float(args[0]), float(args[1]))
                    elif op == "click":
                        page.mouse.click(float(args[0]), float(args[1]))
                    elif op == "press":  # nhấn giữ ~150 ms (Ruffle/Flash bỏ sót click nhấn-thả cùng frame)
                        page.mouse.move(float(args[0]), float(args[1])); page.mouse.down()
                        page.wait_for_timeout(150); page.mouse.up()
                    elif op == "drag":
                        x1, y1, x2, y2 = map(float, args)
                        page.mouse.move(x1, y1); page.mouse.down()
                        page.mouse.move(x2, y2, steps=12); page.mouse.up()
                    elif op == "key":
                        page.keyboard.press(args[0])
                    elif op == "size":  # đổi khung nhìn để thử bố cục UI theo độ phân giải khác
                        page.set_viewport_size({"width": int(args[0]), "height": int(args[1])})
                    elif op == "wait":
                        page.wait_for_timeout(float(args[0]) * 1000)
                    elif op == "eval":
                        outputs.append(str(page.evaluate(a[0]))[:500])
                    elif op == "shot":
                        state["n"] += 1
                        p = os.path.join(SHOTS, f"{state['n']:03d}-{args[0] if args else 'shot'}.png")
                        page.screenshot(path=p, scale="css", timeout=15000)
                        shots.append(p)
                    else:
                        outputs.append(f"? lệnh lạ: {c}")
                except Exception as e:  # noqa: BLE001
                    outputs.append(f"! {c}: {str(e)[:200]}")
            if not shots and not state["crashed"]:
                state["n"] += 1
                p = os.path.join(SHOTS, f"{state['n']:03d}.png")
                try:
                    page.screenshot(path=p, scale="css", timeout=15000)
                    shots.append(p)
                except Exception as e:  # noqa: BLE001
                    outputs.append(f"! shot: {str(e)[:200]}")
            with open(log_path) as fh:
                fh.seek(log_mark)
                new_log = [l.rstrip() for l in fh.read().splitlines() if l.strip()]
            res = {"t": round(time.time() - started), "shots": shots, "out": outputs,
                   "log": new_log[-25:], "errors": state["errors"], "crashed": state["crashed"],
                   "rss_mb": R.web_process_rss(bpid), "peak_mb": state["peak"]}
            json.dump(res, open(req.replace("cmd-", "res-").replace(".txt", ".json"), "w"), ensure_ascii=False)
        stop.set()
        browser.close()
    server.kill()


def main():
    op = sys.argv[1]
    if op == "start":
        subprocess.run(["bash", "-c", f"pkill -f 'play.py serve' ; rm -rf {DIR}"])
        os.makedirs(DIR, exist_ok=True)
        subprocess.Popen(["setsid", sys.executable, os.path.abspath(__file__), "serve", resolve(sys.argv[2])],
                         stdout=open(os.path.join(DIR, "play.log"), "w"), stderr=subprocess.STDOUT)
        for _ in range(300):
            if os.path.exists(os.path.join(DIR, "ready")):
                print("ready", open(os.path.join(DIR, "ready")).read())
                return
            time.sleep(0.5)
        print("không khởi động được — xem", os.path.join(DIR, "play.log"))
    elif op == "serve":
        serve(sys.argv[2])
    elif op in ("do", "stop"):
        n = f"{time.time():.6f}"
        open(os.path.join(DIR, f"cmd-{n}.tmp"), "w").write("stop" if op == "stop" else sys.argv[2])
        os.rename(os.path.join(DIR, f"cmd-{n}.tmp"), os.path.join(DIR, f"cmd-{n}.txt"))
        if op == "stop":
            return
        res = os.path.join(DIR, f"res-{n}.json")
        while not os.path.exists(res):
            time.sleep(0.2)
            if subprocess.run(["pgrep", "-f", "play.py serve"], capture_output=True).returncode:
                print("tiến trình chơi đã dừng — xem", os.path.join(DIR, "play.log"))
                return
        time.sleep(0.1)
        r = json.load(open(res))
        print(f"t={r['t']}s RAM={r['rss_mb']}MB (đỉnh {r['peak_mb']}) lỗi={r['errors']} crash={r['crashed']}")
        for o in r["out"]:
            print("  >", o)
        for l in r["log"]:
            print("  |", l[:200])
        for s in r["shots"]:
            print("ảnh:", s)


if __name__ == "__main__":
    main()
