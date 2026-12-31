const test = require("node:test");
const assert = require("node:assert/strict");

const load = () => import("../tools/build-filters.mjs");

test("parseNetworkRule: rule domain đơn giản + tuỳ chọn → điều kiện DNR", async () => {
  const F = await load();
  assert.deepEqual(F.parseNetworkRule("||ads.example.com^"), { domain: "ads.example.com", allow: false, condition: {} });
  assert.deepEqual(F.parseNetworkRule("||Pop.Example.com^$third-party,popup,script"), {
    domain: "pop.example.com", allow: false,
    condition: { domainType: "thirdParty", resourceTypes: ["main_frame", "script"] },
  });
  assert.deepEqual(F.parseNetworkRule("@@||cdn.example.com^$~third-party,~image,domain=a.com|~b.com|c.com"), {
    domain: "cdn.example.com", allow: true,
    condition: {
      domainType: "firstParty", initiatorDomains: ["a.com", "c.com"], excludedInitiatorDomains: ["b.com"],
      excludedResourceTypes: ["image", "main_frame"],
    },
  });
  assert.deepEqual(F.parseNetworkRule("||x.com^$important,subdocument").condition, { resourceTypes: ["sub_frame"] });
});

test("parseNetworkRule: bỏ qua rule không hỗ trợ (regex, $redirect, $csp, mẫu quá ngắn, chú thích, cosmetic)", async () => {
  const F = await load();
  for (const line of ["/banner[0-9]+/", "/ad", "|https://$script", "/popunder.$popup", "$popup,domain=a.com", "||x.com^$rewrite=abp-resource:blank-js", "||x.com^$redirect=noopjs", "||x.com^$csp=script-src",
    "! comment", "##.ad-box", "example.com##.ad", "||x.com^$domain=bad_domain", "||x.com^$removeparam=utm"]) {
    assert.equal(F.parseNetworkRule(line), null, line);
  }
});

test("parseNetworkRule: mẫu URL (đường dẫn, *, |, IP, $match-case, chỉ có tuỳ chọn + domain)", async () => {
  const F = await load();
  const condition = (line) => F.parseNetworkRule(line)?.condition ?? null;
  assert.deepEqual(condition("||x.com/Ads/banner.js"), { urlFilter: "||x.com/ads/banner.js" });
  assert.deepEqual(condition("/Ads/Top.js$match-case"), { urlFilter: "/Ads/Top.js", isUrlFilterCaseSensitive: true });
  assert.deepEqual(condition("*/qc-$1/*.gif|$image"), { urlFilter: "/qc-$1/*.gif|", resourceTypes: ["image"] });
  assert.deepEqual(condition("||23.109.87.42^$popup"), { urlFilter: "||23.109.87.42^", resourceTypes: ["main_frame"] });
  assert.deepEqual(condition("$script,third-party,domain=phim.vn"), { domainType: "thirdParty", resourceTypes: ["script"], initiatorDomains: ["phim.vn"] });
  assert.deepEqual(condition("/adsbox."), { urlFilter: "/adsbox." });
  assert.deepEqual(condition("/adsbox.$domain=google.*|b.com"), { urlFilter: "/adsbox.", initiatorDomains: ["b.com"] });
  assert.equal(condition("/adsbox.$domain=google.*"), null);
  assert.equal(condition("/adsbox.$domain=~google.*|~b.com"), null);
  assert.equal(F.parseNetworkRule("@@||youtube.com/get_video_info?").allow, true);
});

test("$badfilter gỡ đúng rule nó nhắm tới; $generichide → danh sách trang không ẩn theo selector chung", async () => {
  const F = await load();
  const rules = F.parseNetworkLines(["||a.com^$script", "||b.com^", "||a.com^$script,badfilter"]);
  assert.deepEqual(rules.map((r) => r.domain), ["b.com"]);
  const { noGeneric } = F.buildCosmetic(["@@||x.org^$generichide", "@@||laodong.vn^$elemhide", "@@||y.org^$script"]);
  assert.deepEqual(noGeneric, ["laodong.vn", "x.org"]);
});

test("parseNetworkRule: rule có path → urlFilter, nhưng bỏ hẳn rule path trên domain dịch vụ dùng chung (google.com/log)", async () => {
  const F = await load();
  assert.deepEqual(F.parseNetworkRule("||ads.example.com/ad/box.js^$script").condition,
    { resourceTypes: ["script"], urlFilter: "||ads.example.com/ad/box.js^" });
  assert.equal(F.parseNetworkRule("||google.com/log^$domain=~accounts.google.com"), null);
  assert.equal(F.parseNetworkRule("||googleapis.com/x/log^"), null);
  assert.equal(F.parseNetworkRule("||gstatic.com/log^"), null);
  assert.equal(F.parseNetworkRule("||blog.example.com/log^").condition.urlFilter, "||blog.example.com/log^");
});

