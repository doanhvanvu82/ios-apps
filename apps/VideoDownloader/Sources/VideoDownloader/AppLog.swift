import Foundation

/// Logging hệ thống: ghi ra file trong Documents/Logs/<ngày>.log.
/// Dùng: `AppLog.info("message")`, `AppLog.error("message")`, v.v.
/// Lấy log: cắm USB → `toolkit/pull_app_logs.sh vn.vudv.videodownloader`
/// Trên Linux (harness): dùng print + ghi file trong thư mục tạm

#if os(iOS) || os(macOS)
import OSLog
private let _logger = Logger(subsystem: "vn.vudv.videodownloader", category: "general")
#endif

enum AppLog {
    private static let fileQueue = DispatchQueue(label: "vn.vudv.videodownloader.log.file", qos: .utility)
    private static var currentLogFile: URL?

    static func start() {
        // Create log directory
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let logsDir = documentsURL.appendingPathComponent("Logs", isDirectory: true)

        try? fileManager.createDirectory(at: logsDir, withIntermediateDirectories: true)

        // Create today's log file
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let fileName = "\(formatter.string(from: Date())).log"
        currentLogFile = logsDir.appendingPathComponent(fileName)

        // Log app launch
        info("========== App launched ==========")
    }

    static func debug(_ message: String, file: String = #fileID, line: Int = #line, function: String = #function) {
        log(level: "DEBUG", message: message, file: file, line: line, function: function)
    }

    static func info(_ message: String, file: String = #fileID, line: Int = #line, function: String = #function) {
        log(level: "INFO", message: message, file: file, line: line, function: function)
    }

    static func warning(_ message: String, file: String = #fileID, line: Int = #line, function: String = #function) {
        log(level: "WARN", message: message, file: file, line: line, function: function)
    }

    static func error(_ message: String, file: String = #fileID, line: Int = #line, function: String = #function) {
        log(level: "ERROR", message: message, file: file, line: line, function: function)
    }

    static func fault(_ message: String, file: String = #fileID, line: Int = #line, function: String = #function) {
        log(level: "FAULT", message: message, file: file, line: line, function: function)
    }

    private static func log(level: String, message: String, file: String, line: Int, function: String) {
        let shortFile = (file as NSString).lastPathComponent
        let formatted = "[\(shortFile):\(line)] \(function): \(message)"
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(timestamp) [\(level)] \(formatted)"

        #if os(iOS) || os(macOS)
        // OSLog (hiện trong Console.app khi cắm máy)
        let osLogType: OSLogType
        switch level {
        case "DEBUG": osLogType = .debug
        case "INFO": osLogType = .info
        case "WARN": osLogType = .default
        case "ERROR": osLogType = .error
        case "FAULT": osLogType = .fault
        default: osLogType = .default
        }
        _logger.log(level: osLogType, "\(formatted, privacy: .public)")
        #else
        // Linux: print to stdout
        print(line)
        #endif

        // File log (lấy được qua USB)
        fileQueue.async {
            guard let logFile = currentLogFile else { return }
            let lineWithNewline = line + "\n"
            if let data = lineWithNewline.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: logFile.path) {
                    if let handle = try? FileHandle(forWritingTo: logFile) {
                        handle.seekToEndOfFile()
                        handle.write(data)
                        try? handle.close()
                    }
                } else {
                    try? data.write(to: logFile)
                }
            }
        }
    }
}
