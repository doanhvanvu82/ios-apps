# gamehub-harness — test game của GameHub trên máy (Linux)

Chạy **đúng mã của app** (symlink tới `Sources/GameHub`: `EngineDetector`, `GameLaunch`,
`LocalWebServer`, `PageScripts`, các patch/runtime) trên Linux, rồi mở game trong **WebKit của
Playwright** (cùng nhân Safari, bản 27.2) giả lập iPhone ngang, chèn cùng user script như
`GameWebView`. Mỗi game: ảnh chụp 5/15/30/45 giây + sau khi chạm/Enter, console, lỗi JS,
request lỗi, RAM tiến trình web.

```bash
apps/GameHub/tools/gamehub-harness/run.py                       # mọi game trong ~/Documents/Game/{1-ChoiDungTrucTiep,2-DaBuildLai}
apps/GameHub/tools/gamehub-harness/run.py <thư-mục-game> --wait 30
# → .state/harness/<thời-gian>/report.md + <game>/{t005.png…, after-input.png, console.log, server.log, result.json}
```

- `--taps "x,y;k:Enter"`: sau khi chờ, lần lượt chạm toạ độ CSS (852×393) / bấm phím, mỗi bước chụp `tapNN.png`.
- `GAMEHUB_HARNESS_INJECT=<file.js>`: chèn thêm script gỡ lỗi (chạy sau script của app, chỉ khung chính),
  vd bọc `WebGL2RenderingContext.prototype.texImage2D` để log tham số khi `getError()` ≠ 0.

Chỉ chạy server (mở bằng trình duyệt khác): `.build/release/gamehub-harness <thư-mục-game>` in một dòng
JSON có `url` + `scripts`.

## Cài lần đầu

- `pip install playwright` + `python3 -m playwright install webkit`.
- Ubuntu 24.04 thiếu `libavif16`, `libgav1-1`, `libyuv0` (không cần sudo): `apt-get download` 3 gói,
  `dpkg -x` rồi chép `*.so*` vào `~/.cache/ms-playwright/webkit-*/minibrowser-wpe/sys/lib/`
  (`pw_run.sh` bỏ qua `LD_LIBRARY_PATH`).
- `fonts.conf`: WebKit treo 100% CPU ở trang đầu khi fontconfig phải xét vài nghìn font của máy →
  `run.py` chỉ cho WebKit thấy vài bộ font.

## Khác iPhone thật

- Không có giới hạn RAM của iOS (WebKit trên iPhone giết tab ~1,5–2 GB) → xem cột RAM đỉnh
  (RSS, gồm cả bộ đệm WebGL phần mềm nên cao hơn thực tế) và dòng `[mem]` trong `console.log`.
- WebGL chạy bằng phần mềm (Mesa): đúng/sai hình gần như iPhone, tốc độ thì không.
- Phần UI native (phím ảo, chuột ảo, bảng chỉnh thông số) không có — chỉ kiểm tra trang game.
- Init script của Playwright chạy sớm hơn `atDocumentStart` của WKWebView → `run.py` chờ có
  `document.documentElement` rồi mới chạy script của app.
