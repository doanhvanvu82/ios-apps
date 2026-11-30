---
description: "source.json chỉ cập nhật khi chạy workflow_dispatch với publish=true"
evidence:
  - path: ".github/workflows/build.yml"
    quote: "if: always() && github.ref == 'refs/heads/main' && github.event_name == 'workflow_dispatch' && inputs.publish && (needs.build.result == 'success' || inputs.reuse_last_build)"
  - path: ".github/workflows/build.yml"
    quote: "description: 'Publish lại bản build gần nhất, KHÔNG build lại (nhanh)'"
  - path: ".github/workflows/build.yml"
    quote: "name: ${{ inputs.reuse_last_build && 'ipa-latest' || format('ipa-{0}', github.run_number) }}"
---
Push lên `main` chỉ chạy job `build` (artifact `ipa-NN`), KHÔNG sinh `source/source.json` — job `publish` chỉ chạy với `workflow_dispatch` + `publish=true` trên main. Có thể dùng `reuse_last_build=true` để publish lại bản build gần nhất KHÔNG build lại (nhanh). App mới (vd VideoDownloader) vì vậy không tự xuất hiện trong source; phải chạy `gh workflow run build.yml -f publish=true -f scope=all` (token lấy từ `~/.git-credentials`, credential.helper=store) rồi chờ ~4 phút.
