// Smoke test trên Chrome headless: chặn tab-under (main_world.js, Navigation API) và mở khoá cuộn sau khi ẩn hộp thoại
// bắt tắt chặn quảng cáo (content.js + main_world.js).
//   node tests/page-guard-smoke.mjs
// Trang giả phục vụ qua CDP Fetch (tên miền .test không cần DNS); click/cuộn bằng Input.* nên là thao tác thật (isTrusted).
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";

const EXT = new URL("../WebExtension/", import.meta.url).pathname;
const CHROME = process.env.CHROME || "google-chrome";
const read = (p) => readFileSync(join(EXT, p), "utf8");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const NEWS = `<!doctype html><html><body style="margin:0">
  <button id="tabunder" style="position:absolute;left:10px;top:10px;width:120px;height:40px"
    onclick="window.open('https://news.test/real'); location.href = 'https://ads.adnet.test/landing'">Đọc tiếp</button>
  <a id="adlink" href="https://ads.adnet.test/l" style="position:absolute;left:10px;top:60px;width:120px;height:40px;display:block"
    onclick="window.open('https://news.test/real')">Chương 2</a>
  <button id="opener" style="position:absolute;left:10px;top:110px;width:120px;height:40px"
    onclick="window.open('https://news.test/real')">Mở tab</button>
  <a id="out" href="https://other.test/" style="position:absolute;left:10px;top:160px;width:120px;height:40px;display:block">Trang khác</a>
  <a id="blanklink" href="https://news.test/real" target="_blank" style="position:absolute;left:10px;top:210px;width:120px;height:40px;display:block"
    onclick="setTimeout(() => { location.href = 'https://ads.adnet.test/landing'; }, 50)">Chương 3</a>
  <script>
    document.addEventListener("adsblocker:blocked", (e) => console.log("adsblocker:blocked", e.detail));
  </script>
</body></html>`;

// Hộp thoại chống chặn quảng cáo: khoá cuộn bằng class (overflow:hidden), lớp nền mờ riêng, chặn wheel/touchmove ở document.
const BLOG = `<!doctype html><html><head><style>
  body.modal-open { overflow: hidden; }
  html.modal-open { overflow: hidden; }
</style></head><body class="modal-open" style="margin:0">
  <div style="height:5000px;background:linear-gradient(#fff,#ccc)">Bài viết dài</div>
  <div class="aab-backdrop" style="position:fixed;inset:0;background:rgba(0,0,0,.6);z-index:998"></div>
  <div class="aab-modal" style="position:fixed;inset:0;z-index:999;display:flex;align-items:center;justify-content:center">
    <p style="background:#fff;padding:20px">Vui lòng tắt trình chặn quảng cáo</p></div>
  <script>
    document.documentElement.classList.add("modal-open");
    document.addEventListener("wheel", (e) => e.preventDefault(), { passive: false });
    document.addEventListener("touchmove", (e) => e.preventDefault(), { passive: false });
  </script>
</body></html>`;

// Script chống chặn quảng cáo hiện hộp thoại + lớp nền mờ MUỘN (sau khi phát hiện bị chặn), rồi ghi lại lớp nền ở
// khung hình đầu tiên được vẽ: còn hiện = màn hình nháy tối.
const LATE = `<!doctype html><html><body style="margin:0">
  <div style="height:3000px">Bài viết</div>
  <script>
    setTimeout(() => {
      const backdrop = Object.assign(document.createElement("div"), { className: "aab-backdrop" });
      backdrop.style.cssText = "position:fixed;inset:0;background:rgba(0,0,0,.6);z-index:998";
      const modal = Object.assign(document.createElement("div"), { className: "aab-modal", textContent: "Tắt trình chặn quảng cáo" });
      modal.style.cssText = "position:fixed;inset:0;z-index:999";
      document.body.append(backdrop, modal);
      document.body.style.overflow = "hidden";
      requestAnimationFrame(() => { window.__firstFrame = getComputedStyle(backdrop).display; });
    }, 300);
  </script>
</body></html>`;

