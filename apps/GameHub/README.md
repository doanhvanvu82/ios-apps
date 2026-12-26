# GameHub — Trình chơi game đa engine trên iOS

App iOS chơi game trực tiếp trên thiết bị, **không cần port từng game** — và với
Godot / KiriKiri2 / Flash, **không cần build lại game trên máy tính**. Chỉ chơi game
chơi được trực tiếp; app không còn pipeline build lại game.

## Kiến trúc

```
iPhone (Files app)
  └─ On My iPhone/GameHub/
       ├─ Imports/    ← copy game (.zip hoặc thư mục) vào đây
       └─ Games/      ← app tự giải nén & dời game vào đây
```

App quét `Games/`, **tự nhận diện engine**, rồi chạy game qua `WKWebView` + **HTTP server nội bộ** (`127.0.0.1`) — cách duy nhất để game HTML5 hoạt động đúng vì WKWebView chặn `file://` cross-origin.

### Chơi game Windows GỐC không cần build (runtime đi kèm app)

App **bundle sẵn runtime web** cho 3 engine (98 MB trong IPA). Khi gặp game gốc
Windows, server phục vụ **file game gốc** kèm runtime tương ứng:

| Engine gốc | Runtime trong app | Cách nạp game |
|---|---|---|
| Godot 3.x/4.x (`.pck` có magic `GDPC`) | `godot.js` + `index.wasm` | `mainPack` → đọc `.pck` gốc (Godot 3: stream pck thẳng vào 1 buffer rồi giao cho MEMFS không chép — `ownToFS` trong `godot3/godot.js`; bản gốc giữ 2 bản pck trong RAM → iOS giết tiến trình. VRAM: `godot3/gamehub_texture.js` thu nhỏ texture RGBA ≥128² lúc đưa lên GPU (2/3 — vẫn nét vì canvas iPhone chỉ hiện ~0.64×; texture cạnh luỹ thừa 2 dùng 0.5 để giữ mipmap) + `override.cfg` ép renderer GLES2/WebGL 1 (GLES3/WebGL 2 của Godot 3 mất WebGL context trên WebKit iOS → màn đen) và tắt shadow atlas 4096² — Buchicome từ 1,6 GB xuống ~680 MB. Godot 4: pck đọc lazy theo chunk 1 MB — `mountLazyFile` trong `godot4/godot.js`, XHR đồng bộ lấy đoạn Range dạng base64 qua `?gh_b64=1` của `LocalWebServer` (nhị phân qua text hỏng khi đoạn bắt đầu bằng byte giống BOM); texture 0.5× qua cùng `gamehub_texture.js` (symlink)) |
| KiriKiri2 (`.xp3`) | kirikiroid2-web | WebDAV `PROPFIND` quét thư mục game + đọc file lazy qua HTTP Range — **không cần nén zip**. Runtime không có `json.dll` → `KiriKiriPatch.swift` thêm `patch.xp3` ảo chứa `PluginLoader.tjs` = `kiriki/json_polyfill.tjs` + chạy bản gốc (game KAG có `plugin/json.dll`) |
| Flash (`.swf`) | Ruffle | nhúng `.swf` gốc |

`EngineRuntime.swift` sinh `index.html` động (điền config đúng tên `.pck`, kích
thước file…), server trả nó thay cho `index.html` thật; các file runtime được
tra cứu fallback vào `Bundle/Runtime/<engine>/` khi không có trong thư mục game.

### Engine được nhận diện

