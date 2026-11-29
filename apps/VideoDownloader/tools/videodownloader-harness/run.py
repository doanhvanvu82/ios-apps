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
    
    # Get extraction script from harness
    harness_data = get_extraction_script(url)
    script = harness_data["script"]
    wait_for = harness_data.get("waitFor", ["videoExtractor"])
    timeout = harness_data.get("timeout", 30000)
    
    print(f"🎯 Testing: {url}")
    print(f"   Extractor: {harness_data['extractor']}")
    print(f"   Script: {len(script)} chars")
    
    output_dir.mkdir(parents=True, exist_ok=True)
    
    console_logs = []
    network_logs = []
    extraction_result = None
    extraction_done = False
    
    def handle_message(data):
        nonlocal extraction_result, extraction_done
        try:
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
        
        # Inject interception script FIRST (at document start)
        intercept_script = """
        (function() {
            console.log('[INTERCEPT] Script loaded at document start');
            var originalFetch = window.fetch;
            window.fetch = function(url, options) {
                var urlStr = typeof url === 'string' ? url : (url && url.url);
                if (urlStr && (urlStr.includes('.mp4') || urlStr.includes('.m3u8') || urlStr.includes('.mpd') || urlStr.includes('get_file') || urlStr.includes('.webm'))) {
                    console.log('[INTERCEPT] fetch intercepted for:', urlStr);
                    var headers = {};
                    if (options && options.headers) {
                        if (options.headers instanceof Headers) {
                            options.headers.forEach(function(value, key) { headers[key] = value; });
                        } else if (Array.isArray(options.headers)) {
                            options.headers.forEach(function(h) { headers[h[0]] = h[1]; });
                        } else { Object.assign(headers, options.headers); }
                    }
                    headers['Referer'] = document.referrer || window.location.href;
                    headers['Origin'] = window.location.origin;
                    headers['Sec-Fetch-Dest'] = 'video';
                    headers['Sec-Fetch-Mode'] = 'no-cors';
                    headers['Sec-Fetch-Site'] = 'same-origin';
                    headers['Sec-Fetch-User'] = '?1';
                    headers['Upgrade-Insecure-Requests'] = '1';
                    headers['Accept'] = 'video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,audio/*;q=0.6,*/*;q=0.5';
                    headers['Accept-Language'] = 'vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7';
                    headers['Accept-Encoding'] = 'identity;q=1, *;q=0';
                    headers['Range'] = 'bytes=0-';
                    
                    if (!window.__videoHeadersCaptured) {
                        window.__videoHeadersCaptured = true;
                        window.__capturedHeaders = headers;
                        window.__capturedVideoUrl = urlStr;
                        console.log('[INTERCEPT] Captured headers:', headers);
                        // Send to host
                        try { window.sendExtractionResult({ capturedHeaders: headers, videoUrl: urlStr }); } catch(e) {}
                    }
                }
                return originalFetch.apply(this, arguments);
            };
            
            var originalXHROpen = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function(method, url) {
                if (url && (url.includes('.mp4') || url.includes('.m3u8') || url.includes('.mpd') || url.includes('get_file') || url.includes('.webm'))) {
                    this._videoUrl = url;
                }
                return originalXHROpen.apply(this, arguments);
            };
            
            var originalXHRSetRequestHeader = XMLHttpRequest.prototype.setRequestHeader;
            XMLHttpRequest.prototype.setRequestHeader = function(header, value) {
                if (this._videoUrl) {
                    if (!this._capturedHeaders) this._capturedHeaders = {};
                    this._capturedHeaders[header] = value;
                }
                return originalXHRSetRequestHeader.apply(this, arguments);
            };
            
            var originalXHRSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.send = function() {
                if (this._videoUrl && this._capturedHeaders) {
                    console.log('[INTERCEPT] XHR send for:', this._videoUrl);
                    var headers = this._capturedHeaders;
                    headers['Referer'] = document.referrer || window.location.href;
                    headers['Origin'] = window.location.origin;
                    headers['Sec-Fetch-Dest'] = 'video';
                    headers['Sec-Fetch-Mode'] = 'no-cors';
                    headers['Sec-Fetch-Site'] = 'same-origin';
                    headers['Sec-Fetch-User'] = '?1';
                    headers['Upgrade-Insecure-Requests'] = '1';
                    headers['Accept'] = headers['Accept'] || 'video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,audio/*;q=0.6,*/*;q=0.5';
                    headers['Accept-Language'] = headers['Accept-Language'] || 'vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7';
                    headers['Accept-Encoding'] = headers['Accept-Encoding'] || 'identity;q=1, *;q=0';
                    headers['Range'] = headers['Range'] || 'bytes=0-';
                    
                    if (!window.__videoHeadersCaptured) {
                        window.__videoHeadersCaptured = true;
                        window.__capturedHeaders = headers;
                        window.__capturedVideoUrl = this._videoUrl;
                        console.log('[INTERCEPT] Captured XHR headers:', headers);
                        try { window.sendExtractionResult({ capturedHeaders: headers, videoUrl: this._videoUrl }); } catch(e) {}
                    }
                }
                return originalXHRSend.apply(this, arguments);
            };
        })();
        """
        
        page.add_init_script(intercept_script)
        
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
        
        # Wait for page to be more fully loaded (like GameHub does)
        try:
            page.wait_for_load_state("networkidle", timeout=15000)
        except:
            pass
        
        # Wait a bit more for dynamic content
        page.wait_for_timeout(5000)
        
        # Now inject extraction script (atDocumentEnd equivalent)
        # Replace webkit.messageHandlers with our exposed function
        script = script.replace(
            "window.webkit.messageHandlers.videoExtractor.postMessage(data);",
            "window.sendExtractionResult(data);"
        )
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
        
        # Final screenshot
        screenshot_path = output_dir / "screenshot.png"
        page.screenshot(path=str(screenshot_path), full_page=True)
        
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