// Trang chặn cú chạm ở capture (chạy trước listener của extension) + xoá một lần phần tử lạ được chèn vào: trên
// iPhone gặp trang làm picker không chọn được gì và cũng không bấm được Huỷ.
const HOSTILE = `<!doctype html><html><body style="margin:0">
  <div id="adbox" style="position:absolute;left:20px;top:20px;width:300px;height:250px;background:#fee">Quảng cáo</div>
  <script>
    for (const type of ["click", "pointerup", "mouseup", "touchend"]) {
      window.addEventListener(type, (e) => { e.stopImmediatePropagation(); e.preventDefault(); }, true);
    }
    let removed = false;
    new MutationObserver(() => {
      if (removed) return;
      const host = document.querySelector("[data-adsblocker=picker]");
      if (host) { removed = true; host.remove(); }
    }).observe(document.documentElement, { childList: true, subtree: true });
  </script>
</body></html>`;

// Mô phỏng trang tìm kiếm Google: khối kết quả #gsr (id + đường dẫn cấu trúc) chứa nội dung chính.
const SEARCH = `<!doctype html><html><body style="margin:0"><div id="srp" style="width:100%">
  <div id="gsr"><div id="search"><div id="rcnt"><div id="main">${"Kết quả tìm kiếm Hà Nội ".repeat(400)}</div></div></div></div>
</div></body></html>`;
const SEARCH_RULE = `body > div:nth-of-type(1) > div:nth-of-type(1) > div:nth-of-type(1) > div:nth-of-type(1) > div:nth-of-type(1)`;

// Hai khối đủ điểm tự ẩn (từ khoá quảng cáo + cỡ banner + tài nguyên từ domain quảng cáo) và nội dung thường.
const AUTO = `<!doctype html><html><body style="margin:0">
  <div class="ad-box" data-cfg="https://criteo.com/a" style="width:300px;height:250px">QC 1</div>
  <div class="sponsor-box" data-cfg="https://criteo.com/b" style="width:300px;height:250px">QC 2</div>
  <ins class="adsbygoogle" style="display:block;width:50px;height:50px"></ins>
  <p id="text">${"Nội dung bài viết ".repeat(100)}</p></body></html>`;
// Trang tạm dừng nhúng iframe tên miền khác: iframe cũng phải ngừng ẩn.
const PAUSED = AUTO.replace("</body>", `<iframe src="https://auto.test/f"></iframe></body>`);

// Lớp phủ trong suốt chèn muộn, bắt mọi sự kiện chạm; bên dưới là nút thật và trang dài để cuộn.
const OVERLAY = `<!doctype html><html><head><meta name="viewport" content="width=device-width"></head>
<body style="margin:0;height:5000px">
  <button id="real" style="position:absolute;left:300px;top:200px;width:200px;height:200px" onclick="hits.push('real')">Đọc</button>
  <script>
    window.hits = [];
    // Có sẵn nhưng ẩn, chỉ đổi style lúc hiện: không kích hoạt lượt quét định kỳ (theo childList).
    {
      const a = Object.assign(document.createElement("a"), { id: "cover", href: "https://ads.adnet.test/l" });
      a.style.cssText = "position:fixed;inset:0;z-index:99999;display:none";
      for (const type of ["pointerdown", "touchstart", "mousedown", "pointerup", "touchend", "mouseup", "click"])
        a.addEventListener(type, () => hits.push(type));
      document.body.append(a);
    }
    window.cover = () => { document.getElementById("cover").style.display = "block"; };
  </script>
</body></html>`;

const PAGES = {
  "https://overlay.test/h": OVERLAY,
  "https://auto.test/f": AUTO, "https://paused.test/g": PAUSED,
  "https://news.test/a": NEWS, "https://news.test/real": "<p>Nội dung thật</p>",
  "https://ads.adnet.test/landing": "<p>QUẢNG CÁO</p>", "https://ads.adnet.test/l": "<p>QUẢNG CÁO</p>",
  "https://other.test/": "<p>Trang khác</p>", "https://blog.test/b": BLOG, "https://late.test/c": LATE,
  "https://quiz.test/d": BLOG, "https://hostile.test/e": HOSTILE, "https://search.test/s": SEARCH,
};

