import Foundation
import Testing
import IncrementalParsing
import LanguageTooling
@testable import LanguageToolingLSP

@MainActor
struct ProviderLanguageServerTests {
    private let uri = "untitled:example"
    private func server() -> ProviderLanguageServer {
        .init(provider: WireProvider(), name: "test", supportsDefinitions: true,
              recoveryReplacement: { if case .insert("]", _) = $0 { return "]" }; return nil },
              supportsReferences: true, supportsRename: true)
    }
    private func send(_ server: ProviderLanguageServer, _ method: String, _ params: [String: Any] = [:], id: Int? = nil) async throws -> [[String: Any]] {
        var value: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if method == "initialize", params.isEmpty {
            value["params"] = ["capabilities": [
                "workspace": ["workspaceEdit": ["documentChanges": true]],
                "textDocument": ["codeAction": ["codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["quickfix"]]]]]]]
        }
        if let id { value["id"] = id }
        return try await server.process(JSONSerialization.data(withJSONObject: value)).map {
            try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
    }
    private func open(_ server: ProviderLanguageServer, text: String = "😀[", version: Int = 1, uri: String? = nil) async throws -> [[String: Any]] {
        try await send(server, "textDocument/didOpen", ["textDocument": ["uri": uri ?? self.uri, "languageId": "test", "version": version, "text": text]])
    }
    private func point(_ n: Int) -> [String: Int] { ["line": 0, "character": n] }
    private func range(_ start: Int, _ end: Int) -> [String: Any] { ["start": point(start), "end": point(end)] }
    private func actions(_ server: ProviderLanguageServer) async throws -> [[String: Any]] {
        let result = try await send(server, "textDocument/codeAction", ["textDocument": ["uri": uri], "range": range(0, 3), "context": ["diagnostics": []]], id: 3)
        return try #require(result.first?["result"] as? [[String: Any]])
    }
    private func version(_ actions: [[String: Any]]) throws -> Int {
        let edit = try #require(actions.first?["edit"] as? [String: Any])
        let changes = try #require(edit["documentChanges"] as? [[String: Any]])
        let document = try #require(changes.first?["textDocument"] as? [String: Any])
        return try #require(document["version"] as? Int)
    }
    @Test func lifecycleAndMalformedMessages() async throws {
        let server = server()
        let early = try await send(server, "textDocument/definition", id: 1)
        #expect((early.first?["error"] as? [String: Any])?["code"] as? Int == -32002)
        let initialized = try await send(server, "initialize", id: 2)
        let result = try #require(initialized.first?["result"] as? [String: Any])
        let capabilities = try #require(result["capabilities"] as? [String: Any])
        #expect(capabilities["positionEncoding"] as? String == "utf-16")
        #expect(capabilities["definitionProvider"] as? Bool == true)
        #expect(capabilities["codeActionProvider"] != nil)
        let bad = await server.process(Data("{".utf8))
        let error = try #require(JSONSerialization.jsonObject(with: bad[0]) as? [String: Any])
        #expect((error["error"] as? [String: Any])?["code"] as? Int == -32700)
        let unknown = try await send(server, "unknown", id: 3)
        #expect((unknown.first?["error"] as? [String: Any])?["code"] as? Int == -32601)
        _ = try await send(server, "shutdown", id: 4)
        #expect(try await send(server, "exit").isEmpty)
        #expect(await server.terminationStatus == 0)
    }
    @Test func quickFixesCarryClientVersionsAndDiagnostics() async throws {
        let server = server(); _ = try await send(server, "initialize", id: 1)
        let published = try await open(server)
        #expect(published.first?["method"] as? String == "textDocument/publishDiagnostics")
        #expect((published.first?["params"] as? [String: Any])?["version"] as? Int == 1)
        let fixes = try await actions(server)
        #expect(fixes.count == 1)
        #expect(try version(fixes) == 1)
        let otherKinds = try await send(server, "textDocument/codeAction", ["textDocument": ["uri": uri], "range": range(0, 3), "context": ["diagnostics": [], "only": ["source"]]], id: 4)
        #expect((otherKinds.first?["result"] as? [Any])?.isEmpty == true)
    }
    @Test func invalidSequentialBatchAndSurrogateEditsAreAtomic() async throws {
        let server = server(); _ = try await send(server, "initialize", id: 1); _ = try await open(server)
        let rejected = try await send(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [
            ["range": range(0, 0), "text": "x"], ["range": range(2, 2), "text": "bad"]]])
        #expect(rejected.first?["method"] as? String == "window/logMessage")
        #expect(rejected.first?["id"] == nil)
        #expect(try version(await actions(server)) == 1)
        _ = try await send(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [["range": range(2, 3), "text": "]"]]])
        #expect(try await actions(server).isEmpty)
    }
    @Test func sequentialRangesUseThePreviouslyEditedTextAndRejectStaleVersions() async throws {
        let server = server(); _ = try await send(server, "initialize", id: 1); _ = try await open(server, text: "a[")
        let changed = try await send(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [
            ["range": range(0, 0), "text": "😀"], ["range": range(3, 4), "text": "]"]]])
        let params = try #require(changed.first?["params"] as? [String: Any])
        let diagnostics = try #require(params["diagnostics"] as? [[String: Any]])
        #expect(diagnostics.first?["message"] as? String == "😀a]")
        let stale = try await send(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [["text": "wrong["]]])
        #expect(stale.first?["method"] as? String == "window/logMessage")
    }
    @Test func multipleURIsCloseAndNegativeClientVersions() async throws {
        let server = server(); _ = try await send(server, "initialize", id: 1)
        _ = try await open(server, text: "target", version: -3)
        _ = try await open(server, text: "target", uri: "file:///other.md")
        let definition = try await send(server, "textDocument/definition", ["textDocument": ["uri": "file:///other.md"], "position": point(0)], id: 5)
        #expect((definition.first?["result"] as? [String: Any])?["uri"] as? String == "file:///other.md")
        let closed = try await send(server, "textDocument/didClose", ["textDocument": ["uri": uri]])
        #expect(((closed.first?["params"] as? [String: Any])?["diagnostics"] as? [Any])?.isEmpty == true)
        let invalid = try await send(server, "textDocument/definition", ["textDocument": ["uri": uri], "position": point(0)], id: 6)
        #expect((invalid.first?["error"] as? [String: Any])?["code"] as? Int == -32602)
    }
    @Test func positionsPastLineAndDocumentEndsClampAsLSPRequires() async throws {
        let server = server(); _ = try await send(server, "initialize", id: 1); _ = try await open(server, text: "a[")
        let changed = try await send(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [["range": range(999, 999), "text": "]"]]])
        let params = try #require(changed.first?["params"] as? [String: Any])
        let diagnostics = try #require(params["diagnostics"] as? [[String: Any]])
        #expect(diagnostics[0]["message"] as? String == "a[]")
        let found = try await send(server, "textDocument/definition", ["textDocument": ["uri": uri], "position": ["line": 999, "character": 999]], id: 7)
        #expect((found.first?["result"] as? [String: Any])?["uri"] as? String == uri)
    }
    @Test func clientsWithoutVersionedLiteralEditsDoNotGetQuickFixes() async throws {
        let literals: [String: Any] = ["codeAction": ["codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["quickfix"]]]]]
        let clients: [[String: Any]] = [[:], ["workspace": ["workspaceEdit": ["documentChanges": true]]],
            ["workspace": ["workspaceEdit": ["documentChanges": 1]], "textDocument": literals]]
        for client in clients {
            let server = server()
            let initialized = try await send(server, "initialize", ["capabilities": client], id: 1)
            let result = try #require(initialized.first?["result"] as? [String: Any])
            #expect((result["capabilities"] as? [String: Any])?["codeActionProvider"] == nil)
            _ = try await open(server)
            #expect(try await actions(server).isEmpty)
        }
    }
    @Test func providerFailureRestoresLastAcceptedState() async throws {
        let server = server(); _ = try await send(server, "initialize", id: 1); _ = try await open(server)
        let rejected = try await send(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [["text": "FAIL"]]])
        #expect(rejected.first?["method"] as? String == "window/logMessage")
        #expect(try version(await actions(server)) == 1)
        _ = try await send(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [["text": "ok["]]])
        #expect(try version(await actions(server)) == 2)
    }
    @Test func referencesHonorDeclarationFlagAndRenameCarriesCurrentVersion() async throws {
        let server = server()
        let initialized = try await send(server, "initialize", id: 1)
        let caps = (initialized[0]["result"] as? [String: Any])?["capabilities"] as? [String: Any]
        #expect(caps?["referencesProvider"] as? Bool == true)
        #expect((caps?["renameProvider"] as? [String: Any])?["prepareProvider"] as? Bool == true)
        _ = try await open(server, text: "target", version: 8)
        for include in [true, false] {
            let response = try await send(server, "textDocument/references", ["textDocument": ["uri": uri],
                "position": point(1), "context": ["includeDeclaration": include]], id: 2)
            #expect((response[0]["result"] as? [Any])?.count == (include ? 1 : 0))
        }
        let target = try await send(server, "textDocument/prepareRename", ["textDocument": ["uri": uri], "position": point(1)], id: 3)
        #expect((target[0]["result"] as? [String: Any])?["placeholder"] as? String == "target")
        let response = try await send(server, "textDocument/rename", ["textDocument": ["uri": uri], "position": point(1), "newName": "next"], id: 4)
        let result = try #require(response[0]["result"] as? [String: Any])
        let changes = try #require(result["documentChanges"] as? [[String: Any]])
        #expect((changes[0]["textDocument"] as? [String: Any])?["version"] as? Int == 8)
        let rejected = try await send(server, "textDocument/rename", ["textDocument": ["uri": uri], "position": point(1), "newName": "bad"], id: 5)
        #expect((rejected[0]["error"] as? [String: Any])?["code"] as? Int == -32803)
        let outside = try await send(server, "textDocument/rename", ["textDocument": ["uri": uri], "position": point(1), "newName": "outside"], id: 6)
        #expect((outside[0]["error"] as? [String: Any])?["code"] as? Int == -32603)
        let malformed = try await send(server, "textDocument/references", ["textDocument": ["uri": uri], "position": point(1), "context": ["includeDeclaration": 1]], id: 7)
        #expect((malformed[0]["error"] as? [String: Any])?["code"] as? Int == -32602)
    }
    @Test func renameRequiresVersionedEditsAndRejectsSplitSurrogates() async throws {
        let server = server()
        let initialized = try await send(server, "initialize", ["capabilities": [:]], id: 1)
        let caps = (initialized[0]["result"] as? [String: Any])?["capabilities"] as? [String: Any]
        #expect(caps?["renameProvider"] == nil)
        _ = try await open(server, text: "target")
        let disabled = try await send(server, "textDocument/rename", ["textDocument": ["uri": uri], "position": point(1), "newName": "next"], id: 2)
        #expect((disabled[0]["error"] as? [String: Any])?["code"] as? Int == -32601)
        let enabled = self.server(); _ = try await send(enabled, "initialize", id: 1)
        _ = try await open(enabled, text: "😀target")
        let split = try await send(enabled, "textDocument/prepareRename", ["textDocument": ["uri": uri], "position": point(1)], id: 3)
        #expect((split[0]["error"] as? [String: Any])?["code"] as? Int == -32602)
    }

}
private struct WireProvider: LanguageToolingProvider {
    var descriptor: LanguageProviderDescriptor { .init(id: "test", displayName: "Test", fileExtensions: [], distribution: .hostDefined, capabilities: [.diagnostics, .recovery, .semantics]) }
    func makeToolingSession() -> any LanguageToolingSession { WireSession(uri: "test:default") }
    func makeToolingSession(documentURI: String) -> any LanguageToolingSession { WireSession(uri: documentURI) }
}
private actor WireSession: LanguageToolingSession {
    let uri: String
    init(uri: String) { self.uri = uri }
    func analyze(_ snapshot: SourceSnapshot, change: SourceChange?) async throws -> LanguageProviderAnalysis {
        if snapshot.text == "FAIL" { throw LanguageToolingError.mismatchedAnalysis }
        var diagnostics: [LanguageProviderDiagnostic] = [.init(id: "source", severity: .information, message: snapshot.text, range: .init(location: 0, length: 0))]
        var edits: [LanguageProviderRecoveryEdit] = []
        if snapshot.text.hasSuffix("[") {
            diagnostics.append(.init(id: "missing", severity: .warning, message: "Missing ]", range: .init(location: snapshot.utf16Count, length: 0)))
            edits.append(.init(action: .insert(terminal: "]", atUTF16Offset: snapshot.utf16Count), diagnosticID: "missing"))
        }
        return .init(languageID: "test", revision: snapshot.revision, diagnostics: diagnostics, recoveryEdits: edits)
    }
    func references(at position: ToolingPosition) async throws -> [ToolingLocation] {
        [try await definition(at: position)!]
    }
    func prepareRename(at position: ToolingPosition) async throws -> ToolingRenameTarget? {
        .init(range: .init(start: .init(line: 0, character: 0), end: .init(line: 0, character: 6)), placeholder: "target")
    }
    func rename(at position: ToolingPosition, to newName: String) async throws -> [ToolingTextEdit] {
        if newName == "bad" { throw ToolingRenameError("Name collision") }
        return [.init(range: .init(location: newName == "outside" ? 999 : 0, length: 6), replacement: newName)]
    }

    func definition(at position: ToolingPosition) async throws -> ToolingLocation? {
        .init(uri: uri, range: .init(start: .init(line: 0, character: 0), end: .init(line: 0, character: 0)))
    }
}
