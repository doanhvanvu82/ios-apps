#!/usr/bin/env python3
"""Đổi build target của AssetBundle bản PC (Windows/Linux/macOS) thành WebGL.

Unity WebGL từ chối bundle build cho target khác ("The AssetBundle … can't be loaded
because it was not built with the right version or build target") dù dữ liệu dùng
được: shader trong bundle Windows thường là shader built-in/của project, WebGL tự
tìm bản tương ứng; texture DXT được Unity giải nén khi GPU không hỗ trợ.
Trường target nằm ngay sau chuỗi version Unity trong metadata của từng
SerializedFile → giải nén bundle, sửa int đó, nén lại LZ4 theo khối (đọc ngẫu
nhiên được, cần cho đọc lazy qua unity_lazyfs.js).

Dùng (cần UnityPy): unity_retarget_bundles.py <thư-mục> → sửa tại chỗ mọi AssetBundle bên trong
(nhận theo magic "UnityFS", không theo đuôi: Parasite Evil đặt tên bundle không đuôi).
"""
import os
import struct
import sys
from pathlib import Path

import UnityPy

PC_TARGETS = {2, 5, 19, 24, 27}  # OSX, Win, Win64, Linux64, OSXUniversal
WEBGL = 20


def retarget(path: Path) -> bool:
    env = UnityPy.load(str(path))
    bundle = env.file
    serialized = [f for f in bundle.files.values() if hasattr(f, "target_platform")]
    old = {int(f.target_platform) for f in serialized} & PC_TARGETS
    if not old:
        return False
    raw = bytearray(bundle.save(packer="none"))
    patched = 0
    for version in {f.unity_version for f in serialized}:
        marker = version.encode() + b"\0"
        i = raw.find(marker)
        while i >= 0:
            j = i + len(marker)
            for fmt in ("<i", ">i"):
                if struct.unpack_from(fmt, raw, j)[0] in old:
                    struct.pack_into(fmt, raw, j, WEBGL)
                    patched += 1
                    break
            i = raw.find(marker, j)
    if patched < len(serialized):
        raise RuntimeError(f"{path.name}: chỉ sửa được {patched}/{len(serialized)} SerializedFile")
    out = UnityPy.load(bytes(raw)).file.save(packer="lz4")
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_bytes(out)
    os.replace(tmp, path)
    return True


if __name__ == "__main__":
    changed = 0
    for p in sorted(Path(sys.argv[1]).rglob("*")):
        if not p.is_file():
            continue
        with open(p, "rb") as fh:
            if fh.read(8) != b"UnityFS\0":
                continue
        try:
            changed += retarget(p)
        except Exception as e:  # bundle lạ (mã hoá, định dạng cũ): để nguyên
            print(f"  ! {p.name}: {e}")
    print(f"[GameHub] retarget bundle → WebGL: {changed} tệp")
