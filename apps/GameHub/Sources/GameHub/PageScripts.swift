import Foundation

/// User script chèn vào trang game lúc `atDocumentStart`, theo đúng thứ tự.
///
/// Chỉ dùng Foundation: `GameWebView` gắn chúng vào `WKUserContentController`,
/// bộ test trên máy (`tools/gamehub-harness`) chèn cùng các script này vào WebKit
/// của Playwright.
enum PageScripts {
    struct Script {
        let source: String
        let mainFrameOnly: Bool
    }

    static func all(engine: EngineKind, tyranoClickdetect: Bool = false) -> [Script] {
        var scripts: [Script] = []
        // Chạm không ăn (nút/overlay của game không phản hồi) → log phần tử nhận chạm và
        // xem `click` có tới nơi không. Chỉ 40 lần chạm đầu để log không phình.
        scripts.append(Script(source: tapLog, mainFrameOnly: true))
        // iPhone vẫn mở trình phát toàn màn hình cho <video> thiếu `playsinline`
        // (vd plugin YSP_VideoPlayer của RPG Maker) → game mất cảnh, đơ.
        scripts.append(Script(source: inlineVideo, mainFrameOnly: false))
        // Bắt console + lỗi JS của game -> AppLog (xem qua màn Debug).
        // Error object: JSON.stringify ra "{}" → lấy message + stack. Lỗi trong
        // promise (fetch/đọc file hỏng) không qua onerror → unhandledrejection.
        scripts.append(Script(source: consoleBridge, mainFrameOnly: true))
        // Bảng chỉnh thông số: phải chạy trước engine để bắt được WebAssembly.Memory.
        if let cheatURL = Bundle.module.resourceURL?.appendingPathComponent("Cheat/cheat.js"),
           let cheatSource = try? String(contentsOf: cheatURL, encoding: .utf8) {
            scripts.append(Script(source: cheatSource, mainFrameOnly: true))
        } else {
            AppLog.warn("Không đọc được Cheat/cheat.js — bảng chỉnh thông số không dùng được")
        }
        // Ép viewport chuẩn cho mọi game. Game web desktop (RPG Maker MZ…) hay chỉ
        // có `user-scalable=no` → WebKit dàn trang theo bề rộng ảo 980 px rồi thu
        // nhỏ; trang tải lúc còn dọc rồi mới xoay ngang nên engine tính khung game
        // theo kích thước sai → tràn màn. viewport-fit=cover: dùng cả vùng tai thỏ
        // (màn ngang ~2.17:1 rộng hơn game 16:9/4:3 nên tai thỏ rơi vào dải đen).
        scripts.append(Script(source: viewport(fitStage: engine == .genericWeb), mainFrameOnly: true))
        // Chỉ giảm khi canvas vẽ CAO hơn độ phân giải màn hình (vd web scale
        // thu nhỏ trang → viewport CSS rộng hơn màn); không bao giờ hạ thấp
        // hơn độ phân giải vật lý của màn hình (sẽ mờ).
        scripts.append(Script(source: pixelRatioCap, mainFrameOnly: true))
        // Đếm phím ảo thực sự tới trang (listener capture ở window chạy trước
        // mọi listener của game) — "Kiểm tra game" dùng số này thay cho
        // document.hasFocus(): bấm nút native của app luôn làm trang mất focus,
        // còn phím ảo bắn bằng dispatchEvent thì không cần focus.
        scripts.append(Script(source: virtualKeyCounter, mainFrameOnly: true))
        scripts.append(Script(source: virtualMouse, mainFrameOnly: true))
        // WKWebView trả document.hasFocus() = false (cửa sổ native của app đang giữ focus)
        // → RPG Maker MV/MZ (SceneManager.isGameActive) tưởng game ở nền, không update
        // scene → kẹt màn đen ở Scene_Splash/Scene_Title. Chỉ vá cho RPG Maker để
        // không đổi hành vi auto-pause của engine khác.
        if engine == .rpgMakerMV {
            scripts.append(Script(source: focusShim, mainFrameOnly: true))
        }
        // Shim localStorage/sessionStorage dự phòng (chạy TRƯỚC mọi script game).
        //
        // iOS có thể ném SecurityError khi truy cập localStorage với origin
        // http://127.0.0.1 (không được coi là trustworthy). Code engine cũ
        // (Tyrano kag.js, RPG Maker) bắt lỗi này rồi trả chuỗi "null" thay vì
        // null → eval → biến save `sf` = null → crash
        // "null is not an object (evaluating 'that.variable.sf...')".
        //
        // Shim: nếu storage thật dùng được thì giữ nguyên; nếu bị chặn thì
        // thay bằng bản in-memory — game chạy được (không crash), save giữ
        // trong phiên (mất khi thoát app, nhưng hơn là không chơi được).
        scripts.append(Script(source: storageShim, mainFrameOnly: true))
        // TyranoBuilder: không giả lập Node. Có `process` + `require` là Tyrano 5
        // tưởng đang chạy NW.js và đi đường lưu file (cần electron.remote).
        // Chế độ configSave=file được đổi sang webstorage ở TyranoPatch.
        if engine == .rpgMakerMV {
            scripts.append(Script(source: ElectronShim.source, mainFrameOnly: true))
        }
        // TyranoBuilder trên mobile chờ 1 cú chạm để mở khoá AudioContext
        // (tmp.ready_audio) rồi mới chạy tiếp script → đứng ở @playse, màn đen.
        if engine == .tyranoBuilder {
            scripts.append(Script(source: tyranoAutoUnlock, mainFrameOnly: true))
            // Howler trên iPhone (getBrowser()=="safari") luôn thay .ogg → .m4a,
            // nhưng game build từ PC thường chỉ có .ogg (m4a không tồn tại) →
            // audio error code 4, game kẹt ở title. Ép getBrowser trả "chrome"
            // để Howler giữ nguyên .ogg (iPhone WebKit phát được ogg/Vorbis).
            scripts.append(Script(source: tyranoOggFix, mainFrameOnly: true))
            // Game Tyrano có thể tự viết clickdetect() (functions.ks) đọc
            // e.offsetX/e.offsetY để định vùng bấm (Home/Next/Prv). WebKit
            // sinh click tổng hợp toạ (0,0) sau chạm → (0,0) rơi vào mọi
            // vùng góc-trên-trái → nhảy về title. Vá cho TẤT CẢ game
            // TyranoBuilder (không chỉ game nào có clickdetect): ghi toạ
            // touch thật rồi ép offset của click tổng hợp (0,0) thành toạ
            // chạm tương đối phần tử nhận click. Click có toạ thật không
            // bị đụng, không chặn sự kiện.
            scripts.append(Script(source: tyranoClickOffsetFix, mainFrameOnly: true))
            // Riêng game có clickdetect (dưới dạng functions.ks nhúng trong
            // exe/asar của Underground Idol) thì phải ép cho MỖI click thật
            // nhận được toạ đúng — vì WebKit không sinh click tin cậy sau
            // touch (preventDefault trong key_mouse) nên clickdetect chỉ nhận
            // click tổng hợp. Ép offset = toạ layer (tương đối
            // .layer_event_click) để Home/Ng-Phải/Ng-Trái đúng hướng dẫn.
            // Flag do GameLaunch đọc từ root (source functions.ks) rồi truyền vào.
            if tyranoClickdetect {
                scripts.append(Script(source: tyranoRealClickFix, mainFrameOnly: true))
            }
        }
        return scripts
    }

