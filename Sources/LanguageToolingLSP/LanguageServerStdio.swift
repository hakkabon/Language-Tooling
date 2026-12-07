import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum LanguageServerStdio {
    /// Process complete frames serially so diagnostics cannot overtake edits.
    /// POSIX read returns available pipe bytes; buffered fixed-length reads can
    /// deadlock an interactive client waiting for initialize's reply.
    public static func run(process: @Sendable (Data) async -> [Data],
                           terminationStatus: @Sendable () async -> Int32?) async -> Int32 {
        var decoder = LSPFrameDecoder()
        do {
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = bytes.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if count == 0 { break }
                decoder.append(Data(bytes.prefix(count)))
                while let body = try decoder.next() {
                    for response in await process(body) {
                        try FileHandle.standardOutput.write(contentsOf: LSPFrameDecoder.encode(response))
                    }
                    if let status = await terminationStatus() { return status }
                }
            }
            try decoder.finish()
            return await terminationStatus() ?? 0
        } catch {
            // stdout belongs exclusively to framed protocol traffic.
            FileHandle.standardError.write(Data("Language server transport: \(error)\n".utf8))
            return 1
        }
    }
}
