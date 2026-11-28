#!/usr/bin/env python3
"""Vá mã game để chạy được trên WebGL (sửa bằng text trên mã C# đã dịch ngược).

1. Trên web không có steam_api: mọi lời gọi native của Steam ném DllNotFoundException.
   - SteamManager gọi Application.Quit() khi không tải được steam_api → bỏ lệnh Quit.
   - RestartAppIfNecessary → false, SteamAPI.Init() → false (Steamworks.NET).
   - RunCallbacks/Shutdown gọi mỗi frame trong Update (vd Logo.cs của Immoral-Bathhouse): ném lỗi
     mỗi frame → màn logo không bao giờ đi tiếp. Facepunch: chỉ gọi khi SteamClient.IsValid;
     Steamworks.NET: bỏ.
2. Application.dataPath trên WebGL là URL của trang ("http://…") → ghép làm đường dẫn file
   ra "/http:/…" → DirectoryNotFoundException khi lưu. Dùng persistentDataPath (IndexedDB).

3. GAMEHUB_FORCE_LOGS=1 (chỉ để gỡ lỗi): bỏ các dòng game tự tắt log (`Debug.unityLogger.logEnabled = false`)
   → console của gamehub-harness thấy được log của game.
4. Newtonsoft.Json.dll bản thường của game dùng Reflection.Emit (DynamicMethod) → IL2CPP ném
   PlatformNotSupportedException ngay lần (de)serialize đầu (Ritual-Summon: màn xám). Xoá DLL,
   dùng package com.unity.nuget.newtonsoft-json (Unity tự chọn bản AOT khi build IL2CPP).
6. Mã đọc StreamingAssets bằng API file (File/Directory/AssetBundle.LoadFromFile…): trên WebGL
   streamingAssetsPath là URL → DirectoryNotFoundException (Parasite Evil: Loc/*.csv, bundle
   1,3 GB). unity_build_webgl.sh gắn mọi tệp StreamingAssets vào /gamehub-sa (unity_lazyfs.js,
   đọc lazy theo Range) → trong các file đó đổi streamingAssetsPath thành "/gamehub-sa".
   File có dấu hiệu dùng URL (UnityWebRequest, WWW, Uri, file://) giữ nguyên.
7. Live2D Cubism: bản PC chỉ có Live2DCubismCore.dll (Windows) → DllNotFoundException trên WebGL.
   Chép Core cho WebGL (Live2DCubismCore.bc, archive tĩnh trong Cubism SDK for Unity, tự tải về
   workspace/live2d lần đầu) vào Assets/Plugins/WebGL và đổi DllImport sang "__Internal"
   (thư viện tĩnh trên WebGL; mã dịch ngược đã chốt hằng "Live2DCubismCore"; DLL dựng sẵn như
   Live2D.Cubism.dll được unity_build_webgl.sh đổi bằng rename_modref.cs).
5. GameFramework (UnityGameFramework) tạo module và Procedure theo tên kiểu (Type.GetType +
   Activator) → IL2CPP cắt mất các kiểu đó ("Can not find Game Framework module type …",
   Rebirth Mr Wang: màn đen). Ghi Assets/GameHub/link.xml giữ nguyên các assembly này.

Dùng: unity_webgl_runtime_fixes.py <thư-mục-project>   (chỉ sửa mã game: Assets/Scripts, Assets/Plugins)
"""
import json
import os
import re
import shutil
import subprocess
import tarfile
import sys
from pathlib import Path

ARGS = r"\((?:[^()]|\([^()]*\))*\)"  # (…) có thể lồng một cấp, vd ((AppId_t)123u)
STEAM_FIXES = [
    (r"\b(?:Steamworks\.)?(?:SteamClient|SteamAPI)\.RestartAppIfNecessary" + ARGS, "false"),
    # Đứng riêng thành câu lệnh thì "false;" không biên dịch được (CS0201) → bỏ hẳn.
    (r"(?<=[;{}])(\s*)(?:Steamworks\.)?SteamAPI\.Init\(\);", r"\1/* web: không có Steam */;"),
    # Dự án đã vá từ bản trước (SteamAPI.Init() → false) rồi build lại: sửa lại "false;" mồ côi.
    (r"(?m)^(\s*)false;(\s*)$", r"\1/* web: không có Steam */;\2"),
    (r"\b(?:Steamworks\.)?SteamAPI\.Init\(\)", "false"),
    (r"\b(?:Steamworks\.)?SteamAPI\.(?:RunCallbacks|Shutdown)\(\);", "/* web: không có Steam */;"),
    (r"(?<![.\w])(?<!IsValid\) )(?:Steamworks\.)?SteamClient\.(RunCallbacks|Shutdown)\(\);",
     r"if (Steamworks.SteamClient.IsValid) Steamworks.SteamClient.\1();"),
]