    private static let tapLog = """
        (function() {
          var n = 0;
          function desc(el) {
            return el ? el.tagName + (el.id ? '#' + el.id : '') + (el.className && el.className.baseVal === undefined ? '.' + String(el.className).split(' ').join('.') : '') : 'null';
          }
          window.addEventListener('pointerdown', function(e) {
            if (n++ >= 40) return;
            var top = document.elementFromPoint(e.clientX, e.clientY);
            console.log('[tap] ' + e.pointerType + ' ' + Math.round(e.clientX) + ',' + Math.round(e.clientY) +
              ' → ' + desc(top) + ' (target ' + desc(e.target) + ') vp ' + innerWidth + 'x' + innerHeight);
          }, true);
          window.addEventListener('click', function(e) {
            if (n <= 40) console.log('[click] ' + desc(e.target));
          }, true);
        })();
        """

    private static let inlineVideo = """
        (function() {
          var play = HTMLMediaElement.prototype.play;
          HTMLMediaElement.prototype.play = function() {
            if (this instanceof HTMLVideoElement) this.playsInline = true;
            if (this.__ghPriming) { this.__ghPriming = false; this.muted = this.__ghMuted; }
            return play.apply(this, arguments);
          };
          // iPhone không tải trước video chưa phát (dừng ở loadedmetadata) → game chờ
          // `canplay` mãi (vd YSP_VideoPlayer.isReady()). Phát tắt tiếng một nhịp để
          // iOS tải dữ liệu, rồi dừng + tua về 0, trừ khi game đã tự gọi play().
          function prime(el) {
            if (!el.paused || el.readyState >= 3) return;
            el.__ghMuted = el.muted;
            el.__ghPriming = true;
            el.muted = true;
            var done = function() {
              if (el.__ghPriming) { el.pause(); el.currentTime = 0; el.muted = el.__ghMuted; }
              el.__ghPriming = false;
            };
            play.call(el).then(done, done);
          }
          var create = Document.prototype.createElement;
          Document.prototype.createElement = function(tag) {
            var el = create.apply(this, arguments);
            if (el instanceof HTMLVideoElement) {
              el.playsInline = true;
              el.addEventListener('loadedmetadata', function() { prime(el); });
              // Game chờ video sẵn sàng mà không báo lỗi → log để biết kẹt ở bước nào.
              ['loadedmetadata', 'canplay', 'playing', 'stalled', 'waiting', 'ended', 'error'].forEach(function(ev) {
                el.addEventListener(ev, function() {
                  var name = (el.currentSrc || el.src || '').split('/').pop();
                  console.log('[video] ' + ev + ' ' + decodeURIComponent(name) +
                    (el.error ? ' code=' + el.error.code + ' ' + (el.error.message || '') : ''));
                });
              });
            }
            return el;
          };
        })();
        """

