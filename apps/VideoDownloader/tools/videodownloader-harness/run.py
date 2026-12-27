#!/usr/bin/env python3
"""
VideoDownloader Harness — test video extraction trên Linux (Playwright WebKit)

Chạy đúng JS extraction của app trên WebKit (cùng nhân Safari) giả lập iPhone.
Mỗi URL: chụp ảnh, console log, network request, kết quả extraction.

Usage:
  python3 run.py <URL>                    # test 1 URL
  python3 run.py --list urls.txt          # test nhiều URL từ file (mỗi dòng 1 URL)
  python3 run.py --wait 30 <URL>          # chờ lâu hơn (default 30s)

Output: .state/videodownloader-harness/<timestamp>/<domain>/
  - extraction.json    : kết quả extraction (videoURL, title, thumbnail, duration, error)
  - console.log        : console.log/error/warn từ page
  - network.log        : network requests (filter video)
  - screenshot.png     : ảnh trang sau khi load xong
  - page.html          : HTML sau khi render
"""

import json
import sys
import os
import argparse
import time
from pathlib import Path
from datetime import datetime
from urllib.parse import urlparse
from playwright.sync_api import sync_playwright

# Build harness binary if needed
HARNESS_BIN = Path(__file__).parent / ".build/release/videodownloader-harness"
# Swift toolchain path
SWIFT_PATH = os.path.expanduser("~/swift-dev/usr/bin")

def build_harness():
    """Build Swift harness binary."""
    env = os.environ.copy()
    env["PATH"] = f"{SWIFT_PATH}:{env['PATH']}"
    import subprocess
    result = subprocess.run(
        f"cd {Path(__file__).parent} && {SWIFT_PATH}/swift build -c release --product videodownloader-harness 2>&1",
        shell=True, capture_output=True, text=True, env=env
    )
    if result.returncode != 0:
        print("❌ Build harness failed")
        print(result.stderr)
        return False
    return True

# iPhone landscape viewport (same as GameHub)
VIEWPORT = {"width": 852, "height": 393}
USER_AGENT = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

def get_extraction_script(url: str) -> dict:
    """Get extraction script from Swift harness."""
    import subprocess
    env = os.environ.copy()
    env["PATH"] = f"{SWIFT_PATH}:{env['PATH']}"
    result = subprocess.run(
        [str(HARNESS_BIN), url, "--json"],
        capture_output=True, text=True, timeout=10,
        env=env
    )
    if result.returncode != 0:
        raise RuntimeError(f"Harness failed: {result.stderr}")
    # Parse JSON output (single line)
    for line in result.stdout.strip().split('\n'):
        try:
            return json.loads(line)
        except json.JSONDecodeError:
            continue
    raise RuntimeError("No JSON output from harness")

