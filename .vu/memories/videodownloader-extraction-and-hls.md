---
description: "Cách VideoDownloader tổ chức extraction/HLS và các bộ test"
evidence:
  - path: "apps/VideoDownloader/Package.swift"
    quote: ".copy(\"Media/extraction.js\"),"
  - path: "apps/VideoDownloader/Sources/VideoDownloader/ExtractionScript.swift"
    quote: "guard let url = Bundle.module.url(forResource: \"extraction\", withExtension: \"js\"),"
  - path: "apps/VideoDownloader/tools/videodownloader-harness/Sources/videodownloader-harness/main.swift"
    quote: "let script = MediaExtraction.script(earlyPass: false, messageHandler: \"window.sendExtractionResult(data);\")"
---
VideoDownloader dùng chung `Media/extraction.js` cho app (resource qua `Bundle.module`) và harness Linux (đọc thẳng file, thay handler message bằng `sendExtractionResult`) — sửa script là sửa một chỗ, đừng tạo bản sao trong harness. HLS tải bằng `HLSDownloader` (segment song song, AES-128, ghép; iOS remux bằng AVFoundation, Linux test bằng fixture ffmpeg + openssl vì không có CommonCrypto). Test: `tools/hls-test/run.sh`, `tools/html-extractor-test/run.sh`, harness `tools/videodownloader-harness/run.py`.