    /// Bắt console + lỗi JS của game → handler `jsLog` (app ghi vào AppLog).
    private static let consoleBridge = [
        "(function() {",
        "  var describe = function(a) {",
        "    if (a instanceof Error) return a.name + ': ' + a.message + (a.stack ? '\\n' + a.stack : '');",
        "    try { return typeof a === 'object' ? JSON.stringify(a) : String(a); }",
        "    catch (e) { return String(a); }",
        "  };",
        "  var send = function(level, args) {",
        "    try {",
        "      window.webkit.messageHandlers.jsLog.postMessage({",
        "        level: level,",
        "        text: Array.prototype.map.call(args, describe).join(' ')",
        "      });",
        "    } catch (e) {}",
        "  };",
        "  ['error', 'warn', 'log', 'info', 'debug'].forEach(function(level) {",
        "    var orig = console[level].bind(console);",
        "    console[level] = function() { send(level, arguments); orig.apply(console, arguments); };",
        "  });",
        "  window.onerror = function(msg, src, line, col, err) {",
        "    send('error', ['[onerror] ' + msg + ' @' + src + ':' + line + (err && err.stack ? '\\n' + err.stack : '')]);",
        "  };",
        "  window.addEventListener('unhandledrejection', function(ev) {",
        "    send('error', ['[unhandledrejection]', ev.reason]);",
        "  });",
        "})();",
    ].joined(separator: "\n")

