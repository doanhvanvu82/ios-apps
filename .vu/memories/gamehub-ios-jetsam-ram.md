---
description: "GameHub chống iOS jetsam: cap DPR không dưới độ phân giải màn hình + reload khi WebContent bị kill"
evidence:
  - path: "apps/GameHub/Sources/GameHub/PageScripts.swift"
    quote: "var r = real * sw / vw;\n            return r < real ? r : real;"
  - path: "apps/GameHub/Sources/GameHub/GameWebView.swift"
    quote: "onWebProcessTerminated?()\n            webView.reload()"
---
GameHub bị iOS jetsam kill WebContent khi nhiều app nằm trong RAM (log "WebKit giết tiến trình web (hết RAM)"). `GameWebView` gọi `webView.reload()` trong `webViewWebContentProcessDidTerminate` (trước chỉ log, không reload → kẹt màn đen) kèm `LoadProgress.restart`. `PageScripts.pixelRatioCap` chỉ hạ devicePixelRatio khi canvas vượt độ phân giải vật lý màn hình, KHÔNG hạ dưới màn hình (tránh mờ); texture Godot giảm 465 texture (~1.7 GB) nhờ `gamehub_texture.js`, lỗi harness Linux trả 28 byte do symlink đã sửa bằng `resolvingSymlinksInPath()`.
