---
description: "Bẫy declarativeNetRequest của Safari: khoá lạ bị bỏ qua, `^` không khớp cuối URL, trần 150.000 rule"
evidence:
  - path: "apps/AdsBlocker/tools/build-filters.mjs"
    quote: "const variants = urlFilter?.endsWith(\"^\") ? [condition, { ...condition, urlFilter: urlFilter.replace(/\\^$/, \"|\") }] : [condition];"
  - path: "apps/AdsBlocker/tools/build-filters.mjs"
    quote: "const MAX_COMPILED_RULES = 145000;"
---
Theo mã WebKit, khoá lạ trong `condition` bị bỏ qua, không báo lỗi: sai tên khoá giới hạn đường dẫn thì rule chặn cả tên miền (AdsBlocker ≤ 1.83 bị vậy với claude.ai). `^` của Safari không khớp cuối URL nên cần thêm bản kết thúc bằng `|`. Mỗi `requestDomains` bung thành một rule, một danh sách quá 150.000 rule thì bị từ chối toàn bộ; kiểm tra bằng `tests/webkit-compile.py`.