    private static func viewport(fitStage: Bool) -> String {
        """
        (function() {
          var fit = \(fitStage ? "true" : "false");
          var k = 1, baseW = 0;
          // k > 1: viewport ảo rộng k lần cùng tỉ lệ màn → iOS co cả trang lại k lần (vừa màn).
          var content = function() {
            if (k <= 1) return 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover';
            return 'width=' + Math.round(baseW * k) + ', user-scalable=no, viewport-fit=cover';
          };
          var apply = function() {
            var metas = document.querySelectorAll('meta[name="viewport"]');
            if (metas.length === 0) {
              var m = document.createElement('meta');
              m.name = 'viewport';
              (document.head || document.documentElement).appendChild(m);
              metas = [m];
            }
            for (var i = 0; i < metas.length; i++) metas[i].setAttribute('content', content());
          };
          // Game web khung cố định (html/body overflow:hidden) nhưng đặt min-width/min-height lớn hơn
          // màn điện thoại → bị cắt mất phần tràn (vd nút ở đáy). Trang cuộn được thì không đụng.
          var hidden = function(el) {
            var st = getComputedStyle(el);
            return st.overflow === 'hidden' || (st.overflowX === 'hidden' && st.overflowY === 'hidden');
          };
          // Khung game = phần tử cha lớn nhất của phần tử ở giữa màn (không tính panel trượt ngoài màn).
          var stageSize = function() {
            var el = document.elementFromPoint(innerWidth / 2, innerHeight / 2), w = 0, h = 0;
            while (el && el !== document.body && el !== document.documentElement) {
              var r = el.getBoundingClientRect();
              w = Math.max(w, r.width); h = Math.max(h, r.height);
              el = el.parentElement;
            }
            return { w: w, h: h };
          };
          var fitCheck = function(tries) {
            var de = document.documentElement, b = document.body;
            if (!fit || !b || tries > 4 || !(hidden(de) || hidden(b))) return;
            var s = stageSize();
            var need = Math.max(s.w / innerWidth, s.h / innerHeight);
            if (need < 1.03 || need > 3) return;
            if (k === 1) baseW = innerWidth;
            k = Math.min(3, k * need);
            apply();
            setTimeout(function() { fitCheck(tries + 1); }, 400);
          };
          var reset = function() {
            if (k === 1) { setTimeout(function() { fitCheck(0); }, 600); return; }
            k = 1; apply();
            setTimeout(function() { fitCheck(0); }, 600);
          };
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', apply); else apply();
          window.addEventListener('load', function() { setTimeout(function() { fitCheck(0); }, 600); });
          if (window.matchMedia) matchMedia('(orientation: portrait)').addEventListener('change', reset);
          new MutationObserver(function(list) {
            for (var i = 0; i < list.length; i++) {
              for (var j = 0; j < list[i].addedNodes.length; j++) {
                var n = list[i].addedNodes[j];
                if (n.nodeName === 'META' && n.name === 'viewport' && n.getAttribute('content') !== content()) n.setAttribute('content', content());
              }
            }
          }).observe(document.documentElement, { childList: true, subtree: true });
        })();
        """
    }

    /// TyranoBuilder mobile: script dừng ở @playse (tmp.ready_audio=false) chờ
    /// cú chạm đầu để mở khoá AudioContext. Gọi readyAudio() + nextOrder() thay
    /// cú chạm đó để game tự vào menu chính.
    private static let tyranoAutoUnlock = """
        (function() {
          function getKag() {
            var p = window.TYRANO;
            if (!p) return null;
            var cands = [p.kag && p.kag.kag, p.kag, p];
            for (var i = 0; i < cands.length; i++) {
              var c = cands[i];
              if (c && c.tmp && c.ftag && typeof c.ftag.nextOrder === 'function') return c;
            }
            return null;
          }
          function unlock() {
            var k = getKag();
            if (!k) return false;
            if (k.tmp.ready_audio !== false) return true;
            if (!k.stat || !k.stat.is_stop) return false;
            try {
              if (typeof k.readyAudio === 'function') k.readyAudio();
              else if (window.TYRANO && typeof TYRANO.kag.readyAudio === 'function') TYRANO.kag.readyAudio();
              k.tmp.ready_audio = true;
              k.ftag.nextOrder();
              return true;
            } catch (e) { return false; }
          }
          var tries = 0;
          var timer = setInterval(function() {
            if (unlock() || ++tries > 100) clearInterval(timer);
          }, 150);
        })();
        """

    /// Howler (kag.tag_audio.js) trên iPhone trả `getBrowser()="safari"` rồi
    /// tự thay `.ogg` → `.m4a`, nhưng game build từ PC thường chỉ có `.ogg`
    /// (file `.m4a` không tồn tại → audio error code 4, game kẹt ở title).
    /// Ép `$.getBrowser()` trả `"chrome"` để Howler giữ nguyên `.ogg`
    /// (iPhone WebKit phát được ogg/Vorbis).
    private static let tyranoOggFix = """
        (function() {
          var t = 0;
          var timer = setInterval(function() {
            if (window.jQuery && typeof window.jQuery.getBrowser === 'function') {
              var orig = window.jQuery.getBrowser;
              var b = orig();
              if (b === 'safari') window.jQuery.getBrowser = function() { return 'chrome'; };
              clearInterval(timer);
            } else if (++t > 100) { clearInterval(timer); }
          }, 100);
        })();
        """

