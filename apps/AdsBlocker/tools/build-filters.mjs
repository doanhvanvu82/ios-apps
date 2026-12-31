#!/usr/bin/env node
// Chuyển bộ lọc Adblock Plus (EasyList, ABPVN, EasyPrivacy) + danh sách tự soạn (tools/lists/) thành
// ruleset declarativeNetRequest + dữ liệu ẩn phần tử + chỉ mục tracker cho extension.
//
//   node tools/build-filters.mjs            → tải bộ lọc (lỗi mạng thì dùng .filters-cache/), ghi WebExtension/filters/
//
// Nhận `||domain^$tuỳ-chọn` (chiếm ~90% rule mạng) và mẫu URL (đường dẫn, `*`, `^`, `|`); regex/$rewrite/$csp… bị bỏ qua.
// Domain cùng điều kiện được gộp vào `requestDomains`, nhưng Safari bung lại mỗi domain một rule (xem MAX_COMPILED_RULES).
import { mkdirSync, readFileSync, writeFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const OUT = join(ROOT, "WebExtension", "filters");
const CACHE = join(ROOT, ".filters-cache");
const LISTS = join(ROOT, "tools", "lists");

const SOURCES = {
  easylist: { url: "https://easylist.to/easylist/easylist.txt", feature: "ads" },
  abpvn: { url: "https://abpvn.com/filter/abpvn-IPl6HE.txt", feature: "ads" },
  easyprivacy: { url: "https://easylist.to/easylist/easyprivacy.txt", feature: "tracking" },
};

export const DOMAINS_PER_RULE = 1000;
const LIST_BLOCK_PRIORITY = 1;
const LIST_ALLOW_PRIORITY = 2;
// WebKit gộp mọi ruleset + rule động thành một danh sách, quá 150.000 rule (sau khi bung) thì từ chối TẤT CẢ → chừa chỗ cho rule động.
const MAX_COMPILED_RULES = 145000;

// Tuỳ chọn ABP → resourceType của declarativeNetRequest. popup/document = mở/điều hướng tới trang đó (main_frame).
const TYPE_MAP = {
  script: "script", image: "image", stylesheet: "stylesheet", subdocument: "sub_frame", xmlhttprequest: "xmlhttprequest",
  ping: "ping", media: "media", font: "font", websocket: "websocket", object: "object", other: "other",
  popup: "main_frame", document: "main_frame",
};
// Tuỳ chọn không ảnh hưởng việc chặn domain.
const IGNORED_OPTIONS = new Set(["important"]);
// Selector dùng cú pháp mở rộng của ABP/uBlock — CSS thường không hiểu.
const EXTENDED_CSS = /:-abp-|:has-text\(|:contains\(|:xpath\(|:style\(|:matches-css|:upward\(|:remove\(|:watch-attr|:min-text-length|:matches-path|:others\(|:if\(|:if-not\(/;

const DOMAIN_RE = /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,62}$/;

// Phần tuỳ chọn cuối rule: "$script,domain=a.com|b.com" (dấu $ trong URL không khớp dạng này).
const OPTIONS_RE = /^(.*?)\$(~?[a-z0-9-]+(?:=[^,]*)?(?:,~?[a-z0-9-]+(?:=[^,]*)?)*)$/i;
// Mẫu ngắn hơn ("/ad", "|https://") khớp quá nhiều URL → chỉ nhận khi rule giới hạn ở vài trang.
const MIN_PATTERN_CHARS = 4;

/**
 * Parse rule mạng ABP → { domain, allow, condition } hoặc null nếu không hỗ trợ.
 * Hỗ trợ (thêm "@@" ở đầu = ngoại lệ):
 *   ||domain^$options          → domain (gộp vào requestDomains)
 *   mẫu URL khác, $options     → condition.urlFilter, domain = null (cú pháp | || * ^ của ABP và DNR giống nhau)
 *   $options,domain=a.com      → mọi request của vài trang: không domain, không urlFilter
 *   $third-party, $first-party, $domain=a.com|~b.com, $match-case, $script,$image,...
 * Không hỗ trợ: regex, $rewrite, $csp, $removeparam, $all... ($generichide xử lý ở buildCosmetic)
 * condition chỉ chứa khoá DNR (trừ requestDomains; gộp sau khi parse xong). Safari BỎ QUA khoá lạ thay vì báo lỗi:
 * sai tên khoá giới hạn đường dẫn → rule chặn cả tên miền.
 */
export function parseNetworkRule(line) {
  const text = line.trim();
  if (!text || text.startsWith("!")) return null;
  const allow = text.startsWith("@@");
  const core = allow ? text.slice(2) : text;
  if (/#[@?$%]*#/.test(core)) return null;
  const [, rawPattern, options] = OPTIONS_RE.exec(core) || [null, core, ""];
  // Regex, khoảng trắng, chữ ngoài ASCII: Safari không nhận trong urlFilter.
  if (/^\/.*\/$/.test(rawPattern) || /[^\x21-\x7e]/.test(rawPattern)) return null;
  const pattern = rawPattern.replace(/^\*+|\*+$/g, "");
  const whole = /^\|\|([^/^*|:]+)\^$/.exec(pattern);
  const domain = whole && DOMAIN_RE.test(whole[1].toLowerCase()) ? whole[1].toLowerCase() : null;

  const condition = {};
  const types = [];
  const excludedTypes = [];
  let matchCase = false;
  for (const raw of options.split(",").filter(Boolean)) {
    const [name, value] = raw.split("=");
    const negated = name.startsWith("~");
    const key = name.replace(/^~/, "");
    if (IGNORED_OPTIONS.has(key)) continue;
    if (key === "match-case") {
      matchCase = !negated;
    } else if (key === "third-party" || key === "3p") {
      condition.domainType = negated ? "firstParty" : "thirdParty";
    } else if (key === "first-party" || key === "1p") {
      condition.domainType = negated ? "thirdParty" : "firstParty";
    } else if (key === "domain" && value) {
      const include = [];
      const exclude = [];
      for (const d of value.split("|")) {
        const n = d.replace(/^~/, "").toLowerCase();
        // "google.*": bỏ một trang được nhắm chỉ làm rule hẹp lại; bỏ một trang được loại trừ thì chặn nhầm trang đó.
        if (DOMAIN_RE.test(n)) (d.startsWith("~") ? exclude : include).push(n);
        else if (d.startsWith("~")) return null;
      }
      if (!include.length && !exclude.length) return null;
      if (!include.length && value.split("|").some((d) => !d.startsWith("~"))) return null;
      if (include.length) condition.initiatorDomains = include.sort();
      if (exclude.length) condition.excludedInitiatorDomains = exclude.sort();
    } else if (TYPE_MAP[key]) {
      (negated ? excludedTypes : types).push(TYPE_MAP[key]);
    } else {
      // Tuỳ chọn không hỗ trợ (rewrite, csp, removeparam, all, generichide...) → bỏ rule
      return null;
    }
  }
  // $popup với mẫu không gắn tên miền: DNR không phân biệt tab mới với điều hướng thường → sẽ chặn cả việc mở trang.
  const wanted = pattern.startsWith("||") ? types : types.filter((t) => t !== "main_frame");
  if (types.length && !wanted.length) return null;
  // Safari báo lỗi rule có cả hai khoá; loại đã liệt kê thì khoá loại trừ thừa.
  if (wanted.length) condition.resourceTypes = [...new Set(wanted)].sort();
  // Có khoá loại trừ thì DNR tính cả main_frame (ABP thì không): "$~image" sẽ chặn luôn việc mở trang.
  else if (excludedTypes.length) condition.excludedResourceTypes = [...new Set([...excludedTypes, "main_frame"])].sort();
  if (domain) return { domain, allow, condition };

  const chars = pattern.replace(/^\|?https?:\/\//i, "").replace(/[^a-z0-9]/gi, "").length;
  if (chars < MIN_PATTERN_CHARS && !condition.initiatorDomains) return null;
  // Bỏ hẳn rule chặn đường dẫn trên domain dịch vụ dùng chung (google.com, gstatic.com...): lợi ít, hỏng thì hỏng nhiều trang.
  const host = /^\|\|([a-z0-9.-]+)/i.exec(pattern);
  if (!allow && host && isProtectedDomain(host[1].toLowerCase())) return null;
  if (pattern) condition.urlFilter = matchCase ? pattern : pattern.toLowerCase();
  if (pattern && matchCase) condition.isUrlFilterCaseSensitive = true;
  return { domain, allow, condition };
}

/** Mọi rule mạng dùng được trong các danh sách, trừ rule bị `$badfilter` huỷ. */
export function parseNetworkLines(lines) {
  const bad = new Set(lines.filter((l) => /[$,]badfilter\b/.test(l)).map((l) => l.trim().replace(/,badfilter\b|badfilter,/, "").replace(/\$badfilter$/, "")));
  return lines.filter((l) => !bad.has(l.trim())).map(parseNetworkRule).filter(Boolean);
}

/** Số rule WebKit thật sự biên dịch: mỗi request domain một rule; có cả hai loại trang nhắm/loại trừ thì gấp đôi. */
export function compiledCount(rules) {
  return rules.reduce((n, { condition: c }) =>
    n + (c.requestDomains || [1]).length * (c.initiatorDomains && c.excludedInitiatorDomains ? 2 : 1), 0);
}

// Domain dịch vụ dùng chung (cùng danh sách với rules/validate.js): rule có path trên đó dễ chặn oan.
const PROTECTED_DOMAINS = [
  "googleapis.com", "gstatic.com", "google.com", "youtube.com", "ytimg.com", "googleusercontent.com",
  "cloudflare.com", "cdnjs.cloudflare.com", "jsdelivr.net", "unpkg.com", "jquery.com", "bootstrapcdn.com",
  "fontawesome.com", "akamaihd.net", "cloudfront.net", "fastly.net", "apple.com", "icloud.com",
  "microsoft.com", "github.com", "githubusercontent.com", "gmail.com", "google.co", "googlevideo.com",
];
function isProtectedDomain(domain) {
  return PROTECTED_DOMAINS.some((p) => domain === p || domain.endsWith("." + p));
}

/** Gộp các rule cùng hành động + điều kiện thành rule DNR với requestDomains (≤ DOMAINS_PER_RULE domain/rule).
 * Rule không có domain (mẫu URL, hoặc mọi request của vài trang) đứng riêng. */
export function groupNetworkRules(parsed, firstId = 1) {
  const groups = new Map();
  const standalone = new Map();
  for (const rule of parsed) {
    const key = JSON.stringify([rule.allow, rule.condition]);
    if (!rule.domain) {
      standalone.set(key, rule);
      continue;
    }
    if (!groups.has(key)) groups.set(key, { allow: rule.allow, condition: rule.condition, domains: new Set() });
    groups.get(key).domains.add(rule.domain);
  }
  const rules = [];
  let id = firstId;
  for (const { allow, condition, domains } of groups.values()) {
    const sorted = [...domains].sort();
    for (let i = 0; i < sorted.length; i += DOMAINS_PER_RULE) {
      rules.push({
        id: id++,
        priority: allow ? LIST_ALLOW_PRIORITY : LIST_BLOCK_PRIORITY,
        action: { type: allow ? "allow" : "block" },
        condition: { ...condition, requestDomains: sorted.slice(i, i + DOMAINS_PER_RULE) },
      });
    }
  }
  for (const { allow, condition } of standalone.values()) {
    // "^" của Safari không khớp cuối URL (khác Chrome/ABP) → thêm bản neo cuối "|".
    const { urlFilter } = condition;
    const variants = urlFilter?.endsWith("^") ? [condition, { ...condition, urlFilter: urlFilter.replace(/\^$/, "|") }] : [condition];
    for (const variant of variants) {
      rules.push({
        id: id++,
        priority: allow ? LIST_ALLOW_PRIORITY : LIST_BLOCK_PRIORITY,
        action: { type: allow ? "allow" : "block" },
        condition: variant,
      });
    }
  }
  return rules;
}

/** Token (#id hoặc .class) phải có trên trang thì selector mới có thể khớp; null nếu không có (luôn áp). */
export function selectorToken(selector) {
  // Bỏ phần trong ngoặc (:not(.x), :has(.y)…): token ở đó không bắt buộc có trên phần tử.
  let s = selector;
  for (let prev = ""; prev !== s;) {
    prev = s;
    s = s.replace(/\([^()]*\)/g, "");
  }
  const m = /([#.])((?:\\.|[\w-])+)/.exec(s);
  return m ? m[1] + m[2] : null;
}

/**
 * Rule ẩn phần tử: "##sel", "a.com,b.com##sel", "~a.com##sel" (chung trừ a.com), "a.com#@#sel" (ngoại lệ).
 * Trả về dữ liệu gọn cho content script: chung theo token, chung luôn áp, theo domain, ngoại lệ theo domain.
 */
export function buildCosmetic(lines) {
  const generic = new Set();
  const genericExceptions = new Set();
  const byDomain = new Map();
  const exceptions = new Map();
  // Trang mà bộ lọc yêu cầu không ẩn theo selector chung (thường vì trang dò trình chặn quảng cáo).
  const noGeneric = new Set();
  const add = (map, key, value) => {
    if (!map.has(key)) map.set(key, new Set());
    map.get(key).add(value);
  };

  for (const line of lines) {
    const hide = /^@@\|\|([a-z0-9.-]+)\^?\$(?:generichide|elemhide)$/i.exec(line.trim());
    if (hide) noGeneric.add(hide[1].toLowerCase());
    const m = /^([^#]*)(##|#@#)(.+)$/.exec(line.trim());
    if (!m || line.startsWith("!")) continue;
    const [, domainPart, sep, selector] = m;
    if (EXTENDED_CSS.test(selector) || selector.startsWith("+js") || /[{}]/.test(selector)) continue;
    const domains = domainPart.split(",").map((d) => d.trim().toLowerCase()).filter(Boolean);
    const include = domains.filter((d) => !d.startsWith("~"));
    const exclude = domains.filter((d) => d.startsWith("~")).map((d) => d.slice(1));
    if (sep === "#@#") {
      if (!include.length) genericExceptions.add(selector);
      include.forEach((d) => add(exceptions, d, selector));
      continue;
    }
    if (include.length) {
      include.forEach((d) => add(byDomain, d, selector));
    } else {
      generic.add(selector);
      exclude.forEach((d) => add(exceptions, d, selector));
    }
  }

  const genericByToken = {};
  const genericAlways = [];
  for (const selector of [...generic].sort()) {
    if (genericExceptions.has(selector)) continue;
    const token = selectorToken(selector);
    if (token) (genericByToken[token] ||= []).push(selector);
    else genericAlways.push(selector);
  }
  const toObject = (map) => Object.fromEntries([...map].sort().map(([k, v]) => [k, [...v].sort()]));
  return { genericByToken, genericAlways, byDomain: toObject(byDomain), exceptions: toObject(exceptions), noGeneric: [...noGeneric].sort() };
}

/** Dòng danh sách tự soạn: "domain" mỗi dòng, "#" là chú thích. */
export function parseDomainList(text) {
  return text.split("\n").map((l) => l.replace(/#.*/, "").trim().toLowerCase()).filter((l) => DOMAIN_RE.test(l));
}

/**
 * Nhóm → danh sách domain (cho báo cáo trong popup); mỗi domain chỉ thuộc một nhóm, nhóm cụ thể (ghi phiên,
 * fingerprint, mạng xã hội) thắng nhóm chung. Lưu theo nhóm thay vì domain → nhóm để file nhỏ hơn.
 */
export function buildTrackerIndex({ ads, analytics, sessionReplay, fingerprinting, social }) {
  const owner = new Map();
  for (const [category, domains] of [
    ["ads", ads], ["analytics", analytics], ["social", social],
    ["fingerprinting", fingerprinting], ["session_replay", sessionReplay],
  ]) {
    for (const d of domains) owner.set(d, category);
  }
  const index = { ads: [], analytics: [], social: [], fingerprinting: [], session_replay: [] };
  for (const [domain, category] of owner) index[category].push(domain);
  for (const list of Object.values(index)) list.sort();
  return index;
}

// ---------------------------------------------------------------- main

async function fetchList(name, url) {
  const cacheFile = join(CACHE, `${name}.txt`);
  try {
    const res = await fetch(url, { signal: AbortSignal.timeout(60000) });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const text = await res.text();
    mkdirSync(CACHE, { recursive: true });
    writeFileSync(cacheFile, text);
    return text;
  } catch (error) {
    if (!existsSync(cacheFile)) throw new Error(`Không tải được ${name} (${error.message}) và chưa có cache.`);
    console.warn(`⚠️  Không tải được ${name} (${error.message}) — dùng bản cache.`);
    return readFileSync(cacheFile, "utf8");
  }
}

// Ngoại lệ bù cho chỗ bộ lọc gốc đã cũ.
const EXTRA_EXCEPTIONS = [
  // ABPVN chặn script /core/ trên các báo này, chỉ chừa player.sohatv.vn; trình phát video nay nằm ở cdn-*.sohatv.vn.
  "@@||sohatv.vn/*/player/resource/$script,domain=cafef.vn|gamek.vn|genk.vn|kenh14.vn|thanhnien.vn",
].join("\n");

const networkLines = (...texts) => parseNetworkLines(texts.flatMap((text) => text.split("\n")));

async function main() {
  const texts = {};
  for (const [name, { url }] of Object.entries(SOURCES)) texts[name] = await fetchList(name, url);
  const custom = (file) => parseDomainList(readFileSync(join(LISTS, file), "utf8"));
  const sessionReplay = custom("session_replay.txt");
  const fingerprinting = custom("fingerprinting.txt");
  const socialRules = JSON.parse(readFileSync(join(LISTS, "social.json"), "utf8"));

  const adParsed = networkLines(texts.easylist, texts.abpvn, EXTRA_EXCEPTIONS);
  const trackParsed = [
    ...networkLines(texts.easyprivacy),
    ...[...sessionReplay, ...fingerprinting].map((domain) => ({ domain, allow: false, condition: { domainType: "thirdParty" } })),
  ];

  const ads = groupNetworkRules(adParsed);
  const tracking = groupNetworkRules(trackParsed);
  // Ping/beacon tới bên thứ ba: gần như chỉ dùng để thống kê/theo dõi.
  tracking.push({ id: tracking.length + 1, priority: LIST_BLOCK_PRIORITY, action: { type: "block" },
    condition: { resourceTypes: ["ping"], domainType: "thirdParty" } });
  // Widget mạng xã hội: chặn mặc định, content script thay bằng ô "Chạm để tải".
  for (const { urlFilter, resourceTypes } of socialRules.block) {
    tracking.push({ id: tracking.length + 1, priority: LIST_BLOCK_PRIORITY, action: { type: "block" },
      condition: { urlFilter, resourceTypes, domainType: "thirdParty" } });
  }

  const cosmetic = buildCosmetic([...texts.easylist.split("\n"), ...texts.abpvn.split("\n")]);
  const plainBlocked = (parsed) => parsed.filter((r) => !r.allow && r.domain && !r.condition.initiatorDomains).map((r) => r.domain);
  const trackerIndex = buildTrackerIndex({
    ads: plainBlocked(adParsed),
    analytics: plainBlocked(networkLines(texts.easyprivacy)),
    sessionReplay,
    fingerprinting,
    social: socialRules.domains,
  });

  const compiled = compiledCount(ads) + compiledCount(tracking);
  if (compiled > MAX_COMPILED_RULES) {
    throw new Error(`Bộ lọc bung ra ${compiled} rule (> ${MAX_COMPILED_RULES}): Safari sẽ từ chối toàn bộ. Bỏ bớt danh sách.`);
  }

  mkdirSync(OUT, { recursive: true });
  writeFileSync(join(OUT, "ads_network.json"), JSON.stringify(ads));
  writeFileSync(join(OUT, "tracking_network.json"), JSON.stringify(tracking));
  writeFileSync(join(OUT, "cosmetic.json"), JSON.stringify(cosmetic));
  writeFileSync(join(OUT, "tracker_index.json"), JSON.stringify(trackerIndex));
  console.log(`✅ Bộ lọc: quảng cáo ${compiledCount(ads)} rule, theo dõi ${compiledCount(tracking)} rule (tổng ${compiled}/${MAX_COMPILED_RULES}), ` +
    `ẩn phần tử ${Object.values(cosmetic.genericByToken).flat().length + cosmetic.genericAlways.length} chung + ` +
    `${Object.keys(cosmetic.byDomain).length} trang, chỉ mục tracker ${Object.values(trackerIndex).flat().length} domain`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch((error) => {
    console.error(`❌ ${error.message}`);
    process.exit(1);
  });
}
