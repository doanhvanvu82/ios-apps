import Foundation
import VideoExtraction

// videodownloader-harness <URL> [--json]
// In JSON: {"url": "...", "script": "<extraction JS>", "waitFor": ["videoExtractor"]}

func emit(_ row: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

func emitError(_ message: String, code: Int32 = 1) -> Never {
    emit(["error": message])
    exit(code)
    fatalError()  // unreachable
}

let args = Array(CommandLine.arguments.dropFirst())
var outputJSON = false
var filteredArgs = args
if let i = filteredArgs.firstIndex(of: "--json") {
    outputJSON = true
    filteredArgs.remove(at: i)
}
guard let urlString = filteredArgs.first, let url = URL(string: urlString) else {
    emitError("usage: videodownloader-harness <URL> [--json]")
}

// Dùng đúng Media/extraction.js của app (không có bản sao), thay handler WebKit bằng hàm của harness.
let script = MediaExtraction.script(earlyPass: false, messageHandler: "window.sendExtractionResult(data);")
let earlyScript = MediaExtraction.script(earlyPass: true, messageHandler: "window.sendExtractionResult(data);")
let hostname = url.host?.replacingOccurrences(of: "www.", with: "") ?? ""

var row: [String: Any] = [
    "url": url.absoluteString,
    "hostname": hostname,
    "extractor": "generic",
    "script": script,
    "earlyScript": earlyScript,
    "waitFor": ["videoExtractor"],
    "timeout": 40000  // ms: script theo dõi 10s sau documentEnd
]

if outputJSON {
    emit(row)
} else {
    // Human readable
    print("URL: \(url.absoluteString)")
    print("Script length: \(script.count) chars")
    print("--- SCRIPT START ---")
    print(script)
    print("--- SCRIPT END ---")
}

exit(0)