| Engine | Nhận diện bằng | Trạng thái |
|---|---|---|
| RPG Maker MV/MZ | `index.html` + `js/rpg_core.js` / `js/rmmz_core.js` | ✅ Chơi được |
| TyranoBuilder (NW.js) | `index.html` + `tyrano/` — kể cả khi nằm trong `app.asar` hoặc zip gắn cuối `.exe` | ✅ Chơi được |
| Ren'Py (web build) | `index.html` + `renpy.js` / `renpy/*renpy.js` | ✅ Chơi được |
| HTML5 generic | `index.html` + `js/`, `assets/`, `data/` | ✅ Chơi được |
| Godot 3.x/4.x (bản gốc Windows) | file `.pck` có magic `GDPC`, hoặc pck nhúng cuối `.exe` (12 byte cuối = size + `GDPC`) | ✅ Chơi được: 3.x → `godot3`, 4.0–4.2 → `godot4`, 4.3+ → `godot45` (template spine-godot 4.2 / Godot 4.5.1, có module Spine) |
| KiriKiri2 (bản gốc Windows) | file `.xp3` | ✅ Chơi được — WebDAV trong app (cần iOS 18.4+ vì JSPI) |
| Flash (bản gốc) | file `.swf` | ✅ Chơi được — Ruffle trong app |
| Ren'Py 8.3.x (bản gốc PC) | `renpy/` + `game/` + `<Tên>.py`, `renpy/vc_version.py` = 8.3.* | ✅ Chơi được: runtime web Ren'Py 8.3.7 trong app (`RenPyNative.swift`) |
| Ren'Py desktop khác 8.3 | như trên, phiên bản khác | ❌ Cần runtime web cùng phiên bản |
| Unity (Windows, mọi loại) | `globalgamemanagers` / `UnityPlayer.dll` / `GameAssembly.dll` | ❌ Không có runtime Unity nào trên iOS chạy được |
| GameMaker / Unreal / Pixel Game Maker MV / ExHIBIT | `data.win` / `.utoc`·`.pak`+`Engine/` / `libcocos2d.dll`+`Resources/data/project.json` / `rld/` | ❌ Không có runtime chạy được bản Windows |

**Ghi chú:**
- **Save game web**: mỗi game có port server cố định (băm từ tên thư mục), nên localStorage/IndexedDB không bị mất giữa các lần mở. Bản trước dùng port ngẫu nhiên nên save web không giữ được qua lần mở sau.
- **RPG Maker bản NW.js sửa `main.js`** (gọi `require`, nạp plugin bằng `nw.Window.get().evalNWBin('….bin')`): tệp `.bin` là bytecode V8 do nwjc biên dịch, iOS không chạy được. Shim nạp tệp `.js` cùng tên thay thế. Nếu thư mục game không có tệp đó, server trả bản đi kèm app trong `Resources/Runtime/rpgmv/` (hiện có `js/plugins/ChimakiSpine.js` 5.1.0, Spine 4.1, lấy từ Taiwan Love Story). Muốn bổ sung tệp bù cho game khác thì đặt vào đó theo đúng đường dẫn trong game.
- **RPG Maker bản Electron** (`package.json` có khai báo electron, plugin gọi thẳng `require('fs')`/`require('electron')`): app chèn shim Node (`ElectronShim.swift`). `fs` đọc file game qua HTTP/PROPFIND, còn ghi (save) thì vào localStorage.
- **TyranoBuilder** bản Windows để `;configSave=file` thì app tự phục vụ `Config.tjs` đã đổi sang `webstorage` (`TyranoPatch.swift`). App không giả lập Node cho Tyrano: Tyrano 5 thấy có `process`/`require` là chuyển sang đường lưu file của Electron.
- **Thanh tải khi vào game** (`LoadProgress.swift`): hiện số tệp, dung lượng và tệp vừa nạp từ server của app, cùng số lỗi JS mới (chạm vào để xem log). Thanh tự ẩn khi màn hình game đã sáng và hết tải, hoặc sau 20s không có dữ liệu mới.
- **Log riêng mỗi game**: khi đang chơi, mọi dòng log được ghi kèm vào `Documents/GameHub/logs/games/<tên thư mục game>.log` (giữ 3000 dòng cuối, mỗi lần mở game có dòng `▶︎ Mở game`). Màn log có lựa chọn "Game này / Toàn app"; xem lại sau khi thoát qua nút "Xem log của game" trong sheet thông tin.
- Video: game xin `X.mp4` mà chỉ có `X.webm` (hoặc ngược lại) thì server trả file còn lại.
- Test RPG Maker trên máy: `GH_NO_RUNTIME=1 tools/gamehub_sim_server.py <game-dir> [port]`.
- **Test mọi engine trên máy bằng mã thật của app + WebKit**: `tools/gamehub-harness/run.py [game-dir…]`
  (ảnh chụp, lỗi JS, RAM từng game → `.state/harness/…/report.md`; xem `tools/gamehub-harness/README.md`).

