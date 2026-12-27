---
description: "Debug WebView GameHub trên iPhone bằng isInspectable + iphone-control web_eval"
evidence:
  - path: "apps/GameHub/Sources/GameHub/GameWebView.swift"
    quote: "// Cho phép Web Inspector (iphone-control web_targets/web_eval) đọc/chạy JS trong game.\nwebview.isInspectable = true"
---
Muốn soi biến JS trong WebView của GameHub trên iPhone: bật `webview.isInspectable = true` (GameWebView.swift), cài lại app rồi dùng MCP iphone-control `web_targets` + `web_eval` (không cần WDA). Cũng cần bật Web Inspector trên Safari iOS. App mặc định không bật cờ này nên `web_targets` trống.