def run_extraction(url: str, output_dir: Path, wait_time: int = 30):
    """Run extraction using Playwright WebKit (sync version)."""
    
    # Get extraction script from harness (đọc thẳng Media/extraction.js của app)
    harness_data = get_extraction_script(url)
    script = harness_data["script"]
    early_script = harness_data["earlyScript"]
    wait_for = harness_data.get("waitFor", ["videoExtractor"])
    timeout = harness_data.get("timeout", 30000)
    
    print(f"🎯 Testing: {url}")
    print(f"   Script: {len(script)} chars")
    
    output_dir.mkdir(parents=True, exist_ok=True)
    
    console_logs = []
    network_logs = []
    extraction_result = None
    extraction_done = False
    frame_candidates = []
    
    def handle_message(data):
        nonlocal extraction_result, extraction_done
        try:
            if isinstance(data, dict) and "candidate" in data:
                frame_candidates.append(data["candidate"])
                return
            # Như app: message debug (không có videoURL/error) chỉ ghi log, không kết thúc
            if isinstance(data, dict) and "debug" in data and "videoURL" not in data and "error" not in data:
                console_logs.append({"type": "debug", "text": str(data["debug"]), "timestamp": time.time()})
                return
            # Như app: frame chính không thấy nhưng frame con đã báo → dùng ứng viên đầu tiên
            if isinstance(data, dict) and "error" in data and frame_candidates and not str(data["error"]).startswith("CLOUDFLARE"):
                data = {**data, "frameCandidates": frame_candidates}
            extraction_result = data
            extraction_done = True
        except Exception as e:
            console_logs.append({
                "type": "harness_error",
                "text": f"Failed to parse extraction message: {e}",
                "timestamp": time.time()
            })
    
    with sync_playwright() as p:
        # Launch WebKit (Safari engine) - matching GameHub approach
        browser = p.webkit.launch(headless=True, env={**os.environ, "FONTCONFIG_FILE": "/home/vudv/Documents/Code/ios/apps/GameHub/tools/gamehub-harness/fonts.conf"})
        
        # iPhone landscape viewport (same as GameHub)
        context = browser.new_context(
            viewport=VIEWPORT,
            device_scale_factor=3,
            is_mobile=True,
            has_touch=True,
            user_agent=USER_AGENT,
        )
        
        # Grant permissions (only if supported)
        try:
            context.grant_permissions(["clipboard-read"])
        except:
            pass
        
        # Block problematic scripts that cause crashes on camstreams.tv (at context level, before page creation)
        if "camstreams.tv" in url:
            context.route("/js/x7k9m2.js", lambda route: route.abort())
            context.route("**/aclib.js", lambda route: route.abort())
            context.route("**/vitting.org/**", lambda route: route.abort())
            context.route("**/namebrain.org/**", lambda route: route.abort())
            context.route("**/static.nresystems.com/**", lambda route: route.abort())
            context.route("**/acscdn.com/**", lambda route: route.abort())
        
        page = context.new_page()
        
        # Capture console
        page.on("console", lambda msg: console_logs.append({
            "type": msg.type,
            "text": msg.text,
            "location": msg.location,
            "timestamp": time.time()
        }))
        
        page.on("pageerror", lambda err: console_logs.append({
            "type": "pageerror",
            "text": str(err),
            "timestamp": time.time()
        }))
        
        # Capture network (filter video-related)
        def on_response(response):
            url_str = response.url
            if any(ext in url_str.lower() for ext in [".mp4", ".m3u8", ".mpd", ".webm", "get_file", "mime_type=video", "video/"]):
                network_logs.append({
                    "url": url_str,
                    "status": response.status,
                    "headers": dict(response.headers),
                    "timestamp": time.time()
                })
        
        page.on("response", on_response)
        
        # Expose function for page to send results back (replaces webkit.messageHandlers)
        page.expose_function("sendExtractionResult", handle_message)
        
        # Early pass của Media/extraction.js (hook fetch/XHR) chạy ở document start,
        # đúng như WKUserScript trong app.
        page.add_init_script(early_script)
        
        # Navigate to URL (use "commit" like GameHub for faster response)
        print(f"   Loading page...")
        try:
            page.goto(url, wait_until="commit", timeout=30000)
        except Exception as e:
            print(f"   ⚠️ Navigation error: {e}")
        
        # For camstreams.tv main page, redirect to embed page before player loads
        if "camstreams.tv" in url and "/videos/" in url and "/embed/" not in url:
            # Extract video ID from URL
            import re
            video_match = re.search(r'/videos/(\d+)', url)
            if video_match:
                video_id = video_match.group(1)
                embed_url = f"https://camstreams.tv/embed/{video_id}"
                print(f"   Redirecting to embed page: {embed_url}")
                try:
                    page.goto(embed_url, wait_until="commit", timeout=30000)
                except Exception as e:
                    print(f"   ⚠️ Redirect error: {e}")
        
        # Như app: lượt chính chạy lúc documentEnd (DOMContentLoaded), không chờ trang tải hết
        # quảng cáo. Script tự theo dõi thêm 10s sau đó.
        try:
            page.wait_for_load_state("domcontentloaded", timeout=15000)
        except:
            pass
        
        print(f"   Injecting extraction script...")
        page.evaluate(script)
        
        # Wait for extraction result or timeout
        start_time = time.time()
        while not extraction_done and (time.time() - start_time) < wait_time:
            time.sleep(0.2)  # Check more frequently
        
        if extraction_done:
            print(f"   ✅ Extraction completed")
        else:
            print(f"   ⏱️ Extraction timeout after {wait_time}s")
        
        # Final screenshot (bỏ qua nếu trang treo font — không chặn kết quả trích xuất)
        screenshot_path = output_dir / "screenshot.png"
        try:
            page.screenshot(path=str(screenshot_path), full_page=False, timeout=5000)
        except Exception as e:
            print(f"   ⚠️ Screenshot skipped: {e}")
        
        # Save HTML
        html_path = output_dir / "page.html"
        html_path.write_text(page.content())
        
        # Save console logs
        console_path = output_dir / "console.log"
        console_path.write_text("\n".join([
            f"[{log['type'].upper()}] {log['text']}" + 
            (f" at {log['location']['url']}:{log['location']['lineNumber']}" if log.get('location') else "")
            for log in console_logs
        ]))
        
        # Save network logs
        network_path = output_dir / "network.log"
        network_path.write_text(json.dumps(network_logs, indent=2, ensure_ascii=False))
        
        # Save extraction result
        result_path = output_dir / "extraction.json"
        if extraction_result:
            result_path.write_text(json.dumps(extraction_result, indent=2, ensure_ascii=False))
            print(f"   📝 Result: {json.dumps(extraction_result, ensure_ascii=False)}")
        else:
            result_path.write_text(json.dumps({"error": "No extraction result received"}, indent=2))
            print(f"   ❌ No extraction result")
        
        browser.close()
    
    return extraction_result