### Ren'Py bản PC (không build lại)

Runtime web Ren'Py (`Resources/Runtime/renpy`, lấy từ `renpy-8.3.7-web.zip`) chỉ chứa CPython 3.11 + stdlib; bản build web chuẩn giải nén cả `game.zip` vào RAM. `RenPyNative.swift` làm khác:
- `game.zip` dựng trong RAM lúc mở game: `main.py` (= `<Tên>.py`), `renpy/` của chính game (bỏ `.pyc` 3.9, web biên dịch lại từ `.py`), script và tệp ≤ 64 KB trong `game/`.
- Tệp lớn liệt kê ở `gh_lazy.json`; `gamehub_lazyfs.js` gắn vào FS, đọc theo Range (`?gh_b64=1`) khi Python mở, bộ đệm LRU chung 48 MB.
- Video khai báo `video -` trong `game/renpyweb_remote_files.txt`: Ren'Py web chỉ phát video qua URL, video đọc từ FS làm `video_stop` ném lỗi và treo game.
- Test trên máy: `tools/renpy_test_server.py <game-dir> Sources/GameHub/Resources/Runtime/renpy [port]`.

### Không hỗ trợ được và vì sao

| Loại | Ví dụ | Lý do |
|---|---|---|
| Unity IL2CPP | Hitonatsu, Lifeguard Holic, Secret Atelier, Ride Me Taxi Driver | `GameAssembly.dll` là mã máy x86-64 Windows |
| Unity Mono | NTR Kazoku, Mad Island, The Censor | Không có runtime Unity chạy bản build Windows |
| GameMaker `data.win` | BodysmithTales, ApartmentStory | Không có runtime web cho `data.win` |
| Pixel Game Maker MV | 6th Month for You and Me | Logic nằm trong engine C++ của exe |
| Unreal Engine 5, ExHIBIT, engine riêng | nemuikizuna, idgap, Tsumakan2, SPITE, bộ Alibi (`.ta`/`.tad`) | Không có runtime |
| Bản tải thiếu | Molester Game (`.rar.part`), A Story About A Beloved Wife (`app.asar` chỉ có mp3) | Thiếu dữ liệu game |

### Game đóng gói `.asar` (NW.js/Electron)

Game NW.js thường đóng gói toàn bộ trong `app.asar` nặng 700–850 MB. App **đọc thẳng byte range từ archive** (`AsarArchive.swift`) và stream ra WebView — **không cần giải nén ra đĩa**, nên không tốn gấp đôi dung lượng trên iPhone.

## Công cụ (chạy trên Linux)

| Script | Việc |
|---|---|
| `tools/gamehub_sim_server.py <game-dir> [port]` | Mô phỏng server của app (kèm WebDAV PROPFIND) — test game KiriKiri gốc ngay trên máy |
| `tools/detector-cli` | Chạy chính `EngineDetector.swift` của app trên máy (symlink mã nguồn, không lệch với app): `swift build -c release --package-path tools/detector-cli`, rồi `tools/detector-cli/.build/release/detector-cli <thư-mục-game>…` → JSON. `tools/phan_loai.sh` tự build và dùng nó |
| `tools/asar_probe.py <file.asar>` | Khảo sát cấu trúc file `.asar` |
| `tools/phan_loai.sh` | Phân loại game mới vào `~/Documents/Game/{1-ChoiDungTrucTiep,3-ChuaChoiDuoc}` |

## Build file .ipa (Linux, bằng xtool)

```bash
cd ~/Documents/Code/ios/apps/GameHub
./build.sh          # build incremental
./build.sh clean    # xóa cache rồi build lại từ đầu
```

Kết quả: **`xtool/GameHub.ipa`**

Script sẽ tự động:
1. Đưa Swift toolchain đúng vào `PATH` (mặc định `~/swift-dev`).
2. Đồng bộ `clang/include` của Darwin SDK với toolchain (bắt buộc — xem mục "Lưu ý kỹ thuật").
3. Chạy `xtool dev build --ipa`.

