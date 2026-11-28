#!/usr/bin/env python3
"""Đổi VideoPlayer dùng asset VideoClip sang phát theo URL (StreamingAssets).

Unity WebGL không phát được VideoClip asset (chỉ phát video theo URL) → nền/cutscene video
đen xì (vd NTR_Kazoku: "BG Video" ở màn title). Với mỗi VideoPlayer có m_DataSource: 0 và
m_VideoClip trỏ tới tệp video trong Assets: chép tệp vào Assets/StreamingAssets/GameHubVideo/,
đặt m_DataSource: 1 + m_Url tương đối so với index.html, bỏ m_VideoClip.

Video không phải MP4 (WebM VP8/VP9, MOV…) được chuyển sang MP4 H.264 baseline + AAC bằng ffmpeg:
WebKit iOS không chắc giải mã WebM, và video lỗi thì game đợi "video kết thúc" mãi (Immoral
Bathhouse: logo ButterCat_Logo.webm → màn đen).

Mã game gán clip lúc chạy (`videoPlayer.clip = clips[i]; videoPlayer.Prepare();` — Shame Chain:
prepareCompleted không bao giờ đến → màn đen): mọi video trong Assets được xuất ra
GameHubVideo/<tên>.mp4, và các lệnh gán `.clip` cho biến/field kiểu VideoPlayer đổi thành
GameHubVideo.SetClip(player, clip) (Assets/Scripts/GameHub/GameHubVideo.cs) → phát theo URL.

Dùng: unity_videoclip_to_url.py <ExportedProject>
"""
import os
import re
import shutil
import subprocess
import sys

ASSET_EXT = (".unity", ".prefab")
VIDEO_EXT = (".mp4", ".webm", ".mov", ".m4v")
BLOCK = re.compile(r"(--- !u!328 &\d+\nVideoPlayer:\n.*?)(?=^--- |\Z)", re.S | re.M)
CLIP = re.compile(r"^  m_VideoClip: \{fileID: \d+, guid: (\w+), type: 3\}$", re.M)


def video_by_guid(assets):
    found = {}
    for dp, _, fns in os.walk(assets):
        for fn in fns:
            if fn.lower().endswith(VIDEO_EXT) and os.path.isfile(os.path.join(dp, fn + ".meta")):
                meta = open(os.path.join(dp, fn + ".meta"), encoding="utf-8", errors="ignore").read()
                found[re.search(r"^guid:\s*(\w+)", meta, re.M).group(1)] = os.path.join(dp, fn)
    return found


def publish(src, dest):
    """Chép video vào GameHubVideo/ (MP4 H.264 nếu nguồn không phải .mp4) → tên tệp đích."""
    os.makedirs(dest, exist_ok=True)
    name = os.path.basename(src)
    if name.lower().endswith(".mp4"):
        out = os.path.join(dest, name)
        # Video đã nằm sẵn trong StreamingAssets/GameHubVideo (game tự có) → không chép đè chính nó.
        if os.path.abspath(src) != os.path.abspath(out):
            shutil.copy2(src, out)
        return name
    name = os.path.splitext(name)[0] + ".mp4"
    out = os.path.join(dest, name)
    if not os.path.isfile(out):
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", src,
                        "-c:v", "libx264", "-profile:v", "baseline", "-pix_fmt", "yuv420p", "-crf", "23",
                        "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart", out + ".tmp.mp4"], check=True)
        os.replace(out + ".tmp.mp4", out)
    return name


HELPER = """// GameHub (unity_videoclip_to_url.py): WebGL không phát VideoClip asset, chỉ phát theo URL.
using UnityEngine;
using UnityEngine.Video;

public static class GameHubVideo
{
    public static void SetClip(VideoPlayer player, VideoClip clip)
    {
        if (player == null) return;
        if (clip == null) { player.clip = null; return; }
        SetName(player, clip.name);
    }

    // WebGL không có VideoClip: Resources.Load<VideoClip>(…) trả null. Dùng chính đường dẫn
    // Resources của clip (vd "video/a00_0") để phát tệp đã tách sang StreamingAssets/GameHubVideo.
    public static void SetResource(VideoPlayer player, string resourcePath)
    {
        if (player == null) return;
        if (string.IsNullOrEmpty(resourcePath)) { player.clip = null; return; }
        int slash = resourcePath.LastIndexOf('/');
        SetName(player, slash >= 0 ? resourcePath.Substring(slash + 1) : resourcePath);
    }

    static void SetName(VideoPlayer player, string name)
    {
        player.source = VideoSource.Url;
        player.url = Application.streamingAssetsPath + "/GameHubVideo/" + System.Uri.EscapeDataString(name) + ".mp4";
    }
}
"""
PLAYER_DECL = re.compile(r"\b(?:VideoPlayer(?:\[\])?|List<VideoPlayer>)\s+(\w+)\s*[;=,)]")


