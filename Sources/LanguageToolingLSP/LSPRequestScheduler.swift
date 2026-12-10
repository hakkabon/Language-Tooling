import Foundation
import CoreFoundation

/// Orders all document work while receiving cancellation independently. A
/// cancelled query keeps its place until its provider finishes/cooperates, so
/// an edit can never race mutable analysis. Every request still gets one reply.
public actor LSPRequestScheduler {
    private enum ID: Hashable, Sendable {
        case string(String), integer(Int)
        init?(_ raw: Any?) {
            if let string = raw as? String { self = .string(string); return }
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
                  number.doubleValue >= Double(Int.min), number.doubleValue < Double(Int.max) else { return nil }
            self = .integer(number.intValue)
        }
        var wire: Any { switch self { case .string(let x): x; case .integer(let x): x } }
    }
    private let process: @Sendable (Data) async -> [Data]
    private let emit: @Sendable ([Data]) async -> Void
    private var tail: Task<Void, Never>?
    private var requests: [ID: Task<Void, Never>] = [:]
    private var pendingBytes = 0
    private var pendingCount = 0
    public init(process: @escaping @Sendable (Data) async -> [Data], emit: @escaping @Sendable ([Data]) async -> Void) {
        self.process = process; self.emit = emit
    }
    /// Returns true for exit so a pipe client need not close stdin to terminate.
    @discardableResult public func submit(_ body: Data) async -> Bool {
        let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let valid = message?["jsonrpc"] as? String == "2.0"
        let method = message?["method"] as? String
        if valid, method == "$/cancelRequest", message?["id"] == nil,
           let params = message?["params"] as? [String: Any], let id = ID(params["id"]) {
            requests[id]?.cancel()
            return false
        }
        // Only requests are cancellable; sync notifications must always commit.
        let id = valid ? ID(message?["id"]) : nil
        let cancellable = id != nil && method != nil && method != "initialize" && method != "shutdown" && method != "exit"
        if let id, requests[id] != nil {
            await emit([Self.error(id, code: -32600, message: "Duplicate active request id")])
            return false
        }
        let previous = tail
        let task = Task { [process, emit] in
            await previous?.value
            var output: [Data] = []
            if !Task.isCancelled { output = await process(body) }
            if Task.isCancelled, let id { output = [Self.error(id, code: -32800, message: "Request cancelled")] }
            await emit(output)
            self.completed(id: cancellable ? id : nil, bytes: body.count)
        }
        if cancellable, let id { requests[id] = task }
        pendingCount += 1
        pendingBytes += body.count
        tail = task
        return valid && method == "exit" && message?["id"] == nil
    }
    private func completed(id: ID?, bytes: Int) {
        if let id { requests.removeValue(forKey: id) }
        pendingCount -= 1
        pendingBytes -= bytes
    }
    /// Bounds buffered protocol work. Cancellation stays receptive during normal
    /// operation; sustained large input receives backpressure instead of OOM.
    public func backpressure() async {
        if pendingCount >= 256 || pendingBytes > LSPFrameDecoder.maximumBodyLength { await tail?.value }
    }
    public func finish() async { await tail?.value }
    private static func error(_ id: ID, code: Int, message: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id.wire,
                                                    "error": ["code": code, "message": message]], options: [.sortedKeys])
    }
}
