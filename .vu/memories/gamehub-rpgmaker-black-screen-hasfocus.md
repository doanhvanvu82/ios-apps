---
description: "GameHub: RPG Maker MZ kẹt màn đen do document.hasFocus() false trong WKWebView"
evidence:
  - path: "apps/GameHub/Sources/GameHub/PageScripts.swift"
    quote: "// → RPG Maker MV/MZ (SceneManager.isGameActive) tưởng game ở nền, không update\n// scene → kẹt màn đen ở Scene_Splash/Scene_Title. Chỉ vá cho RPG Maker để"
  - path: "apps/GameHub/Sources/GameHub/PageScripts.swift"
    quote: "document.hasFocus = function() { return true; };"
---
Game RPG Maker MV/MZ trong GameHub kẹt màn đen ở Scene_Splash/Scene_Title là do WKWebView trả `document.hasFocus() === false`, nên MZ `SceneManager.isGameActive()` tưởng game ở nền và không update scene. Fix: `PageScripts.focusShim` ép `document.hasFocus = () => true`, chỉ chèn cho `.rpgMakerMV`. Log `[mem]` đứng ở tex 0 + audio 0 là dấu hiệu điển hình.
