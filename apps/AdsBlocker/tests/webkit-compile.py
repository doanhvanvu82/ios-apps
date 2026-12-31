#!/usr/bin/env python3
"""Biên dịch ruleset đã sinh bằng WebKitGTK (cùng bộ biên dịch content blocker với Safari).

    python3 tests/webkit-compile.py      # sau tools/build-filters.mjs; cần gir1.2-webkit-6.0 (hoặc webkit2-4.1)

Đổi rule DNR sang định dạng WebKit như _WKWebExtensionDeclarativeNetRequestRule.mm, gộp mọi ruleset thành một danh sách
rồi biên dịch: lỗi (rule sai, quá số lượng) = Safari cũng từ chối toàn bộ. Không kiểm được RAM/thời gian trên iPhone.
"""
import json
import re
import sys
import tempfile
import time
from pathlib import Path

import gi

for name, version in (("WebKit", "6.0"), ("WebKit2", "4.1")):
    try:
        gi.require_version(name, version)
        WebKit = getattr(__import__("gi.repository", fromlist=[name]), name)
        break
    except (ValueError, ImportError):
        continue
else:
    sys.exit("Thiếu WebKitGTK (gir1.2-webkit-6.0).")
from gi.repository import GLib  # noqa: E402

EXT = Path(__file__).resolve().parent.parent / "WebExtension"
FILES = ["rules/ad_domains.json", "filters/ads_network.json", "filters/tracking_network.json"]
TYPES = {"font": "font", "image": "image", "main_frame": "top-document", "media": "media", "other": "other", "ping": "ping",
         "script": "script", "stylesheet": "style-sheet", "sub_frame": "child-document", "websocket": "websocket", "xmlhttprequest": "fetch"}
KEYS = {"domainType", "requestDomains", "resourceTypes", "excludedResourceTypes", "urlFilter", "initiatorDomains",
        "excludedInitiatorDomains", "isUrlFilterCaseSensitive"}
HOST = r"^[^:]+://+([^:/]+\.)?"


def regex(url_filter):
    if not url_filter:
        return ".*"
    anchored, start, end = url_filter.startswith("||"), False, False
    body = url_filter[2:] if anchored else url_filter
    if not anchored and body.startswith("|"):
        start, body = True, body[1:]
    if body.endswith("|"):
        end, body = True, body[:-1]
    body = re.sub(r"([?+\[(){}$|\\.])", r"\\\1", body).replace("*", ".*").replace("^", "[^a-zA-Z0-9_.%-]")
    return (HOST if anchored else "^" if start else "") + body + ("$" if end else "")


def convert(rule):
    c = rule["condition"]
    unknown = set(c) - KEYS
    assert not unknown, f"khoá Safari không hiểu: {unknown}"
    assert not ("resourceTypes" in c and "excludedResourceTypes" in c), f"rule {rule['id']}: hai khoá loại tài nguyên"
    if "resourceTypes" in c:
        types = [TYPES[t] for t in c["resourceTypes"] if t in TYPES]
        if not types:
            return  # Safari báo lỗi và bỏ riêng rule này.
    else:
        excluded = c.get("excludedResourceTypes", ["main_frame"])
        types = [v for k, v in TYPES.items() if k not in excluded]
    frames = lambda domains: [HOST + re.sub(r"([.\-])", lambda m: "\\." if m[1] == "." else "-", d) + "/.*" for d in domains]
    for url_filter in [f"||{d}" for d in c["requestDomains"]] if "requestDomains" in c else [c.get("urlFilter")]:
        trigger = {"url-filter": regex(url_filter), "resource-type": types}
        if c.get("isUrlFilterCaseSensitive"):
            trigger["url-filter-is-case-sensitive"] = True
        if "domainType" in c:
            trigger["load-type"] = [{"firstParty": "first-party", "thirdParty": "third-party"}[c["domainType"]]]
        action = "ignore-following-rules" if rule["action"]["type"] == "allow" else "block"
        include, exclude = c.get("initiatorDomains"), c.get("excludedInitiatorDomains")
        if include and exclude:
            yield {"action": {"type": "ignore-following-rules"}, "trigger": {**trigger, "if-frame-url": frames(exclude)}}
        if include:
            trigger["if-frame-url"] = frames(include)
        elif exclude:
            trigger["unless-frame-url"] = frames(exclude)
        yield {"action": {"type": action}, "trigger": trigger}


rules = [r for f in FILES for r in json.loads((EXT / f).read_text())]
rules.sort(key=lambda r: (-r.get("priority", 1), r["action"]["type"] != "allow"))
compiled = [w for r in rules for w in convert(r)]
loop, result, started = GLib.MainLoop(), {}, time.time()


def done(store, res):
    try:
        store.save_finish(res)
    except GLib.Error as error:
        result["error"] = error.message
    loop.quit()


with tempfile.TemporaryDirectory() as folder:
    store = WebKit.UserContentFilterStore.new(folder)
    store.save("adsblocker", GLib.Bytes.new(json.dumps(compiled).encode()), None, done)
    loop.run()
    size = sum(f.stat().st_size for f in Path(folder).rglob("*") if f.is_file())
print(f"{len(compiled)} rule, {time.time() - started:.1f} giây, {size / 1e6:.1f} MB")
if "error" in result:
    sys.exit(f"✖ WebKit từ chối: {result['error']}")
print("✔ WebKit biên dịch được toàn bộ bộ lọc")
