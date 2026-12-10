import Foundation
import Testing
@testable import LanguageToolingLSP

private actor SuspendedQuery {
    private var continuation: CheckedContinuation<Void, Never>?
    private var started = false
    private var waiter: CheckedContinuation<Void, Never>?
    func run() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation; started = true; waiter?.resume(); waiter = nil
        }
    }
    func waitUntilStarted() async { if !started { await withCheckedContinuation { waiter = $0 } } }
    func release() { continuation?.resume(); continuation = nil }
}
private actor Responses {
    var values: [Data] = []
    func append(_ data: [Data]) { values += data }
}
@MainActor
struct LSPCancellationTests {
    private func message(_ method: String, id: Any? = nil, params: [String: Any] = [:]) throws -> Data {
        var value: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { value["id"] = id }
        return try JSONSerialization.data(withJSONObject: value)
    }
    @Test func activeAndQueuedCancellationPreserveOrderAndIDReuse() async throws {
        let gate = SuspendedQuery(), responses = Responses()
        let scheduler = LSPRequestScheduler(process: { body in
            if String(data: body, encoding: .utf8)!.contains("slow") { await gate.run() }
            let object = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            guard let id = object["id"] else { return [] }
            return [try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": "ok"])]
        }, emit: { await responses.append($0) })
        await scheduler.submit(try message("slow", id: "1"))
        await gate.waitUntilStarted()
        await scheduler.submit(try message("queued", id: 1))
        await scheduler.submit(try message("$/cancelRequest", params: ["id": "1"]))
        await scheduler.submit(try message("$/cancelRequest", params: ["id": 1]))
        await scheduler.submit(try message("$/cancelRequest", params: ["id": "unknown"]))
        #expect(await responses.values.isEmpty)
        await gate.release(); await scheduler.finish()
        let replies = try await responses.values.map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        #expect(replies.count == 2)
        #expect(replies[0]["id"] as? String == "1")
        #expect(replies[1]["id"] as? Int == 1)
        for reply in replies { #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32800) }
        await scheduler.submit(try message("$/cancelRequest", params: ["id": 1]))
        await scheduler.submit(try message("again", id: 1)); await scheduler.finish()
        let last = try #require(JSONSerialization.jsonObject(with: await responses.values.last!) as? [String: Any])
        #expect(last["result"] as? String == "ok")
    }
    @Test func malformedRequestsStillReachProtocolValidation() async throws {
        let gate = SuspendedQuery(), responses = Responses()
        let scheduler = LSPRequestScheduler(process: { body in
            let value = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            if value["method"] as? String == "slow" { await gate.run(); return [] }
            return [Data("{\"error\":{\"code\":-32600},\"id\":null,\"jsonrpc\":\"2.0\"}".utf8)]
        }, emit: { await responses.append($0) })
        await scheduler.submit(try message("slow", id: 1))
        await gate.waitUntilStarted()
        await scheduler.submit(Data("{\"jsonrpc\":\"2.0\",\"id\":2}".utf8))
        await scheduler.submit(try message("$/cancelRequest", params: ["id": 2]))
        await gate.release(); await scheduler.finish()
        let reply = try #require(JSONSerialization.jsonObject(with: await responses.values[0]) as? [String: Any])
        #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32600)
    }
    @Test func cancellationReachesCooperativeTaskWhileInputRemainsActive() async throws {
        let started = SuspendedQuery(), responses = Responses()
        let scheduler = LSPRequestScheduler(process: { _ in
            // Signal entry deterministically, then observe actual Task cancellation.
            await started.release()
            do { try await Task.sleep(for: .seconds(30)) } catch { }
            return []
        }, emit: { await responses.append($0) })
        // This gate establishes the waiter before submitting the query.
        let waiting = Task { await started.run() }
        await started.waitUntilStarted()
        await scheduler.submit(try message("cooperative", id: 3))
        await waiting.value
        await scheduler.submit(try message("$/cancelRequest", params: ["id": 3]))
        await scheduler.finish()
        let reply = try #require(JSONSerialization.jsonObject(with: await responses.values[0]) as? [String: Any])
        #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32800)
    }
}