Toàn bộ bước trên nằm trong pipeline chung `../../toolkit/build_app.sh` (xem `~/Documents/Code/ios/AGENTS.md`); `build.sh` của GameHub chỉ vẽ icon và ghi `GameHubDevServer` trước khi gọi pipeline.

Cài lên iPhone — **cập nhật qua Ksign, không cần chép IPA**:

`build.sh` cập nhật "source" AltStore **chung cho mọi app** ở `~/Documents/Code/ios/sidestore/` (`source.json` + icon + `GameHub-1.<N>.ipa`)
và bật server LAN (`toolkit/serve_sidestore.sh`, port 8765, chạy nền).

1. Một lần: Ksign → **Sources** → **+** → `http://<IP máy tính>:8765/source.json`
   (`build.sh` in ra đúng URL). iPhone và máy tính phải cùng Wi-Fi.
2. Mỗi lần build: mở source trong Ksign → tải/cài bản mới của GameHub.

`../../toolkit/serve_sidestore.sh stop` để tắt server.

Server này (`toolkit/dev_server.py`) còn nhận log: màn **Log** trong app có nút 🖥 **Gửi về máy tính** → nội dung
vào thẳng clipboard máy tính + lưu `~/Documents/Code/ios/.state/iphone_clipboard.txt`. Địa chỉ máy tính được `build.sh` ghi vào
`Info.plist` (`GameHubDevServer`) mỗi lần build.

> `xtool install` / `xtool dev run` (cài thẳng qua USB) cần `xtool auth login`; đăng nhập bằng
> mật khẩu bị Apple từ chối (`-80046`) nên không dùng.

### Lưu ý kỹ thuật (vì sao build trên Linux phức tạp)

| Vấn đề | Nguyên nhân | Cách xử lý |
|---|---|---|
| `this SDK is not supported by the compiler` | Xcode 27.1 build bằng Swift 6.4, máy chỉ có 6.0.3 | Cài toolchain mới hơn |
| `module '_c_standard_library_obsolete' requires feature 'found_incompatible_headers__check_search_paths'` | clang của toolchain cũ hơn clang của SDK | Đồng bộ `clang/include` trong SDK (script tự làm) |
| `cyclic dependency in module '_Builtin_float'` | Cũng do lệch phiên bản clang | Như trên |
| `ld64.lld: /usr/lib/x86_64-linux-gnu/libz.so: unhandled file type` | Manifest của ZIPFoundation được evaluate trên Linux → khai báo system library `zlib` → SwiftPM thêm `-lz` của Linux vào link line | Vendor ZIPFoundation trong `Vendor/` và bỏ dependency `CZLib` (trên iOS ZIPFoundation dùng framework `Compression` của Apple nên không cần zlib) |

Toolchain cần dùng: **Swift development snapshot** (`~/swift-dev`) — vì bản release mới nhất của swift.org là 6.4.1 (clang 21) nhưng Xcode 27.1 cần clang ≥ 22.

## Màn điều khiển ảo (gamepad trên màn hình)