root = Path(sys.argv[1])
force_logs = os.environ.get("GAMEHUB_FORCE_LOGS") == "1"
FILE_API = re.compile(r"\b(?:File|Directory|FileInfo|DirectoryInfo|FileStream|StreamReader)\b|AssetBundle\.LoadFromFile")
URL_API = re.compile(r"UnityWebRequest|\bWWW\b|\bUri\b|file://")
steam = data_path = logs = streaming = 0
for base in (root / "Assets" / "Scripts", root / "Assets" / "Plugins"):
    for cs in base.rglob("*.cs") if base.is_dir() else []:
        text = cs.read_text(encoding="utf-8-sig", errors="replace")
        new = text
        if cs.name.startswith("SteamManager"):
            new, n = re.subn(r"\bApplication\.Quit\(\);", "/* web: không có Steam */;", new)
            steam += n
        for pattern, repl in STEAM_FIXES:
            new, n = re.subn(pattern, repl, new)
            steam += n
        new, n = re.subn(r"\bApplication\.dataPath\b", "Application.persistentDataPath", new)
        data_path += n
        if "Application.streamingAssetsPath" in new and FILE_API.search(new) and not URL_API.search(new):
            new, n = re.subn(r"\bApplication\.streamingAssetsPath\b", '"/gamehub-sa"', new)
            streaming += n
        if force_logs:
            new, n = re.subn(r"\bDebug\.unityLogger\.logEnabled\s*=\s*false\s*;", "/* GAMEHUB_FORCE_LOGS */;", new)
            logs += n
        if new != text:
            cs.write_text(new, encoding="utf-8")
print(f"[GameHub] runtime fixes: Steam {steam} chỗ, dataPath→persistentDataPath {data_path}, "
      f"streamingAssetsPath→/gamehub-sa {streaming}"
      + (f", bật lại log {logs}" if force_logs else ""))

for dll in (root / "Assets").rglob("Newtonsoft.Json.dll"):
    if b"DynamicMethod" not in dll.read_bytes():
        continue
    for f in (dll, dll.with_name(dll.name + ".meta")):
        f.unlink(missing_ok=True)
    manifest_path = root / "Packages" / "manifest.json"
    manifest = json.loads(manifest_path.read_text())
    manifest.setdefault("dependencies", {})["com.unity.nuget.newtonsoft-json"] = "3.2.1"
    manifest_path.write_text(json.dumps(manifest, indent=2))
    print(f"[GameHub] runtime fixes: {dll.relative_to(root)} → package newtonsoft-json (AOT)")

if any((root / "Assets").rglob("GameFramework.dll")):
    link = root / "Assets" / "GameHub" / "link.xml"
    link.parent.mkdir(parents=True, exist_ok=True)
    link.write_text("<linker>\n" + "".join(
        f'  <assembly fullname="{a}" preserve="all"/>\n'
        for a in ("GameFramework", "UnityGameFramework.Runtime", "Assembly-CSharp")) + "</linker>\n")
    print("[GameHub] runtime fixes: GameFramework → link.xml giữ nguyên kiểu tạo bằng reflection")

LIVE2D_SDK_URL = "https://cubism.live2d.com/sdk-unity/bin/CubismSdkForUnity-5-r.4.2.unitypackage"
LIVE2D_DIR = Path(__file__).resolve().parent.parent / "workspace" / "live2d"
LIVE2D_LIB = "Assets/Live2D/Cubism/Plugins/Experimental/Emscripten/latest/Live2DCubismCore.bc"


def live2d_core():
    """Live2DCubismCore.bc (+ .meta bật cho WebGL) từ Cubism SDK for Unity, tải một lần."""
    lib = LIVE2D_DIR / "Live2DCubismCore.bc"
    if lib.is_file():
        return lib
    LIVE2D_DIR.mkdir(parents=True, exist_ok=True)
    pkg = LIVE2D_DIR / "sdk.unitypackage"
    if not pkg.is_file():
        subprocess.run(["curl", "-sSfL", "-o", str(pkg), LIVE2D_SDK_URL], check=True)
    with tarfile.open(pkg) as tar:
        for m in tar.getmembers():
            if m.name.endswith("/pathname") and tar.extractfile(m).read().decode().strip() == LIVE2D_LIB:
                guid = os.path.dirname(m.name)
                lib.write_bytes(tar.extractfile(guid + "/asset").read())
                lib.with_name(lib.name + ".meta").write_bytes(tar.extractfile(guid + "/asset.meta").read())
                return lib
    raise RuntimeError("Không thấy " + LIVE2D_LIB + " trong Cubism SDK")


live2d_src = [cs for base in (root / "Assets" / "Scripts", root / "Assets" / "Plugins") if base.is_dir()
              for cs in base.rglob("*.cs") if "Live2DCubismCore" in cs.read_text(encoding="utf-8-sig", errors="replace")]
live2d_dll = [d for d in (root / "Assets").rglob("*.dll") if b"Live2DCubismCore" in d.read_bytes()]
if live2d_src or live2d_dll:
    n = 0
    for cs in live2d_src:
        text = cs.read_text(encoding="utf-8-sig", errors="replace")
        new = text.replace('"Live2DCubismCore"', '"__Internal"')
        if new != text:
            cs.write_text(new, encoding="utf-8")
            n += 1
    dest = root / "Assets" / "Plugins" / "WebGL"
    dest.mkdir(parents=True, exist_ok=True)
    lib = live2d_core()
    shutil.copy2(lib, dest / lib.name)
    shutil.copy2(lib.with_name(lib.name + ".meta"), dest / (lib.name + ".meta"))
    print(f"[GameHub] runtime fixes: Live2D Cubism Core cho WebGL + DllImport __Internal ({n} file .cs, "
          f"{len(live2d_dll)} DLL — unity_build_webgl.sh đổi tên trong DLL)")