// Rule đã lưu: ẩn hộp thoại + mở khoá cuộn (như bấm Ẩn trong bảng chọn với ô "Mở khoá cuộn" được tick); rule của
// late.test là rule cũ chưa có selector lớp nền (chỉ còn JS dò lúc chạy). quiz.test chưa có rule (thử bảng chọn).
const BROWSER_STUB = `
  window.__store = {
    "site:blog.test": { hide: [{ id: "1", selector: "div.aab-modal", unlockScroll: true }], popupDomains: [], blockDomains: [] },
    "site:late.test": { hide: [{ id: "2", selector: "div.aab-modal", unlockScroll: true }], popupDomains: [], blockDomains: [] },
    "site:paused.test": { hide: [], popupDomains: [], blockDomains: [], paused: true },
    "site:search.test": { hide: [{ id: "3", selector: "div.never", structural: ${JSON.stringify(SEARCH_RULE)} }], popupDomains: [], blockDomains: [] },
    // Rule global cũ còn sót structural (dữ liệu storage từ bản trước) — không được ẩn trên mọi trang.
    "global": { hide: [{ id: "4", selector: "#siteNotice", structural: "body > div:nth-of-type(1)" }], popupDomains: [] },
  };
  window.__sent = [];
  window.__changeListeners = [];
  globalThis.browser = {
    storage: {
      local: {
        get: async (keys) => Object.fromEntries([].concat(keys).filter((k) => k in __store).map((k) => [k, __store[k]])),
        set: async (obj) => {
          Object.assign(__store, obj);
          const changes = Object.fromEntries(Object.keys(obj).map((k) => [k, { newValue: obj[k] }]));
          __changeListeners.forEach((l) => l(changes, "local"));
        },
      },
      onChanged: { addListener: (l) => __changeListeners.push(l) },
    },
    runtime: {
      sendMessage: async (message) => {
        window.__sent.push(message);
        return { ok: true, result: [] };
      },
      onMessage: { addListener: () => {} },
    },
  };
`;

class CDP {
  constructor(url) {
    this.ws = new WebSocket(url);
    this.id = 0;
    this.pending = new Map();
    this.events = [];
    this.listeners = [];
    this.ws.onmessage = ({ data }) => {
      const msg = JSON.parse(data);
      if (msg.id && this.pending.has(msg.id)) {
        const { resolve, reject } = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        msg.error ? reject(new Error(msg.error.message)) : resolve(msg.result);
      } else if (msg.method) {
        this.events.push(msg);
        this.listeners.forEach((l) => l(msg));
      }
    };
  }
  open() { return new Promise((r) => { this.ws.onopen = r; }); }
  send(method, params = {}) {
    const id = ++this.id;
    this.ws.send(JSON.stringify({ id, method, params }));
    return new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
  }
}

const profile = mkdtempSync(join(tmpdir(), "adsblocker-guard-"));
const chrome = spawn(CHROME, [
  "--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`,
  // Iframe khác site nằm chung tiến trình → phiên CDP này đọc được context của nó.
  "--disable-site-isolation-trials", "--disable-features=IsolateOrigins,site-per-process",
  "--no-first-run", "--window-size=800,600", "about:blank",
], { stdio: "ignore" });