    private static let tyranoClickOffsetFix = """
        (function() {
          // Game điều khiển theo VỊ TRÍ chạm: clickdetect() trong functions.ks
          // so e.offsetX/e.offsetY với sf.x1/sf.y1 (80×70): góc trên-trái →
          // Home (jump title.ks), nửa phải → NextCut, nửa trái → PrvCut —
          // đúng như màn hướng dẫn trong game.
          // Trên iPhone, touchSwipe (jquery.touchSwipe) tự bắn click tổng hợp
          // KHÔNG toạ độ (clientX/Y = offsetX/Y = 0) sau mỗi cú chạm →
          // clickdetect luôn thấy (0,0) → Home → nhảy về title dù bấm giữa.
          // Sửa: gán lại offset = vị trí cú chạm thật (tương đối phần tử nhận
          // click) để điều khiển đúng Home / trái / phải. Không chặn sự kiện.
          var last = null, lastAt = 0;
          function remember(e) {
            var t = e.changedTouches && e.changedTouches[0];
            if (t) { last = { x: t.clientX, y: t.clientY }; lastAt = Date.now(); }
          }
          window.addEventListener('touchstart', remember, true);
          window.addEventListener('touchmove', remember, true);
          window.addEventListener('touchend', remember, true);
          window.addEventListener('click', function(e) {
            var cx = e.clientX || 0, cy = e.clientY || 0;
            if (cx || cy) return;               // click thật có toạ — giữ nguyên
            if (!last) return;                  // không có cú chạm nào trước đó
            if (Date.now() - lastAt > 600) return;  // không phải click do cú chạm này
            var r = { left: 0, top: 0 };
            var t = e.target;
            if (t && t.getBoundingClientRect) r = t.getBoundingClientRect();
            try {
              Object.defineProperty(e, 'offsetX', { value: last.x - r.left, configurable: true });
              Object.defineProperty(e, 'offsetY', { value: last.y - r.top, configurable: true });
              Object.defineProperty(e, 'clientX', { value: last.x, configurable: true });
              Object.defineProperty(e, 'clientY', { value: last.y, configurable: true });
            } catch (_) {}
          }, true);
        })();
        """

