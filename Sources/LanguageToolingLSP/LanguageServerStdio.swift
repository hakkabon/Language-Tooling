import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum LanguageServerStdio {
    /// Read independently of request work so $/cancelRequest can reach a busy
    /// provider. The scheduler still serializes all ordinary messages and writes.
    public static func run(process: @escaping @Sendable (Data) async -> [Data],
                           terminationStatus: @Sendable () async -> Int32?) async -> Int32 {
        var decoder = LSPFrameDecoder()
        let output = StdioOutput()
        let scheduler = LSPRequestScheduler(process: process, emit: { await output.write($0) })
        do {
            while let bytes = try await readChunk() {
                decoder.append(bytes)
                while let body = try decoder.next() {
                    let exiting = await scheduler.submit(body)
                    if exiting {
                        await scheduler.finish()
                        return await output.failed ? 1 : (await terminationStatus() ?? 1)
                    }
                    await scheduler.backpressure()
                }
            }
            try decoder.finish()
            await scheduler.finish()
            return await output.failed ? 1 : (await terminationStatus() ?? 0)
        } catch {
            await scheduler.finish()
            FileHandle.standardError.write(Data("Language server transport: \(error)\n".utf8))
            return 1
        }
    }
    /// Blocking pipe reads run on a dispatch worker, never a cooperative Swift
    /// executor. Fixed-length buffered reads would deadlock interactive clients.
    private static func readChunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                var bytes = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = bytes.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
                    if count < 0 && errno == EINTR { continue }
                    if count < 0 { continuation.resume(throwing: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)) }
                    else { continuation.resume(returning: count == 0 ? nil : Data(bytes.prefix(count))) }
                    return
                }
            }
        }
    }
}

private actor StdioOutput {
    private(set) var failed = false
    func write(_ messages: [Data]) {
        guard !failed else { return }
        do {
            for message in messages { try FileHandle.standardOutput.write(contentsOf: LSPFrameDecoder.encode(message)) }
        } catch { failed = true }
    }
}
