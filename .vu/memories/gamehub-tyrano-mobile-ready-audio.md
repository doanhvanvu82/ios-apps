---
description: "GameHub: TyranoBuilder mobile kẹt màn đen tới khi chạm — fix tự gọi readyAudio/nextOrder"
evidence:
  - path: "apps/GameHub/Sources/GameHub/PageScripts.swift"
    quote: "if (k.tmp.ready_audio !== false) return true;\nif (!k.stat || !k.stat.is_stop) return false;"
  - path: "apps/GameHub/Sources/GameHub/PageScripts.swift"
    quote: "if engine == .tyranoBuilder {\nscripts.append(Script(source: tyranoAutoUnlock, mainFrameOnly: true))\n}"
---
TyranoBuilder trong GameHub trên iOS kẹt màn đen ở @playse dòng đầu vì `tmp.ready_audio=false` (Tyrano chờ 1 cú chạm để mở khoá AudioContext trên mobile). Fix: `PageScripts.tyranoAutoUnlock` (chỉ chèn cho `.tyranoBuilder`) gọi `TYRANO.kag.readyAudio()` + `tmp.ready_audio = true` + `ftag.nextOrder()`, lặp 150ms tới khi chạy.