    private static let tyranoRealClickFix = """
        (function() {
          // Game điều khiển bằng vị trí chạm (functions.ks clickdetect) +
          // nút @button (thumbnail chương, sao xếp thứ tự, Play, Home...).
          // Trên iPhone WebKit không phát click tin cậy sau preventDefault
          // touchend; touchSwipe lại phát thêm click tổng hợp toạ (0,0) vào
          // .layer_event_click → nextOrder() (nhảy sai / về title).
          // Cách làm đúng như PC: mỗi cú chạm = ĐÚNG 1 click vào phần tử
          // dưới ngón tay (elementFromPoint):
          //   - trúng nút event-setting-element → phát click lên chính nút đó
          //     (chạy exp f.addchap / f.chpbtn / target jump). Click còn lại
          //     trong cùng cú chạm bị chặn ở capture.
          //   - đang phát video/cut (drama===false) → phát click lên window
          //     với offset đúng so với .layer_event_click cho clickdetect
          //     quyết định Home/Prv/Next.
          //   - đọc thoại (drama===true, không có nút trên màn) → phát click
          //     lên .layer_event_click để nextOrder tiến thoại.
          var touches = {};
          function ptOf(e) {
            var t = (e.changedTouches && e.changedTouches[0]) || null;
            return t ? { x: t.clientX, y: t.clientY } : null;
          }
          function state() {
            var o = { drama: null, tf: null };
            try {
              var tf = window.TYRANO && window.TYRANO.kag && window.TYRANO.kag.variable && window.TYRANO.kag.variable.tf;
              if (tf) { o.tf = tf; o.drama = tf.drama; }
            } catch (_) {}
            return o;
          }
          function makeClick(x, y, el, isButton) {
            var ev = new MouseEvent('click', {
              bubbles: true, cancelable: true, view: window,
              clientX: x, clientY: y
            });
            ev.__ghRealClick = true;
            try {
              // Nút @button ở hàng trên cùng (sao chương y≈62–66) nằm trong
              // vùng Home của clickdetect (pageX<80 && pageY<70) vì màn
              // iPhone thấp hơn PC → bấm sao vừa addchap vừa jump title.
              // Đặt offset ngoài vùng Home cho click trên nút.
              var r = (!isButton && el && el.getBoundingClientRect) ? el.getBoundingClientRect() : { left: 0, top: 0 };
              Object.defineProperty(ev, 'offsetX', { value: isButton ? 9999 : x - r.left, configurable: true });
              Object.defineProperty(ev, 'offsetY', { value: isButton ? 9999 : y - r.top, configurable: true });
            } catch (_) {}
            return ev;
          }
          function buttonAt(x, y) {
            var el = document.elementFromPoint(x, y);
            while (el && el !== document.body) {
              if (el.classList && el.classList.contains('event-setting-element')) return el;
              el = el.parentElement;
            }
            return null;
          }
          window.addEventListener('touchstart', function(e) {
            var p = ptOf(e); if (p) touches[Date.now()] = p;
          }, true);
          window.addEventListener('touchend', function(e) {
            var pt = ptOf(e);
            if (!pt) return;
            e.__ghTs = Date.now();
            var st = state();
            setTimeout(function() {
              var btn = buttonAt(pt.x, pt.y);
              if (btn) {
                btn.dispatchEvent(makeClick(pt.x, pt.y, btn, true));
                return;
              }
              if (st.drama === false) {
                var layer = document.querySelector('.layer_event_click') || document.body;
                window.dispatchEvent(makeClick(pt.x, pt.y, layer));
              } else if (st.drama === true) {
                // Chỉ tiến thoại khi không có nút @button; màn có nút
                // (title/chapter/menu) tuyệt đối không phát lên layer.
                var hasB = !!document.querySelector('.event-setting-element');
                if (!hasB) {
                  var l2 = document.querySelector('.layer_event_click');
                  if (l2 && getComputedStyle(l2).display !== 'none') l2.dispatchEvent(makeClick(pt.x, pt.y, l2));
                }
              }
            }, 0);
          }, true);
          // Capture guard: chặn mọi click không phải của script này nếu:
          //   - drama===false (chế độ cut — chỉ clickdetect được quyết định);
          //   - màn có nút @button: chặn click rơi vào layer/click thứ 2 trở
          //     lên trong 500ms (touchSwipe phát thêm sau cú chạm của script).
          window.addEventListener('click', function(e) {
            if (e.__ghRealClick) return;
            var st = state();
            if (st.drama === false) { e.stopImmediatePropagation(); return; }
            var t = e.target;
            var cls = t && t.className ? String(t.className) : '';
            if (cls.indexOf('event-setting-element') !== -1) {
              // Chỉ cho click do script phát (xem touchend) tới nút. Click
              // tổng hợp/thật khác (touchSwipe/WebKit) có thể gọi handler
              // 2 lần cho 1 cú chạm → nút sao toggle 2 lần (huỷ tác dụng).
              e.stopImmediatePropagation();
              return;
            }
            var hasButtons = !!document.querySelector('.event-setting-element');
            if (hasButtons && (cls.indexOf('layer_event_click') !== -1 || cls.indexOf('layer_free') !== -1)) {
              e.stopImmediatePropagation();
            }
          }, true);
        })();
        """

    private static let focusShim = """
        (function() {
          document.hasFocus = function() { return true; };
        })();
        """

    /// Hạ devicePixelRatio (chỉ đọc) khi canvas vẽ vượt quá độ phân giải vật
    /// lý của màn hình: `viewport CSS × DPR ≤ màn CSS × DPR`. Trường hợp bình
    /// thường (viewport = device-width) thì DPR giữ nguyên = màn hình thật.
    private static let pixelRatioCap = """
        (function() {
          var real = window.devicePixelRatio || 1;
          function cap() {
            var sw = Math.max(screen.width || 0, screen.height || 0);
            var vw = Math.max(window.innerWidth || 0, window.innerHeight || 0);
            if (!sw || !vw) return real;
            var r = real * sw / vw;
            return r < real ? r : real;
          }
          try {
            Object.defineProperty(window, 'devicePixelRatio', {
              configurable: true,
              get: cap
            });
          } catch (e) {}
        })();
        """

    private static let virtualKeyCounter = """
        (function() {
          window.__ghKeys = { count: 0, last: '', at: 0 };
          window.addEventListener('keydown', function(e) {
            if (!e.__gh || e.__ghCounted) return;
            e.__ghCounted = true;
            __ghKeys.count++; __ghKeys.last = e.code; __ghKeys.at = Date.now();
          }, true);
        })();
        """

