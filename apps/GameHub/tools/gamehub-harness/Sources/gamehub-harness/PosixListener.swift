import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Listener TCP trên 127.0.0.1 thay cho `NWListener` (Linux không có Network.framework).
/// Như app: mỗi kết nối chỉ đọc gói đầu (≤ 16 KB), trả lời rồi đóng.
enum PosixListener {
    static func start(_ server: LocalWebServer, port: UInt16) throws {
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw LocalWebServer.ServerError.couldNotBind }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 128) == 0 else {
            close(fd)
            throw LocalWebServer.ServerError.couldNotBind
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        server.port = UInt16(bigEndian: addr.sin_port)

        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                DispatchQueue.global().async {
                    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
                    let n = recv(client, &buffer, buffer.count, 0)
                    guard n > 0 else {
                        close(client)
                        return
                    }
                    server.handle(request: Data(buffer[0..<n]), on: SocketConnection(fd: client))
                }
            }
        }
    }
}

private final class SocketConnection: HTTPConnection {
    private let fd: Int32
    private var closed = false

    init(fd: Int32) { self.fd = fd }

    func send(_ data: Data, then next: @escaping () -> Void) {
        let ok = data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Glibc.send(fd, raw.baseAddress! + offset, raw.count - offset, Int32(MSG_NOSIGNAL))
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard ok else {
            close()
            return
        }
        // Async: FileStreamer gọi send lồng nhau theo từng chunk — gọi thẳng sẽ tràn stack với file lớn.
        DispatchQueue.global().async(execute: next)
    }

    func close() {
        guard !closed else { return }
        closed = true
        shutdown(fd, Int32(SHUT_RDWR))
        Glibc.close(fd)
    }
}
