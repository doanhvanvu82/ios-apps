---
description: "Phân biệt \"file bị git add rồi bỏ stage\" với \"VS Code snapshot ghi blob\" khi repo báo nhiều thay đổi chưa commit"
evidence:
  - path: ".git/logs/HEAD"
    quote: "39637f75f917a2d27c5bd1f508f61b71218105ae 39637f75f917a2d27c5bd1f508f61b71218105ae Doanh Vu <vu.dv@ignify.co> 1794494845 +0700   reset: moving to HEAD"
  - path: ".git/logs/HEAD"
    quote: "d1478c53caa57724c63c54f63dc4a1c460eab13b df934b45c992f93e650da77da950909d3f7b1ac6 Doanh Vu <vu.dv@ignify.co> 1794971642 +0700   commit: build: cập nhật source.json 2026-11-18T03:14Z"
---
VS Code (Copilot Chat `workspaceSnapshot`) ghi blob vào `.git/objects` mỗi lần mở workspace mà KHÔNG hề đụng `.git/index` — trông giống đã `git add` nhưng index vẫn sạch. Muốn biết thay đổi có bị mất do reset không: `git reflog` (soft reset sẽ có entry "reset:"), `stat .git/index` (mtime = thời điểm commit cuối ⇒ chưa từng stage), và mtime file trên đĩa (hard reset sẽ ghi lại file). Không kết luận "mất code" khi reflog không có reset sau commit cuối.
