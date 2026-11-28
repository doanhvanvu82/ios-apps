import Foundation

// gamehub-harness <thư-mục-game> [--port N]
// Nhận diện + chuẩn bị game y như app (EngineDetector, GameLaunch), mở LocalWebServer
// trên 127.0.0.1 rồi in MỘT dòng JSON ra stdout:
// {"playable", "engine", "name", "reason", "url", "scripts": [{"source", "mainFrameOnly"}]}
// Server chạy tới khi tiến trình bị dừng.

func emit(_ row: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

var args = Array(CommandLine.arguments.dropFirst())
var requestedPort: UInt16?
if let i = args.firstIndex(of: "--port"), i + 1 < args.count {
    requestedPort = UInt16(args[i + 1])
    args.removeSubrange(i...i + 1)
}
guard let path = args.first else {
    FileHandle.standardError.write(Data("usage: gamehub-harness <thư-mục-game> [--port N]\n".utf8))
    exit(2)
}

let gameDir = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
let folderName = gameDir.lastPathComponent
let detected = EngineDetector.detect(in: gameDir)
let engine = detected.engine
var row: [String: Any] = [
    "engine": engine.rawValue,
    "name": engine.displayName,
    "playable": engine.isPlayable,
    "reason": engine.unsupportedReason ?? "",
]
guard engine.isPlayable else {
    emit(row)
    exit(0)
}

do {
    let launch = try GameLaunch.prepare(gameDir: gameDir, engine: engine, entryPath: detected.entryPath,
                                        isAsar: detected.isAsar, folderName: folderName,
                                        title: folderName.replacingOccurrences(of: "_", with: " "))
    let server = LocalWebServer(root: launch.root)
    do {
        try PosixListener.start(server, port: requestedPort ?? LocalWebServer.stablePort(for: folderName))
    } catch {
        try PosixListener.start(server, port: 0)
    }
    row["url"] = "http://127.0.0.1:\(server.port)\(launch.entry)"
    row["scripts"] = PageScripts.all(engine: engine).map { ["source": $0.source, "mainFrameOnly": $0.mainFrameOnly] }
    emit(row)
} catch {
    row["playable"] = false
    row["reason"] = error.localizedDescription
    emit(row)
    exit(1)
}

dispatchMain()
