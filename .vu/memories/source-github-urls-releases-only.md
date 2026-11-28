---
description: "Source.json trên GitHub phải trỏ Releases, URL raw IPA luôn 404"
evidence:
  - path: "toolkit/sidestore_source.py"
    quote: "for a in old.get(\"apps\", []):\n            merged.append(new_by_id.pop(a.get(\"bundleIdentifier\"), a))"
  - path: "toolkit/publish_github.sh"
    quote: "git add source/source.json"
  - path: ".gitignore"
    quote: "source/*.ipa\nsource/*.png"
---
Bẫy source.json trên GitHub: entry gộp từ source.prev.json (publish từng phần) được giữ NGUYÊN, nên nếu một lượt publish cũ từng chạy với base sai (raw.githubusercontent.../source/*.ipa — file bị .gitignore, luôn 404) thì URL chết sống sót qua mọi lần publish sau. Ksign đọc raw GitHub nên logo trống + "không tìm thấy" khi tải. Sau mỗi lần publish, kiểm tra mọi downloadURL/iconURL trong source.json phải là github.com/.../releases/download/builds/..., không được còn URL raw tới file IPA/png. Bản cũ trộn lẫn này đã có từ commit d562f28 (08/11/2026), chỉ Mangalate là trỏ Releases đúng.