Game web cần bàn phím (RPG Maker, Godot, Ren'Py…) có **màn điều khiển ảo** bắn
`KeyboardEvent` thật vào trang:

- **Preset theo engine** — tự chọn khi vào game:
  - RPG Maker MV/MZ: D-pad + Z (xác nhận), X (huỷ), Shift (chạy nhanh), C (menu)
  - Visual novel (Ren'Py/KiriKiri): Enter (kể tiếp), Ctrl-giữ (skip), ESC (menu), A (log)
  - Godot/hành động: WASD + Z/X
- **Bật/tắt nhanh khi đang chơi**: nút gamepad nổi ở góc trái, hoặc menu 🎮 trên thanh điều hướng
- **Giữ phím** (dash/skip) — hỗ trợ multi-touch, di chuyển vừa bấm xác nhận
- **Tuỳ chỉnh theo từng game**: menu 🎮 → *Tuỳ chỉnh nút & phím*:
  - Đổi phím cho từng nút (30+ phím: KeyZ, Enter, F1-4, Digit, Shift…)
  - Kéo nút để đổi vị trí (trong overlay bấm đúp → icon 🖐 → kéo), lưu tự động
  - Chỉnh độ mờ, reset về preset
- Bố cục lưu riêng từng game trong `Documents/GameHub/Controls/<game>.json`

## Sử dụng

1. Cài app lên iPhone.
2. Lần đầu: bấm **Chọn thư mục** → chọn thư mục chứa game trong Files (có thể chứa thư mục con phân loại). App nhớ thư mục này và quét ngay.
3. Thêm game mới vào thư mục đó → **kéo xuống** ở màn thư viện (hoặc nút 📁 → *Quét lại thư viện*).
4. Bấm thẻ game để chơi. Game chưa hỗ trợ (ảnh xám + ổ khoá) → bấm để xem lý do.
5. **Giữ lâu** thẻ game → menu: Chơi / Thông tin / Xoá ảnh bìa đã chụp / Xoá game (có hỏi xác nhận).

### Giao diện

| Màn | Có gì |
|---|---|
| Thư viện (`LibraryView.swift`) | Tìm kiếm theo tên/engine, lọc *Tất cả / Chơi được / Chưa hỗ trợ*, sắp xếp *Gần đây / Tên*, hàng **Chơi tiếp** (6 game gần nhất), lưới ảnh bìa |
| Ảnh bìa (`CoverStore.swift`) | Ưu tiên: ảnh chụp màn hình lúc thoát game → `cover.jpg`/`cover.png` bạn tự đặt trong thư mục game → ảnh sinh tự động (màu engine + chữ cái đầu). Ảnh chụp quá tối bị bỏ |
| Màn chơi (`ContentView.swift` → `GamePlayView`) | Màn khởi động (ảnh bìa mờ) tới khi trang load xong; nút ở mép màn hình (trên trái: trở về, dưới nó là bật/tắt chuột ảo — touchpad: kéo di chuyển con trỏ, chạm click, giữ click phải, chạm 2 lần + giữ để kéo; loại trừ với điều khiển ảo; trên phải: menu ⋯, dưới nó là bật/tắt điều khiển; khi xoay ngang nằm giữa dải viền tai thỏ nên không che game); thoát game có hỏi xác nhận |
| Log (`DebugLogView.swift`) | Lọc Lỗi/Cảnh báo, tìm kiếm, chia sẻ; dòng lặp liên tiếp được gộp `×N` |

Hệ màu/animation dùng chung ở `Theme.swift` (màu theo engine, `PressableButtonStyle` co + rung khi bấm).

> **Lưu ý quan trọng:** PC game (.exe) trong thư mục của bạn là bản Windows — app chỉ chơi được **bản web build** (nhiều game Ren'Py/RPG Maker có bản web trên itch.io, hoặc tự export bằng engine nếu bạn sở hữu dự án). Game Unity/GameMaker/Unreal không chơi được.

## Cấu trúc thư viện game

Thư mục `~/Documents/Game` được chia làm 2 nhóm (tự động bằng
`tools/organize_games.py`):

| Thư mục | Nội dung |
|---|---|
| `1-ChoiDungTrucTiep/` | Game chơi được trực tiếp (RPG Maker, TyranoBuilder, Godot/KiriKiri/Flash/Ren'Py 8.3 bản gốc, HTML5) |
| `3-ChuaChoiDuoc/` | Game chưa chơi được (Unity, GameMaker, BGI…) |

Game "cần build lại" không còn nhóm riêng — app chỉ chơi game chơi được trực tiếp.

### Thêm game mới

1. Copy thư mục game vào `~/Documents/Game/` (gốc — **đừng** đặt vào trong thư
   mục nhóm, để tool tự quyết định).
2. Chạy lệnh phân loại:

```bash
# xem trước (an toàn)
./tools/phan_loai.sh            # hoặc: phanloai

# thực thi di chuyển
./tools/phan_loai.sh --apply    # hoặc: phanloai-apply
```

Tool tự nhận diện engine, chọn nhóm, và **di chuyển** game vào đúng chỗ.
Nếu bạn nâng cấp detector và kết luận của game cũ thay đổi, chạy lại lệnh
`--apply` cũng sẽ chuyển game sang nhóm mới (idempotent, không bao giờ xoá game).


> App iOS lấy game từ `Documents/GameHub/Games` (trong container của app),
> **không** dùng `~/Documents/Game` — nên việc sắp xếp này không ảnh hưởng app.