let failed = false;
try {
  const portFile = join(profile, "DevToolsActivePort");
  for (let i = 0; i < 100 && !existsSync(portFile); i++) await sleep(100);
  const devPort = readFileSync(portFile, "utf8").split("\n")[0];
  const targets = await (await fetch(`http://127.0.0.1:${devPort}/json/list`)).json();
  const cdp = new CDP(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
  await cdp.open();
  await cdp.send("Page.enable");
  await cdp.send("Runtime.enable");
  cdp.listeners.push(({ method, params }) => {
    if (method !== "Fetch.requestPaused") return;
    const url = params.request.url.split("?")[0];
    cdp.send("Fetch.fulfillRequest", {
      requestId: params.requestId, responseCode: 200,
      responseHeaders: [{ name: "Content-Type", value: "text/html; charset=utf-8" }],
      body: Buffer.from(PAGES[url] || "<p>404</p>").toString("base64"),
    });
  });
  await cdp.send("Fetch.enable", { patterns: [{ urlPattern: "https://*.test/*" }] });
  await cdp.send("Page.addScriptToEvaluateOnNewDocument", { source: read("content/main_world.js") });
  await cdp.send("Page.addScriptToEvaluateOnNewDocument", {
    worldName: "adsblocker",
    source: BROWSER_STUB + read("rules/validate.js") + read("content/candidates.js") + read("content/content.js") +
      read("content/picker.js"),
  });

  const evaluate = async (expression, contextId) => {
    const { result, exceptionDetails } = await cdp.send("Runtime.evaluate",
      { expression, awaitPromise: true, returnByValue: true, ...(contextId ? { contextId } : {}) });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description || exceptionDetails.text);
    return result.value;
  };
  const open = async (url) => {
    // Tab mới do window.open mở chiếm phần hiển thị → tab test không nhận wheel (Input.* treo) nếu không đưa lên trước.
    await cdp.send("Page.bringToFront");
    await cdp.send("Page.navigate", { url });
    await sleep(800);
  };
  const tap = async (selector) => {
    const { x, y } = await evaluate(`(() => { const r = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect();
      return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
    await press(x, y);
  };
  // Như ngón tay: pointer events + click ở cùng toạ độ (trang chặn click vẫn phải chọn được).
  const press = async (x, y) => {
    // Trang chặn cú chạm có thể preventDefault ngay từ pointerdown → Chrome huỷ gửi chuột tiếp theo
    // (CDP treo mãi, không trả lời): hết giờ coi như cú chạm đã xảy ra. Đóng socket + kill Chrome ở finally
    // nên lệnh còn treo không giữ tiến trình.
    const send = (type) => cdp.send("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1, pointerType: "mouse" });
    await Promise.race([send("mousePressed"), sleep(3000)]);
    await Promise.race([send("mouseReleased"), sleep(3000)]);
    await sleep(700);
  };

  const check = async (name, fn) => {
    try {
      await fn();
      console.log(`✔ ${name}`);
    } catch (error) {
      failed = true;
      console.log(`✖ ${name}\n  ${error.message}`);
    }
  };

  // Số tab đang mở trang nội dung thật (tab mới do tab-under mở phải bị đóng, nội dung mở ngay tại tab test).
  const realTabs = async () => (await (await fetch(`http://127.0.0.1:${devPort}/json/list`)).json())
    .filter((t) => t.type === "page" && t.url === "https://news.test/real").length;
  const blockedLog = [];
  cdp.listeners.push(({ method, params }) => {
    if (method === "Runtime.consoleAPICalled" && params.args[0]?.value === "adsblocker:blocked") blockedLog.push(params.args[1].value);
  });

  await check("tab-under: window.open rồi location.href sang site khác → đóng tab mới, mở nội dung ngay tại tab này", async () => {
    blockedLog.length = 0;
    await open("https://news.test/a");
    await tap("#tabunder");
    assert.equal(await evaluate("location.href"), "https://news.test/real");
    // Back được về trang cũ.
    assert.equal(await evaluate("navigation.entries().at(-2).url"), "https://news.test/a");
    assert.equal(await realTabs(), 1);
    assert.deepEqual(blockedLog.map((d) => JSON.parse(d)).map((l) => [l.kind, l.url]), [["tabunder", "https://ads.adnet.test/landing"]]);
  });

  await check("tab-under: link quảng cáo tự mở tab nội dung thật trong onclick → không đi theo link, mở nội dung tại tab này", async () => {
    await open("https://news.test/a");
    await tap("#adlink");
    assert.equal(await evaluate("location.href"), "https://news.test/real");
    assert.equal(await realTabs(), 1);
  });

  await check("tab-under: link target=_blank thật rồi tab cũ bị chuyển sang quảng cáo → mở nội dung tại tab này", async () => {
    await open("https://news.test/a");
    await tap("#blanklink");
    await sleep(300);
    assert.equal(await evaluate("location.href"), "https://news.test/real");
  });

  await check("cú chạm mới sau khi mở tab → bấm link sang trang khác vẫn đi bình thường", async () => {
    await open("https://news.test/a");
    await tap("#opener");
    await tap("#out");
    assert.equal(await evaluate("location.href"), "https://other.test/");
  });

  await check("hộp thoại chống chặn quảng cáo: ẩn hộp thoại + lớp nền mờ, gỡ overflow:hidden, cuộn được bằng wheel", async () => {
    await open("https://blog.test/b");
    assert.equal(await evaluate(`getComputedStyle(document.querySelector(".aab-modal")).display`), "none");
    assert.equal(await evaluate(`getComputedStyle(document.querySelector(".aab-backdrop")).display`), "none");
    assert.equal(await evaluate(`getComputedStyle(document.body).overflowY`), "auto");
    await cdp.send("Input.dispatchMouseEvent", { type: "mouseWheel", x: 400, y: 300, deltaX: 0, deltaY: 600 });
    await sleep(600);
    assert.ok(await evaluate("window.scrollY") > 0, "trang phải cuộn được");
  });

  await check("trang khoá lại kiểu iOS (body position:fixed, top âm) → tự gỡ, trả về đúng vị trí đang đọc", async () => {
    await evaluate(`window.scrollTo(0, 0); Object.assign(document.body.style, { position: "fixed", top: "-300px", width: "100%" })`);
    await sleep(500);
    assert.equal(await evaluate(`getComputedStyle(document.body).position`), "static");
    assert.equal(await evaluate("Math.round(window.scrollY)"), 300);
  });

  await check("hộp thoại + lớp nền chèn muộn: lớp nền đã ẩn ngay ở khung hình đầu tiên (không nháy tối)", async () => {
    await open("https://late.test/c");
    await sleep(300);
    assert.equal(await evaluate("window.__firstFrame"), "none");
    assert.equal(await evaluate(`getComputedStyle(document.body).overflowY`), "auto");
  });

  await check("bảng chọn: hộp thoại phủ màn hình → tự tick Mở khoá cuộn, rule lưu kèm selector lớp nền", async () => {
    await open("https://quiz.test/d");
    const iso = cdp.events.filter((e) => e.method === "Runtime.executionContextCreated")
      .map((e) => e.params.context).filter((c) => c.name === "adsblocker").pop().id;
    await evaluate("AdsBlockerPicker.start()", iso);
    await tap(".aab-modal p");
    const shadow = `document.querySelector("[data-adsblocker=picker]").shadowRoot`;
    assert.equal(await evaluate(`${shadow}.querySelector(".unlock").checked`, iso), true);
    await evaluate(`${shadow}.querySelector("[data-act=hide]").click()`, iso);
    await sleep(300);
    const [rule] = await evaluate(`window.__sent.find((m) => m.type === "savePicked").rules`, iso);
    assert.equal(rule.unlockScroll, true);
    assert.equal(rule.fallback[0], "div.aab-backdrop");
  });

  await check("bảng chọn: trang chặn click/pointerup ở capture + xoá phần tử chèn vào → vẫn chọn được khối, Huỷ vẫn bấm được", async () => {
    await open("https://hostile.test/e");
    const iso = cdp.events.filter((e) => e.method === "Runtime.executionContextCreated")
      .map((e) => e.params.context).filter((c) => c.name === "adsblocker").pop().id;
    await evaluate("AdsBlockerPicker.start()", iso);
    await tap("#adbox");
    const shadow = `document.querySelector("[data-adsblocker=picker]").shadowRoot`;
    assert.equal(await evaluate(`${shadow}.querySelector(".sheet").style.display`, iso), "block");
    // Nút Huỷ: chạm thật vào bảng trên cùng, phải tắt chế độ chọn.
    const cancel = await evaluate(`(() => { const r = ${shadow}.querySelector("[data-act=cancel]").getBoundingClientRect();
      return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`, iso);
    await Promise.race([press(cancel.x, cancel.y), sleep(6000)]);
    assert.equal(await evaluate(`!!document.querySelector("[data-adsblocker=picker]")`, iso), false);
  });

  await check("rule structural trúng nhầm khối nội dung lớn (vd #gsr của Google search) → không ẩn cả trang", async () => {
    await open("https://search.test/s");
    assert.equal(await evaluate(`getComputedStyle(document.getElementById("gsr")).display`), "block");
    assert.equal(await evaluate(`document.getElementById("gsr").hasAttribute("data-adsblocker-hidden")`), false);
    // Rule global có structural (dữ liệu cũ) cũng không được ẩn mọi trang.
    assert.equal(await evaluate(`document.querySelector("#siteNotice, #search").id`), "search");
  });

  const isoContext = (host) => cdp.events.filter((e) => e.method === "Runtime.executionContextCreated")
    .map((e) => e.params.context).filter((c) => c.name === "adsblocker" && c.origin === `https://${host}`).pop().id;
  const shown = (selector, contextId) => evaluate(`getComputedStyle(document.querySelector("${selector}")).display`, contextId);

  await check("tự ẩn: chạy cả khi cấu hình đọc xong trước HTML, lưu một lượt; Hoàn tác hiện lại và không ẩn lại", async () => {
    await open("https://auto.test/f");
    const iso = isoContext("auto.test");
    assert.deepEqual([await shown(".ad-box"), await shown(".sponsor-box"), await shown("#text")], ["none", "none", "block"]);
    const saved = await evaluate(`__sent.filter((m) => m.type === "autoHide").map((m) => m.rules.map((r) => r.selector))`, iso);
    assert.deepEqual(saved, [["div.ad-box", "div.sponsor-box"]]);
    // Như background vừa lưu xong hai rule.
    await evaluate(`browser.storage.local.set({ "site:auto.test": { hide: [{ id: "a", selector: "div.ad-box", source: "auto" },
      { id: "b", selector: "div.sponsor-box", source: "auto" }], popupDomains: [], blockDomains: [] } })`, iso);
    await sleep(200);
    await tap("[data-adsblocker=autohide-badge] button");
    assert.deepEqual([await shown(".ad-box"), await shown(".sponsor-box")], ["block", "block"]);
    assert.deepEqual(await evaluate(`__sent.find((m) => m.type === "undoAutoHide").selectors`, iso), ["div.ad-box", "div.sponsor-box"]);
  });

  await check("trang tạm dừng: không ẩn, không tự ẩn, không chặn popup — cả trong iframe; bật lại là ẩn", async () => {
    await open("https://paused.test/g");
    const frame = isoContext("auto.test");
    assert.equal(await evaluate("location.href", frame), "https://auto.test/f");
    assert.deepEqual([await shown(".ad-box"), await shown(".adsbygoogle"), await shown(".adsbygoogle", frame)], ["block", "block", "block"]);
    // Đếm lượt guard của extension chặn (không xét giá trị trả về: Chrome tự chặn window.open không có cú chạm).
    const guardBlocks = () => evaluate(`(() => { let n = 0; const count = () => n++;
      document.addEventListener("adsblocker:blocked", count); window.open("https://other.test/")?.close();
      document.removeEventListener("adsblocker:blocked", count); return n; })()`);
    assert.equal(await guardBlocks(), 0);
    await evaluate(`browser.storage.local.set({ "site:paused.test": { hide: [], popupDomains: [], blockDomains: [] } })`, isoContext("paused.test"));
    await sleep(300);
    assert.equal(await shown(".adsbygoogle"), "none");
    assert.equal(await guardBlocks(), 1);
  });

  await cdp.send("Emulation.setTouchEmulationEnabled", { enabled: true });
  const touch = (type, y) => cdp.send("Input.dispatchTouchEvent", { type, touchPoints: y == null ? [] : [{ x: 400, y }] });

  await check("chạm lớp phủ trong suốt: trang không nhận sự kiện nào, không xuyên xuống nút bên dưới; chạm lại là bấm được nút", async () => {
    await open("https://overlay.test/h");
    await sleep(1000);
    await evaluate("cover()");
    await touch("touchStart", 300);
    await touch("touchEnd");
    await sleep(700);
    assert.equal(await evaluate("location.href"), "https://overlay.test/h");
    assert.deepEqual(await evaluate("hits"), []);
    assert.equal(await evaluate("!!document.getElementById('cover')"), false);
    await touch("touchStart", 300);
    await touch("touchEnd");
    await sleep(500);
    assert.deepEqual(await evaluate("hits"), ["real"]);
  });

  await check("vuốt trên lớp phủ trong suốt: trang vẫn cuộn, lớp phủ được gỡ dù không có click", async () => {
    await open("https://overlay.test/h");
    await sleep(1000);
    await evaluate("cover()");
    await touch("touchStart", 400);
    for (let y = 380; y >= 100; y -= 20) await touch("touchMove", y);
    await touch("touchEnd");
    await sleep(700);
    assert.ok(await evaluate("window.scrollY") > 100, "trang phải cuộn được");
    assert.deepEqual(await evaluate("hits"), []);
    assert.equal(await evaluate("!!document.getElementById('cover')"), false);
    // Do cú chạm gỡ, không phải do lượt quét định kỳ.
    assert.deepEqual(await evaluate(`__sent.filter((m) => m.kind === "overlay").map((m) => m.reason)`, isoContext("overlay.test")),
      ["chạm vào lớp phủ trong suốt"]);
  });

  await check("listener chạm của extension ở window đều passive (không bắt Safari chờ JS mới cuộn)", async () => {
    for (const contextId of [undefined, isoContext("overlay.test")]) {
      const { result } = await cdp.send("Runtime.evaluate", { expression: "window", ...(contextId ? { contextId } : {}) });
      const { listeners } = await cdp.send("DOMDebugger.getEventListeners", { objectId: result.objectId });
      const touching = listeners.filter((l) => /^(touch|pointer)/.test(l.type));
      assert.ok(touching.length > 0);
      assert.deepEqual(touching.filter((l) => !l.passive).map((l) => l.type), []);
    }
  });
} finally {
  chrome.kill();
  await sleep(300);
  rmSync(profile, { recursive: true, force: true });
}
process.exit(failed ? 1 : 0);