def main():
    parser = argparse.ArgumentParser(description="VideoDownloader Harness - Test extraction on Linux")
    parser.add_argument("url", nargs="?", help="URL to test")
    parser.add_argument("--list", "-l", help="File with URLs (one per line)")
    parser.add_argument("--wait", "-w", type=int, default=30, help="Wait time for extraction (seconds)")
    parser.add_argument("--output", "-o", default=None, help="Output directory (default: .state/videodownloader-harness/<timestamp>)")
    args = parser.parse_args()
    
    # Build harness first
    print("🔨 Building harness...")
    if not build_harness():
        sys.exit(1)
    print("   ✅ Harness built")
    
    # Prepare output directory
    timestamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    if args.output:
        base_output = Path(args.output)
    else:
        base_output = Path(__file__).parent.parent.parent.parent / ".state" / "videodownloader-harness" / timestamp
    base_output.mkdir(parents=True, exist_ok=True)
    
    urls = []
    if args.url:
        urls.append(args.url)
    elif args.list:
        urls = [line.strip() for line in Path(args.list).read_text().splitlines() if line.strip() and not line.startswith("#")]
    else:
        parser.print_help()
        sys.exit(1)
    
    print(f"📁 Output: {base_output}")
    print(f"🔗 URLs: {len(urls)}")
    
    results = []
    for i, url in enumerate(urls, 1):
        print(f"\n[{i}/{len(urls)}] ", end="")
        domain = urlparse(url).netloc.replace("www.", "").replace(".", "_")
        output_dir = base_output / f"{i:02d}_{domain}"
        
        try:
            result = run_extraction(url, output_dir, args.wait)
            results.append({"url": url, "result": result, "dir": str(output_dir)})
        except Exception as e:
            print(f"   💥 Error: {e}")
            results.append({"url": url, "error": str(e), "dir": str(output_dir)})
    
    # Summary
    summary_path = base_output / "summary.json"
    summary_path.write_text(json.dumps(results, indent=2, ensure_ascii=False))
    
    print(f"\n📊 Summary: {base_output / 'summary.json'}")
    for r in results:
        if "error" in r:
            print(f"   ❌ {r['url']}: {r['error']}")
        elif r["result"]:
            status = "✅" if r["result"].get("videoURL") else "⚠️"
            print(f"   {status} {r['url']}: {r['result'].get('videoURL', r['result'].get('error', 'unknown'))[:80]}")
        else:
            print(f"   ⚠️ {r['url']}: no result")


if __name__ == "__main__":
    main()
