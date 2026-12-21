import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#else
#if canImport(Glibc)
import Glibc
#endif
#endif

/// AES-128-CBC giải mã cho segment HLS.
/// iOS: CommonCrypto. Linux (test): gọi `openssl enc` qua Process để test logic HLS thật.
enum AES128CBC {
    static func decrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == 16, iv.count == 16 else { return nil }
        #if canImport(CommonCrypto)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let status = out.withUnsafeMutableBytes { outBuf in
            data.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBuf.baseAddress, key.count, ivBuf.baseAddress,
                                inBuf.baseAddress, data.count, outBuf.baseAddress, outBuf.count, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return out.prefix(moved)
        #else
        return decryptWithOpenSSL(data, key: key, iv: iv)
        #endif
    }

    #if !canImport(CommonCrypto)
    /// Chỉ dùng cho test trên Linux: `openssl enc -d -aes-128-cbc`.
    private static func decryptWithOpenSSL(_ data: Data, key: Data, iv: Data) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["enc", "-d", "-aes-128-cbc",
                             "-K", key.map { String(format: "%02x", $0) }.joined(),
                             "-iv", iv.map { String(format: "%02x", $0) }.joined()]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        input.fileHandleForWriting.write(data)
        try? input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? result : nil
    }
    #endif
}