def patch_scripts(assets):
    """`<VideoPlayer>.clip = x;` → `GameHubVideo.SetClip(<VideoPlayer>, x);` → số chỗ đã đổi."""
    n = 0
    for dp, _, fns in os.walk(os.path.join(assets, "Scripts")):
        for fn in fns:
            if not fn.endswith(".cs"):
                continue
            path = os.path.join(dp, fn)
            text = open(path, encoding="utf-8-sig", errors="ignore").read()
            names = set(PLAYER_DECL.findall(text))
            if not names:
                continue
            target = r"((?:this\.|base\.)?(?:" + "|".join(map(re.escape, sorted(names))) + r")(?:\[[^\]]+\])?)"
            new, k = re.subn(r"(?<![\w.])" + target + r"\.clip\s*=\s*([^;=][^;]*);", r"GameHubVideo.SetClip(\1, \2);", text)
            # Game nạp clip qua Resources (WebGL trả null) → chuyển sang SetResource(đường dẫn).
            new, k2 = re.subn(
                r"GameHubVideo\.SetClip\(\s*([^,()]+)\s*,\s*Resources\.Load<VideoClip>\s*\(((?:[^()]|\([^()]*\))*)\)\s*\)",
                r"GameHubVideo.SetResource(\1, \2)", new)
            k += k2
            if k:
                open(path + ".tmp", "w", encoding="utf-8").write(new)
                os.replace(path + ".tmp", path)
                n += k
    return n


def main():
    project = os.path.abspath(sys.argv[1])
    assets = os.path.join(project, "Assets")
    videos = video_by_guid(assets)
    if not videos:
        return
    dest = os.path.join(assets, "StreamingAssets", "GameHubVideo")
    fixed = 0

    for dp, _, fns in os.walk(assets):
        for fn in fns:
            if not fn.endswith(ASSET_EXT):
                continue
            path = os.path.join(dp, fn)
            text = open(path, encoding="utf-8", errors="ignore").read()
            if "VideoPlayer:" not in text:
                continue

            def patch(m):
                nonlocal fixed
                block = m.group(1)
                clip = CLIP.search(block)
                src = clip and videos.get(clip.group(1))
                if not src or "  m_DataSource: 0\n" not in block:
                    return block
                name = publish(src, dest)
                block = block.replace("  m_DataSource: 0\n", "  m_DataSource: 1\n")
                block = CLIP.sub("  m_VideoClip: {fileID: 0}", block)
                block = re.sub(r"^  m_Url:.*$", "  m_Url: StreamingAssets/GameHubVideo/" + name, block, flags=re.M)
                fixed += 1
                return block

            new = BLOCK.sub(patch, text)
            if new != text:
                open(path + ".tmp", "w", encoding="utf-8").write(new)
                os.replace(path + ".tmp", path)
    if fixed:
        print(f"✅ VideoClip: đổi {fixed} VideoPlayer sang URL StreamingAssets (WebGL không phát VideoClip asset)")
    scripted = patch_scripts(assets)
    if scripted:
        for src in videos.values():
            publish(src, dest)
        helper = os.path.join(assets, "Scripts", "GameHub", "GameHubVideo.cs")
        os.makedirs(os.path.dirname(helper), exist_ok=True)
        open(helper, "w", encoding="utf-8").write(HELPER)
        print(f"✅ VideoClip: {scripted} lệnh gán .clip trong mã → GameHubVideo.SetClip, xuất {len(videos)} video")


if __name__ == "__main__":
    main()
