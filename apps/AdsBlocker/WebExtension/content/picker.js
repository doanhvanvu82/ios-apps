// Chế độ "Chọn quảng cáo để ẩn" (giống Hide Distracting Items của Safari), chỉ ở frame top.
// Chạm vào khối → tự chọn khung chứa → bảng đáy trang: Rộng/Hẹp, domain nguồn, nút "Ẩn" (cơ bản) và "Ẩn bằng AI".
(() => {
  "use strict";

  const C = globalThis.AdsBlockerContent;
  if (!C || !C.IS_TOP || globalThis.AdsBlockerPicker) return;
  const { sourceDomains, selectorProblem, validateRules, globalScopeProblem, MAX_AREA_RATIO } = globalThis.AdsBlockerRules;
  const { slotIndex, isRandomToken, hasAdWord } = globalThis.AdsBlockerCandidates;

  const MAX_MATCHES = 50;
  const PRECHECK_CONFIDENCE = 0.7;
  const MAX_FALLBACKS = 2;
  // Khối phủ từ nửa màn hình trở lên và được ghim (fixed) = hộp thoại/lớp phủ, không phải khối quảng cáo thường.
  const OVERLAY_MIN_RATIO = 0.5;
  const MAX_BACKDROP_MATCHES = 3;
  const TOAST_MS = 3500;
  const BUSY_LABEL = { hide: "Đang lưu…", ai: "Đang hỏi Gemini…", save: "Đang lưu…" };
  const SWALLOWED = ["pointerdown", "pointerup", "mousedown", "mouseup", "touchstart", "touchend",
    "click", "auxclick", "dblclick", "contextmenu"];
  // Trang tự huỷ cú chạm (listener chặn ở window/document chạy trước mình, hoặc shield bị trang phá) → không có
  // sự kiện click nào tới được; đọc thẳng toạ độ của pointer/touch.
  const PRESS_TYPES = new Set(["pointerup", "touchend", "mouseup"]);
  const CLICK_TYPES = new Set(["click", "auxclick", "dblclick", "contextmenu"]);
  // Chạm trong khoảng này quanh bảng điều khiển dưới đáy coi như chạm vào bảng: trượt tay khi cuộn bảng không được
  // chọn khối phía sau, dù sự kiện click không tới được nút.
  const PANEL_MARGIN = 8;
  // Toạ độ đã xử lý → bỏ qua bản sao (touchend không có toạ độ rồi tới click cùng chỗ).
  const HANDLED_MS = 600;
  const HANDLED_DISTANCE = 12;

  let ui = null;
  let chain = [];
  let level = 0;
  let basic = null;
  let proposals = [];
  let previewEl = null;
  const handled = [];

  const TEMPLATE = `
    <style>
      :host { all: initial; }
      [hidden] { display: none !important; }
      * { box-sizing: border-box; font: 15px/1.35 -apple-system, system-ui, sans-serif; }
      .shield { position: fixed; inset: 0; pointer-events: auto; cursor: crosshair; background: rgba(0,0,0,.04); }
      .box { position: fixed; display: none; pointer-events: none; border: 3px solid #ff1744;
        background: rgba(255,23,68,.15); border-radius: 4px; }
      .panel { position: fixed; left: 8px; right: 8px; pointer-events: auto; color: #111; background: #fff;
        border-radius: 14px; box-shadow: 0 6px 30px rgba(0,0,0,.35); padding: 10px 12px; max-width: 520px; margin: 0 auto; }
      .bar { top: calc(8px + env(safe-area-inset-top)); display: flex; align-items: center; gap: 8px; }
      .bar span { flex: 1; font-weight: 600; }
      .sheet { bottom: calc(8px + env(safe-area-inset-bottom)); display: none; max-height: 60vh; overflow: auto; }
      .row { display: flex; gap: 8px; margin-top: 8px; }
      .row button { flex: 1; }
      button { border: 0; border-radius: 9px; padding: 9px 10px; background: #e9ecef; color: #111; font-weight: 600; }
      button.primary { background: #15a37a; color: #fff; }
      button.ai { background: #5b5bd6; color: #fff; }
      button:disabled { opacity: .45; }
      code { font: 12px ui-monospace, monospace; word-break: break-all; }
      .muted { color: #666; font-size: 13px; }
      .err { color: #d0302f; font-size: 13px; }
      .ok { color: #15a37a; font-size: 13px; }
      .status:empty { display: none; }
      .status { margin-top: 8px; }
      .spin { display: inline-block; width: 12px; height: 12px; margin-right: 6px; vertical-align: -1px;
        border: 2px solid currentColor; border-right-color: transparent; border-radius: 50%; animation: spin .8s linear infinite; }
      @keyframes spin { to { transform: rotate(360deg); } }
      label { display: flex; gap: 8px; align-items: flex-start; margin-top: 6px; font-size: 13px; }
      label input { width: 18px; height: 18px; flex: none; accent-color: #15a37a; }
      .tag { font-size: 11px; font-weight: 700; padding: 1px 6px; border-radius: 6px; background: #e3f6ef; margin-right: 4px; }
      .tag.scope { background: #e6e6fa; }
      .tag.scope.toggle { text-decoration: underline dotted; }
      @media (prefers-color-scheme: dark) {
        .panel { background: #1c1c1e; color: #f2f2f7; }
        button { background: #3a3a3c; color: #f2f2f7; }
        .muted { color: #a1a1a6; }
        .tag { background: #1f3d33; }
      }
    </style>
    <div class="shield"></div>
    <div class="box"></div>
    <div class="panel bar"><span>Chạm vào quảng cáo cần ẩn</span><button data-act="cancel">Huỷ</button></div>
    <div class="panel sheet">
      <div><b class="what"></b> <span class="muted count"></span></div>
      <code class="sel"></code>
      <label><input type="checkbox" class="scope-global">
        <span>Áp dụng cho mọi trang <span class="muted scope-note"></span></span></label>
      <label><input type="checkbox" class="unlock">
        <span>Mở khoá cuộn trang (hộp thoại bắt tắt chặn quảng cáo) <span class="muted unlock-note"></span></span></label>
      <div class="row">
        <button data-act="grow">▲ Rộng hơn</button>
        <button data-act="shrink">▼ Hẹp hơn</button>
      </div>
      <div class="domains"></div>
      <div class="ai-result"></div>
      <div class="status muted"></div>
      <div class="row actions">
        <button class="primary" data-act="hide">Ẩn</button>
        <button class="ai" data-act="ai">Ẩn bằng AI</button>
      </div>
      <div class="row save" hidden>
        <button class="primary" data-act="save">Lưu rule đã chọn</button>
      </div>
    </div>`;

  // ---------------------------------------------------------------- bật / tắt

  function start() {
    if (ui) return;
    handled.length = 0;
    const host = document.createElement("div");
    host.setAttribute(C.OWN_ATTR, "picker");
    host.style.cssText = "position:fixed;inset:0;z-index:2147483647;pointer-events:none;";
    // "open": composedPath() ở window mới thấy được lớp chắn để phân biệt với bảng điều khiển.
    const shadow = host.attachShadow({ mode: "open" });
    shadow.innerHTML = TEMPLATE;
    const $ = (s) => shadow.querySelector(s);
    ui = { host, $, shield: $(".shield"), box: $(".box"), sheet: $(".sheet") };

    shadow.addEventListener("click", onPanelClick);
    // Click trong bảng của mình không được lan ra document (script quảng cáo của trang nghe ở đó).
    for (const type of SWALLOWED) host.addEventListener(type, (e) => e.stopPropagation());
    // Trang có thể xoá phần tử của extension (anti-adblock chỉ xoá node lạ): gắn lại, tối đa vài lần để
    // không quay vòng với observer của trang. Luôn gắn lại qua setTimeout: gắn ngay trong callback
    // MutationObserver tạo chuỗi microtask vô hạn (trang treo cứng).
    let reattached = 0;
    const reattach = () => {
      if (!ui || ui.host.isConnected || reattached >= 20) return;
      reattached++;
      document.documentElement.appendChild(ui.host);
      setTimeout(reattach, 50);
    };
    const observer = new MutationObserver(() => {
      if (ui && !ui.host.isConnected) setTimeout(reattach, 50);
    });
    observer.observe(document.documentElement, { childList: true });
    ui.observer = observer;
    document.documentElement.appendChild(host);
  }

  function stop() {
    if (!ui) return;
    ui.observer.disconnect();
    ui.host.remove();
    preview([]);
    ui = null;
    chain = [];
    lastChain = [];
    basic = null;
    proposals = [];
  }

  function onKey(event) {
    if (!ui || event.key !== "Escape") return;
    // Trang chặn phím ở capture trước mình vẫn không lấy được Esc.
    event.preventDefault();
    event.stopImmediatePropagation();
    stop();
  }

  /** Chạm đang nằm trên bảng điều khiển (kể cả sát mép) → để bảng tự xử lý. */
  function onPanel(x, y) {
    if (!ui) return false;
    for (const el of [ui.$(".bar"), ui.$(".sheet")]) {
      if (!el || getComputedStyle(el).display === "none") continue;
      const r = el.getBoundingClientRect();
      if (x >= r.left - PANEL_MARGIN && x <= r.right + PANEL_MARGIN &&
        y >= r.top - PANEL_MARGIN && y <= r.bottom + PANEL_MARGIN) return true;
    }
    return false;
  }

  /** Toạ độ (clientX/Y) của cú chạm; touch dùng changedTouches, pointer & chuột dùng clientX/Y. */
  function pointOf(event) {
    const touch = event.changedTouches && event.changedTouches[event.changedTouches.length - 1];
    const x = touch ? touch.clientX : event.clientX;
    const y = touch ? touch.clientY : event.clientY;
    return { x, y };
  }

  /** Chỗ này đã xử lý rồi (touchstart/pointerup rồi click cùng toạ độ). */
  function alreadyHandled(x, y) {
    const now = performance.now();
    while (handled.length && now - handled[0].time > HANDLED_MS) handled.shift();
    const dup = handled.some((h) => Math.abs(h.x - x) <= HANDLED_DISTANCE && Math.abs(h.y - y) <= HANDLED_DISTANCE);
    if (!dup) handled.push({ x, y, time: now });
    return dup;
  }

  /**
   * Chặn mọi cú chạm tới trang khi đang chọn: chạm vào quảng cáo không được mở tab/chạy script của trang.
   * Không dựa vào click: trang có thể chặn click ở capture trước listener của extension → vẫn chọn từ
   * toạ độ của pointerup/touchend/mouseup. Bảng điều khiển dùng composedPath, không dùng toạ độ, nên nút
   * Huỷ/Ẩn luôn bấm được.
   */
  function swallow(event) {
    if (!ui) return;
    const path = event.composedPath();
    if (path.includes(ui.host) && !path.includes(ui.shield)) {
      // Bảng của mình: trang có thể chặn click ở capture trước bảng → chặn lại rồi phát lại bên trong shadow
      // (composed: false → không ra tới trang) để nút Huỷ/Ẩn và các ô tick vẫn chạy. preventDefault để
      // hành động mặc định (tick checkbox) chỉ xảy ra một lần, ở bản phát lại. Click do chính extension
      // phát (không tin cậy, vd. test bấm nút bằng .click()) thì để nguyên.
      if (!event.isTrusted) return;
      event.stopImmediatePropagation();
      // Toạ độ cú chạm: nút trong bảng dùng event.clientX/Y để biết chạm vào đâu (chỉ phát lại khi có).
      if (event.type === "click" && Number.isFinite(event.clientX) && path[0] && path[0].dispatchEvent) {
        event.preventDefault();
        path[0].dispatchEvent(new MouseEvent("click", {
          bubbles: true, composed: false, cancelable: true,
          clientX: event.clientX, clientY: event.clientY, button: 0,
        }));
      }
      return;
    }
    event.stopImmediatePropagation();
    // Không preventDefault touchstart/pointerdown để vẫn cuộn được trang khi đang chọn.
    if (/^(click|mousedown|mouseup|auxclick|dblclick|contextmenu)$/.test(event.type)) event.preventDefault();
    if (ui.sheet.dataset.busy === "1" || !event.isTrusted) return;
    if (!PRESS_TYPES.has(event.type) && !CLICK_TYPES.has(event.type)) return;
    const { x, y } = pointOf(event);
    if (!Number.isFinite(x) || !Number.isFinite(y) || onPanel(x, y) || alreadyHandled(x, y)) return;
    pickAt(x, y);
  }

  // Đăng ký ngay khi script nạp (document_start, trước script của trang): trang nào chặn cú chạm ở capture
  // cũng không chặn được listener của mình. Chỉ làm việc khi bảng chọn đang bật (`ui`).
  // Chạm/pointer phải passive (swallow không huỷ chúng): listener nằm trên mọi trang, không passive thì cuộn bị trễ.
  for (const type of SWALLOWED) window.addEventListener(type, swallow, { capture: true, passive: /^(touch|pointer)/.test(type) });
  window.addEventListener("keydown", onKey, true);
  window.addEventListener("scroll", placeBox, { passive: true });
  window.addEventListener("resize", placeBox);

  // ---------------------------------------------------------------- chọn khối

  let lastChain = [];

  function pickAt(x, y) {
    ui.shield.style.pointerEvents = "none";
    const el = document.elementFromPoint(x, y);
    ui.shield.style.pointerEvents = "";
    if (!el || el === document.body || el === document.documentElement || ui.host.contains(el)) return;
    // Cùng cú chạm xử lý hai lần (pointerup rồi click, hoặc click lặp): giữ mức Rộng/Hẹp người dùng đã chỉnh.
    const next = [];
    for (let node = el; node && node !== document.body && node !== document.documentElement; node = node.parentElement) {
      next.push(node);
    }
    const same = next.length === lastChain.length && next.every((n, i) => n === lastChain[i]);
    lastChain = next;
    if (same) return;
    chain = next;
    level = slotIndex(chain.map((n) => n.getBoundingClientRect()));
    proposals = [];
    select();
  }

  const current = () => chain[level];

  function isScreenOverlay(el) {
    const r = el.getBoundingClientRect();
    const vw = window.innerWidth;
    const vh = window.innerHeight;
    const visible = Math.max(0, Math.min(r.right, vw) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, vh) - Math.max(r.top, 0));
    if (visible / (vw * vh) < OVERLAY_MIN_RATIO) return false;
    for (let n = el; n && n !== document.body; n = n.parentElement) {
      if (getComputedStyle(n).position === "fixed") return true;
    }
    return false;
  }

  /**
   * Bảng dưới đáy có thể bị trang che bằng phần tử khác / overflow của tổ tiên: nút bấm được thật nhưng chạm
   * không tới. Khi đó đưa bảng lên trên bằng style inline !important của chính nó và tổ tiên tới body.
   */
  function revealSheet() {
    const sheet = ui.sheet;
    const buttons = [...sheet.querySelectorAll("button[data-act]")].filter((b) => b.getBoundingClientRect().height);
    const covered = (button) => {
      const r = button.getBoundingClientRect();
      return !document.elementsFromPoint(r.left + r.width / 2, r.top + r.height / 2)
        .some((n) => n === button || button.contains(n));
    };
    if (!buttons.some(covered)) return;
    for (const el of [sheet, ui.$(".bar")]) {
      el.style.setProperty("z-index", "2147483647", "important");
      el.style.setProperty("pointer-events", "auto", "important");
    }
    for (let node = sheet.parentElement; node && node !== document.documentElement; node = node.parentElement) {
      const style = getComputedStyle(node);
      if (style.overflow !== "visible" || style.clipPath !== "none" || Number(style.opacity) < 1) {
        node.style.setProperty("overflow", "visible", "important");
        node.style.setProperty("clip-path", "none", "important");
        node.style.setProperty("opacity", "1", "important");
      }
    }
  }

  function select() {
    const el = current();
    const overlay = isScreenOverlay(el);
    basic = buildBasicRule(el, overlay);
    const locked = C.isScrollLocked();
    ui.$(".unlock").checked = overlay || locked;
    ui.$(".unlock-note").textContent = locked ? "— trang đang bị khoá cuộn" : overlay ? "— khối này phủ cả màn hình" : "";
    const r = el.getBoundingClientRect();
    ui.$(".what").textContent = `<${el.tagName.toLowerCase()}> ${Math.round(r.width)}×${Math.round(r.height)}`;
    ui.$(".count").textContent = `· sẽ ẩn ${basic.count} khối trên trang`;
    ui.$(".sel").textContent = basic.selector;
    const scopeProblem = globalScopeProblem(basic.selector);
    const scopeBox = ui.$(".scope-global");
    scopeBox.checked = false;
    scopeBox.disabled = !!scopeProblem;
    ui.$(".scope-note").textContent = scopeProblem
      ? `— không được: ${scopeProblem}`
      : "— selector có dấu hiệu quảng cáo, dùng được cho trang khác";
    // Nút "Rộng hơn/Hẹp hơn" và "Ẩn" nằm ngoài vùng bị trang che → bật lại nếu lần trước bị khoá.
    for (const btn of ui.sheet.querySelectorAll("button[data-act]")) btn.disabled = false;
    ui.$("[data-act=grow]").disabled = level >= chain.length - 1;
    ui.$("[data-act=shrink]").disabled = level === 0;
    renderDomains(el);
    renderProposals();
    setStatus("");
    ui.sheet.style.display = "block";
    placeBox();
    revealSheet();
  }

  function placeBox() {
    if (!ui || !current()) return;
    const r = current().getBoundingClientRect();
    Object.assign(ui.box.style, {
      display: "block", left: `${r.left}px`, top: `${r.top}px`, width: `${r.width}px`, height: `${r.height}px`,
    });
  }

  // ---------------------------------------------------------------- rule cơ bản

  /** `overlay`: hộp thoại phủ màn hình — được vượt giới hạn diện tích của khối quảng cáo thường. */
  function okSelector(selector, el, overlay) {
    if (selectorProblem(selector)) return null;
    const m = C.measureFor(selector, el);
    return m.valid && m.includesCandidate && m.count <= MAX_MATCHES && (overlay || m.areaRatio <= MAX_AREA_RATIO) ? m : null;
  }

  /** Selector chính (có nghĩa, bền khi nội dung quảng cáo đổi) + dự phòng + đường dẫn cấu trúc. */
  function buildBasicRule(el, overlay) {
    const tag = el.tagName.toLowerCase();
    const options = [];
    if (el.id && !isRandomToken(el.id) && !/^\d/.test(el.id)) options.push("#" + CSS.escape(el.id));
    const classes = [...el.classList].filter((c) => !isRandomToken(c));
    const adClasses = classes.filter((c) => hasAdWord(c));
    if (adClasses.length) options.push(tag + adClasses.slice(0, 2).map((c) => "." + CSS.escape(c)).join(""));
    const adAttr = [...el.attributes].find((a) => /^data-(ad|dfp|gpt|google-query-id)/i.test(a.name));
    if (adAttr) options.push(`${tag}[${adAttr.name}]`);
    const frame = el.matches("iframe") ? el : el.querySelectorAll("iframe").length === 1 ? el.querySelector("iframe") : null;
    const frameHost = frame && C.hostOf(frame.src);
    if (frameHost && sourceDomains([frame.src], C.HOST).length) options.push(`iframe[src*="${frameHost}"]`);
    if (classes.length) options.push(tag + classes.slice(0, 3).map((c) => "." + CSS.escape(c)).join(""));
    options.push(C.stableSelector(el));

    const good = [...new Set(options)].filter((s) => okSelector(s, el, overlay));
    const selector = good[0] || C.stableSelector(el);
    const structural = C.structuralPath(el);
    return {
      type: "hide",
      selector,
      fallback: good.slice(1, 1 + MAX_FALLBACKS),
      structural: structural === selector ? undefined : structural,
      count: C.measureFor(selector, el).count || 1,
    };
  }

  function renderDomains(el) {
    const urls = [el, ...el.querySelectorAll("iframe,img,video,source,embed,object")]
      .flatMap((n) => [n.src, n.currentSrc, n.data].filter(Boolean));
    const links = [el.closest("a[href]"), ...el.querySelectorAll("a[href]")].filter(Boolean).map((a) => a.href);
    const resources = sourceDomains(urls, C.HOST);
    const popups = sourceDomains(links, C.HOST);
    const box = ui.$(".domains");
    box.replaceChildren();
    const add = (type, domain, text) => {
      const label = document.createElement("label");
      const input = Object.assign(document.createElement("input"), { type: "checkbox", checked: hasAdWord(domain) });
      input.dataset.type = type;
      input.dataset.domain = domain;
      const span = document.createElement("span");
      span.append(text, Object.assign(document.createElement("code"), { textContent: domain }));
      label.append(input, span);
      box.append(label);
    };
    resources.forEach((d) => add("block_domain", d, "Chặn luôn domain (mọi trang) "));
    popups.forEach((d) => add("block_popup_domain", d, "Chặn tab mới tới "));
  }

  function checkedDomains() {
    return [...ui.$(".domains").querySelectorAll("input:checked")]
      .map((i) => ({ type: i.dataset.type, domain: i.dataset.domain }));
  }

  // ---------------------------------------------------------------- AI

  function aiPage(el) {
    const r = el.getBoundingClientRect();
    const ancestors = [];
    for (let n = el.parentElement; n && n !== document.body && ancestors.length < 4; n = n.parentElement) {
      ancestors.push({ tag: n.tagName.toLowerCase(), id: n.id || undefined, class: n.getAttribute("class") || undefined });
    }
    const similar = [...(el.parentElement ? el.parentElement.children : [])]
      .filter((n) => n !== el && n.tagName === el.tagName).slice(0, 5).map((n) => C.strippedHtml(n).slice(0, 300));
    return {
      url: location.origin + location.pathname,
      title: document.title.slice(0, 120),
      viewport: { w: window.innerWidth, h: window.innerHeight },
      candidates: [{
        id: 1,
        confirmedAd: true,
        selector: basic.selector,
        tag: el.tagName.toLowerCase(),
        rect: { x: Math.round(r.left), y: Math.round(r.top + window.scrollY), w: Math.round(r.width), h: Math.round(r.height) },
        html: C.strippedHtml(el),
        ancestors,
        similarSiblings: similar,
      }],
      resourceDomains: C.resourceDomains(),
    };
  }

  async function ask(type, extra) {
    const reply = await browser.runtime.sendMessage({ type, ...extra });
    if (!reply || !reply.ok) throw new Error(reply ? reply.error : "Không liên lạc được với extension.");
    return reply.result;
  }

  async function runAI() {
    const el = current();
    const page = aiPage(el);
    // Ẩn bảng khi chụp màn hình: ảnh gửi Gemini chỉ có trang + khung đỏ quanh khối đã chọn.
    ui.$(".bar").style.visibility = "hidden";
    ui.sheet.style.visibility = "hidden";
    let screenshot = null;
    try {
      await new Promise((resolve) => setTimeout(resolve, 60));
      screenshot = await ask("capture", {});
    } finally {
      ui.$(".bar").style.visibility = "";
      ui.sheet.style.visibility = "";
    }
    const startedAt = Date.now();
    const tick = () => setStatus(`Gemini đang phân tích khối này… ${Math.round((Date.now() - startedAt) / 1000)} giây`, "busy");
    tick();
    const timer = setInterval(tick, 1000);
    let rules;
    try {
      rules = await ask("pickAI", { page, screenshot });
    } finally {
      clearInterval(timer);
    }
    const { accepted } = validateRules(rules, {
      pageHost: C.HOST,
      candidates: new Map([[1, { selector: basic.selector }]]),
      measure: (selector) => C.measureFor(selector, el),
    });
    proposals = accepted.filter((p) => !(p.type === "hide" && p.selector === basic.selector));
    renderProposals();
    setStatus(proposals.length
      ? `AI đề xuất thêm ${proposals.length} rule. Tick rule muốn lưu (chạm vào rule để xem trên trang).`
      : "AI không đề xuất thêm rule nào — bấm Lưu để dùng rule cơ bản.", "ok");
    if (!proposals.length) {
      ui.$(".actions").hidden = true;
      ui.$(".save").hidden = false;
    }
  }

  function renderProposals() {
    const box = ui.$(".ai-result");
    box.replaceChildren();
    const aiMode = proposals.length > 0;
    ui.$(".actions").hidden = aiMode;
    ui.$(".save").hidden = !aiMode;
    if (!aiMode) return;
    const items = [
      { ...basic, scope: basicScope(), reason: "Rule cơ bản (khối vừa chọn)", confidence: 1, base: true },
      ...proposals,
    ];
    items.forEach((rule, index) => {
      const label = document.createElement("label");
      const input = Object.assign(document.createElement("input"), {
        type: "checkbox", checked: rule.base || rule.confidence >= PRECHECK_CONFIDENCE, value: String(index),
      });
      const text = document.createElement("span");
      const kind = rule.type === "hide" ? "Ẩn" : rule.type === "block_domain" ? "Chặn domain" : "Chặn tab mới";
      text.append(
        Object.assign(document.createElement("span"), { className: "tag", textContent: kind }),
        scopeTag(rule),
        Object.assign(document.createElement("code"), { textContent: rule.selector || rule.domain }),
        Object.assign(document.createElement("div"), { className: "muted", textContent: rule.reason }));
      text.addEventListener("click", (e) => {
        e.preventDefault();
        preview(rule.type === "hide" ? [rule.selector] : []);
      });
      label.append(input, text);
      box.append(label);
    });
    box.items = items;
  }

  function preview(selectors) {
    previewEl?.remove();
    previewEl = null;
    if (!selectors.length) return;
    previewEl = document.createElement("style");
    previewEl.setAttribute(C.OWN_ATTR, "picker-preview");
    previewEl.textContent = selectors
      .map((s) => `${s} { outline: 3px dashed #5b5bd6 !important; outline-offset: -3px !important; }`).join("\n");
    document.documentElement.appendChild(previewEl);
  }

  // ---------------------------------------------------------------- lưu

  const basicScope = () => (ui.$(".scope-global").checked ? "global" : "site");
  const unlockChecked = () => ui.$(".unlock").checked;

  /**
   * Selector lớp nền mờ của hộp thoại (phần tử anh em của khối đã chọn hoặc của tổ tiên nó): lưu vào rule để CSS ẩn
   * ngay khi trang chèn lớp nền vào — chỉ dò bằng JS lúc chạy thì lớp nền kịp hiện một khung hình (màn hình nháy tối).
   * Bỏ selector theo vị trí (:nth-of-type): bố cục đổi là trúng nhầm phần tử khác.
   */
  function backdropSelectors(el) {
    for (let node = el; node && node !== document.body && node.parentElement; node = node.parentElement) {
      for (const sibling of node.parentElement.children) {
        if (sibling === node || sibling.hasAttribute(C.OWN_ATTR) || !C.isBackdrop(sibling)) continue;
        const selector = C.stableSelector(sibling);
        if (/:nth-/.test(selector) || selectorProblem(selector)) continue;
        const m = C.measureFor(selector, sibling);
        if (m.valid && m.includesCandidate && m.count <= MAX_BACKDROP_MATCHES) return [selector];
      }
    }
    return [];
  }

  /** Rule cơ bản theo ô "Mở khoá cuộn": bật thì kèm cờ + selector lớp nền (đứng đầu fallback để không bị cắt khi lưu). */
  const withUnlock = (rule) => (unlockChecked()
    ? { ...rule, unlockScroll: true, fallback: [...backdropSelectors(current()), ...(Array.isArray(rule.fallback) ? rule.fallback : [])] }
    : rule);

  /** Nhãn phạm vi của rule ẩn; chạm để đổi Trang này ↔ Mọi trang (nếu selector đủ điều kiện). */
  function scopeTag(rule) {
    const tag = document.createElement("span");
    if (rule.type !== "hide") {
      Object.assign(tag, { className: "tag scope", textContent: "Mọi trang" });
      return tag;
    }
    const problem = globalScopeProblem(rule.selector);
    const paint = () => {
      tag.className = problem ? "tag scope" : "tag scope toggle";
      tag.textContent = rule.scope === "global" ? "Mọi trang" : "Trang này";
      tag.title = problem || "Chạm để đổi phạm vi";
    };
    tag.addEventListener("click", (event) => {
      event.preventDefault();
      event.stopPropagation();
      if (problem) return setStatus(`Không áp mọi trang được: ${problem}`, "err");
      rule.scope = rule.scope === "global" ? "site" : "global";
      paint();
    });
    paint();
    return tag;
  }

  const forStorage = (rule, source) => rule.type === "hide"
    ? {
      type: "hide", selector: rule.selector, fallback: rule.fallback, structural: rule.structural,
      scope: rule.scope === "global" ? "global" : "site", reason: rule.reason, source, unlockScroll: rule.unlockScroll === true,
    }
    : { type: rule.type, domain: rule.domain, reason: rule.reason, source };

  async function save(rules) {
    if (!rules.length) throw new Error("Chưa chọn rule nào.");
    await ask("savePicked", { rules });
    stop();
    const hidden = rules.filter((r) => r.type === "hide").length;
    const domains = rules.length - hidden;
    const unlocked = rules.some((r) => r.unlockScroll) ? " · mở khoá cuộn" : "";
    pageToast(`✓ Đã ẩn ${hidden} rule${domains ? ` · chặn ${domains} domain` : ""}${unlocked}. Xem/xoá trong popup › Rule đã lưu.`);
  }

  /** kind: "busy" | "ok" | "err" | "" (thông tin). */
  function setStatus(text, kind = "") {
    const node = ui.$(".status");
    node.className = `status ${kind === "busy" || !kind ? "muted" : kind}`;
    node.replaceChildren();
    if (!text) return;
    if (kind === "busy") node.append(Object.assign(document.createElement("span"), { className: "spin" }));
    node.append((kind === "err" ? "✕ " : kind === "ok" ? "✓ " : "") + text);
  }

  /** Thông báo nổi ngắn sau khi đóng bảng chọn, để biết thao tác đã có hiệu lực. */
  function pageToast(text) {
    const host = document.createElement("div");
    host.setAttribute(C.OWN_ATTR, "toast");
    host.style.cssText = "position:fixed;left:0;right:0;top:calc(12px + env(safe-area-inset-top));z-index:2147483647;" +
      "display:flex;justify-content:center;pointer-events:none;";
    const box = host.attachShadow({ mode: "open" });
    box.innerHTML = `<div style="all:initial;font:600 15px -apple-system,system-ui,sans-serif;color:#fff;background:#15a37a;
      padding:10px 16px;border-radius:12px;box-shadow:0 6px 24px rgba(0,0,0,.3);max-width:90vw"></div>`;
    box.firstElementChild.textContent = text;
    document.documentElement.appendChild(host);
    setTimeout(() => host.remove(), TOAST_MS);
  }

  async function onPanelClick(event) {
    const button = event.target.closest && event.target.closest("button[data-act]");
    if (!button || !ui) return;
    const act = button.dataset.act;
    if (act === "cancel") return stop();
    if (act === "grow" || act === "shrink") {
      level = Math.max(0, Math.min(chain.length - 1, level + (act === "grow" ? 1 : -1)));
      proposals = [];
      return select();
    }

    ui.sheet.dataset.busy = "1";
    ui.sheet.querySelectorAll("button").forEach((b) => { b.disabled = true; });
    const label = button.textContent;
    button.replaceChildren(Object.assign(document.createElement("span"), { className: "spin" }), BUSY_LABEL[act] || "Đang xử lý…");
    try {
      if (act === "hide") {
        const domains = checkedDomains().map((d) => ({ ...d, reason: "Tự chọn" }));
        await save([withUnlock({ ...basic, scope: basicScope(), reason: "Tự chọn" }), ...domains].map((r) => forStorage(r, "manual")));
      } else if (act === "ai") {
        await runAI();
      } else if (act === "save") {
        // AI không đề xuất thêm thì danh sách trống: lưu rule cơ bản.
        const items = ui.$(".ai-result").items || [{ ...basic, base: true }];
        const chosen = ui.$(".ai-result").items
          ? [...ui.$(".ai-result").querySelectorAll("input:checked")].map((i) => items[Number(i.value)])
          : items;
        const domains = checkedDomains().map((d) => ({ ...d, reason: "Tự chọn" }));
        await save([
          ...chosen.map((r) => forStorage(r.base ? withUnlock({ ...r, reason: "Tự chọn" }) : r, r.base ? "manual" : "ai")),
          ...domains.map((r) => forStorage(r, "manual")),
        ]);
      }
    } catch (error) {
      if (ui) setStatus(error.message || String(error), "err");
    } finally {
      button.textContent = label;
      if (ui) {
        delete ui.sheet.dataset.busy;
        ui.sheet.querySelectorAll("button").forEach((b) => { b.disabled = false; });
        ui.$("[data-act=grow]").disabled = level >= chain.length - 1;
        ui.$("[data-act=shrink]").disabled = level === 0;
      }
    }
  }

  // Lệnh "startPicker" đi qua listener duy nhất trong content.js.
  globalThis.AdsBlockerPicker = { start };
})();