    /// `window.__ghMouse(kind, x, y)`: bắn sự kiện vào phần tử dưới con trỏ
    /// theo đúng thứ tự trình duyệt làm với chuột thật (pointer* → mouse* →
    /// click), kèm over/out khi đổi phần tử để nút hover của game sáng lên.
    /// Toạ độ là CSS px = point vì viewport bị ép `initial-scale=1`.
    static let virtualMouse = #"""
    (function() {
      var hover = null, held = 0;
      function fire(el, Ctor, type, x, y, button, buttons) {
        var init = { bubbles: true, cancelable: true, composed: true, view: window,
                     clientX: x, clientY: y, screenX: x, screenY: y,
                     button: button, buttons: buttons,
                     pointerId: 1, pointerType: 'mouse', isPrimary: true,
                     width: 1, height: 1, pressure: buttons ? 0.5 : 0 };
        var ev;
        try { ev = new Ctor(type, init); } catch (e) { ev = new MouseEvent(type, init); }
        ev.__gh = true;
        el.dispatchEvent(ev);
      }
      var P = window.PointerEvent || MouseEvent;
      // Phần tử trong shadow DOM (Ruffle: canvas nằm trong <ruffle-embed>) chỉ nhận sự kiện gửi thẳng
      // vào nó; gửi vào thẻ ngoài thì listener của canvas không bao giờ chạy.
      function deepElementFromPoint(x, y) {
        var el = document.elementFromPoint(x, y) || document.body;
        while (el && el.shadowRoot) {
          var inner = el.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === el) break;
          el = inner;
        }
        return el;
      }
      window.__ghMouse = function(kind, x, y) {
        var el = deepElementFromPoint(x, y);
        if (el !== hover) {
          if (hover && hover.isConnected) {
            fire(hover, P, 'pointerout', x, y, 0, held);
            fire(hover, MouseEvent, 'mouseout', x, y, 0, held);
            fire(hover, MouseEvent, 'mouseleave', x, y, 0, held);
          }
          fire(el, P, 'pointerover', x, y, 0, held);
          fire(el, MouseEvent, 'mouseover', x, y, 0, held);
          fire(el, MouseEvent, 'mouseenter', x, y, 0, held);
          hover = el;
        }
        function press(button) {
          held = button === 2 ? 2 : 1;
          fire(el, P, 'pointerdown', x, y, button, held);
          fire(el, MouseEvent, 'mousedown', x, y, button, held);
        }
        function release(button) {
          held = 0;
          fire(el, P, 'pointerup', x, y, button, 0);
          fire(el, MouseEvent, 'mouseup', x, y, button, 0);
        }
        switch (kind) {
          case 'move':
            fire(el, P, 'pointermove', x, y, 0, held);
            fire(el, MouseEvent, 'mousemove', x, y, 0, held);
            break;
          case 'down': press(0); break;
          case 'up': release(0); break;
          case 'click': press(0); release(0); fire(el, MouseEvent, 'click', x, y, 0, 0); break;
          case 'rightClick':
            press(2); release(2);
            fire(el, MouseEvent, 'auxclick', x, y, 2, 0);
            fire(el, MouseEvent, 'contextmenu', x, y, 2, 0);
            break;
        }
        return el.tagName;
      };
    })();
    """#

    private static let storageShim = """
        (function() {
          try {
            window.localStorage.getItem('__probe__');
            return;  // storage hoạt động bình thường
          } catch (e) {}
          var mem = {};
          var shim = {
            getItem: function(k) { return Object.prototype.hasOwnProperty.call(mem, k) ? mem[k] : null; },
            setItem: function(k, v) { mem[k] = String(v); },
            removeItem: function(k) { delete mem[k]; },
            clear: function() { mem = {}; },
            key: function(i) { var ks = Object.keys(mem); return i < ks.length ? ks[i] : null; }
          };
          Object.defineProperty(shim, 'length', { get: function() { return Object.keys(mem).length; } });
          try {
            Object.defineProperty(window, 'localStorage', { value: shim, configurable: true });
            Object.defineProperty(window, 'sessionStorage', { value: shim, configurable: true });
            console.warn('localStorage bị chặn — dùng shim in-memory (save không giữ lâu dài)');
          } catch (e2) {}
        })();
        """
}