// Safari bỏ qua khoá lạ: rule giới hạn đường dẫn mà sai khoá thì chặn cả tên miền (từng chặn cả claude.ai, chatgpt.com).
test("rule có path không bao giờ thành chặn cả tên miền; condition chỉ dùng khoá Safari hiểu", async () => {
  const F = await load();
  const rules = F.groupNetworkRules(["||claude.ai/sentry^", "||chatgpt.com/ces/v1/telemetry/intake^$ping,xmlhttprequest",
    "||ads.com^$third-party,script", "||x.com^$~image,domain=a.com|~b.com"].map(F.parseNetworkRule));
  const known = ["domainType", "requestDomains", "resourceTypes", "excludedResourceTypes", "urlFilter", "initiatorDomains", "excludedInitiatorDomains"];
  for (const r of rules) for (const key of Object.keys(r.condition)) assert.ok(known.includes(key), key);
  assert.deepEqual(rules.flatMap((r) => r.condition.requestDomains || []), ["ads.com", "x.com"]);
  assert.deepEqual(rules.map((r) => r.condition.urlFilter).filter(Boolean), ["||claude.ai/sentry^", "||claude.ai/sentry|",
    "||chatgpt.com/ces/v1/telemetry/intake^", "||chatgpt.com/ces/v1/telemetry/intake|"]);
  assert.equal(new Set(rules.map((r) => r.id)).size, rules.length);
});

test("groupNetworkRules: gộp domain cùng điều kiện vào requestDomains, tách khi vượt giới hạn, allow ưu tiên cao hơn", async () => {
  const F = await load();
  const parsed = [
    ...Array.from({ length: F.DOMAINS_PER_RULE + 5 }, (_, i) => ({ domain: `d${i}.com`, allow: false, condition: {} })),
    { domain: "t.com", allow: false, condition: { domainType: "thirdParty" } },
    { domain: "ok.com", allow: true, condition: {} },
    { domain: "d1.com", allow: false, condition: {} },
  ];
  const rules = F.groupNetworkRules(parsed);
  assert.deepEqual(rules.map((r) => [r.id, r.action.type, r.priority, r.condition.requestDomains.length, r.condition.domainType]), [
    [1, "block", 1, F.DOMAINS_PER_RULE, undefined],
    [2, "block", 1, 5, undefined],
    [3, "block", 1, 1, "thirdParty"],
    [4, "allow", 2, 1, undefined],
  ]);
});

test("selectorToken: token bắt buộc có trên trang; trong ngoặc không tính", async () => {
  const F = await load();
  assert.equal(F.selectorToken("#ad-top"), "#ad-top");
  assert.equal(F.selectorToken("div.ad-box > img"), ".ad-box");
  assert.equal(F.selectorToken("div:not(.content) > .sponsor"), ".sponsor");
  assert.equal(F.selectorToken("a[href^=\"https://ads.\"]"), null);
  assert.equal(F.selectorToken("AMP-AD"), null);
});

test("buildCosmetic: chung theo token, theo domain, ngoại lệ, bỏ cú pháp mở rộng", async () => {
  const F = await load();
  const c = F.buildCosmetic([
    "##.ad-box", "##.ad-box2", "#@#.ad-box2", "##a[href*=\"adclick\"]", "~safe.com##.banner-x",
    "news.vn,m.news.vn##.qc", "news.vn#@#.ad-box", "##.x:has-text(Sponsored)", "#?#.y:-abp-has(.z)", "! ##.comment",
  ]);
  assert.deepEqual(c.genericByToken, { ".ad-box": [".ad-box"], ".banner-x": [".banner-x"] });
  assert.deepEqual(c.genericAlways, ["a[href*=\"adclick\"]"]);
  assert.deepEqual(c.byDomain, { "m.news.vn": [".qc"], "news.vn": [".qc"] });
  assert.deepEqual(c.exceptions, { "news.vn": [".ad-box"], "safe.com": [".banner-x"] });
});

test("buildTrackerIndex: mỗi domain một nhóm, nhóm cụ thể thắng nhóm chung", async () => {
  const F = await load();
  const index = F.buildTrackerIndex({
    ads: ["a.com", "x.com"], analytics: ["b.com", "hotjar.com"], sessionReplay: ["hotjar.com"],
    fingerprinting: ["fpjs.io"], social: ["connect.facebook.net"],
  });
  assert.deepEqual(index, {
    ads: ["a.com", "x.com"], analytics: ["b.com"], social: ["connect.facebook.net"],
    fingerprinting: ["fpjs.io"], session_replay: ["hotjar.com"],
  });
});

test("parseDomainList: bỏ chú thích và dòng không phải domain", async () => {
  const F = await load();
  assert.deepEqual(F.parseDomainList("# c\nhotjar.com\n\nClarity.MS  # x\nnot a domain\n"), ["hotjar.com", "clarity.ms"]);
});
