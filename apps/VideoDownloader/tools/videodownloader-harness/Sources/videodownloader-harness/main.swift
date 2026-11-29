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

// Reuse VideoExtractor's extraction script
let extractor = VideoExtractor.shared
let script = extractor.extractionScript

// Hostname-based extractor selection (same logic as VideoExtractor)
let (selectedExtractor, hostname) = extractor.analyzeURL(url)

var row: [String: Any] = [
    "url": url.absoluteString,
    "hostname": hostname,
    "extractor": selectedExtractor,
    "script": script,
    "waitFor": ["videoExtractor"],
    "timeout": 30000  // ms
]

if outputJSON {
    emit(row)
} else {
    // Human readable
    print("URL: \(url.absoluteString)")
    print("Extractor: \(selectedExtractor)")
    print("Script length: \(script.count) chars")
    print("--- SCRIPT START ---")
    print(script)
    print("--- SCRIPT END ---")
}

// No need for dispatchMain() - just exit
exit(0)
