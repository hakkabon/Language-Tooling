import Foundation
import Testing
import IncrementalParsing
import LanguageTooling
@testable import LanguageToolingLSP

@MainActor
struct LSPFeatureTests {
    private func call(_ server: ProviderLanguageServer, method: String, params: [String: Any], id: Int = 1) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let result = await server.process(body)
        return try #require(JSONSerialization.jsonObject(with: result[0]) as? [String: Any])
    }
    @Test func optInCapabilitiesAndWireResultsUseProviderValues() async throws {
        let server = ProviderLanguageServer(provider: FeatureProvider(), name: "features",
            features: .init(completion: true, hover: true, semanticTokens: true))
        let initialized = try await call(server, method: "initialize", params: [:])
        let caps = try #require((initialized["result"] as? [String: Any])?["capabilities"] as? [String: Any])
        #expect(caps["completionProvider"] != nil)
        #expect(caps["hoverProvider"] as? Bool == true)
        let semantic = try #require(caps["semanticTokensProvider"] as? [String: Any])
        #expect(semantic["full"] as? Bool == true)
        #expect((semantic["legend"] as? [String: Any])?["tokenModifiers"] as? [String] == ["declaration", "readonly"])
        _ = try await server.process(JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "textDocument/didOpen", "params": ["textDocument": ["uri": "untitled:features", "languageId": "features", "version": 1, "text": "😀word\r\nnext"]]]))
        let params: [String: Any] = ["textDocument": ["uri": "untitled:features"], "position": ["line": 0, "character": 3]]
        let completed = try await call(server, method: "textDocument/completion", params: params)
        let item = try #require(((completed["result"] as? [String: Any])?["items"] as? [[String: Any]])?.first)
        #expect(item["kind"] as? Int == 6)
        #expect(item["insertTextFormat"] as? Int == 1)
        #expect((item["textEdit"] as? [String: Any])?["newText"] as? String == "word")
        let hover = try await call(server, method: "textDocument/hover", params: params)
        #expect(((hover["result"] as? [String: Any])?["contents"] as? [String: String]) == ["kind": "plaintext", "value": "<untrusted>"])
        let tokens = try await call(server, method: "textDocument/semanticTokens/full", params: params)
        #expect((tokens["result"] as? [String: Any])?["data"] as? [Int] == [0, 2, 4, 5, 1])
        let malformed = try await call(server, method: "textDocument/hover", params: ["textDocument": ["uri": "untitled:features"], "position": ["line": 0, "character": 1]])
        #expect((malformed["error"] as? [String: Any])?["code"] as? Int == -32602)
        let unsupported = ProviderLanguageServer(provider: FeatureProvider(), name: "no-features")
        let off = try await call(unsupported, method: "initialize", params: [:])
        #expect(((off["result"] as? [String: Any])?["capabilities"] as? [String: Any])?["completionProvider"] == nil)
        #expect((try await call(unsupported, method: "textDocument/completion", params: params)["error"] as? [String: Any])?["code"] as? Int == -32601)
    }
    @Test func portableCategoriesUseStandardClientLegend() throws {
        let result = try LSPLanguageFeatures.semanticTokens(.init(resultID: "1", data: [0,0,1,6,1]), source: "x")
        let wire = try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
        #expect(wire["data"] as? [Int] == [0,0,1,5,3])
    }
    @Test func malformedSemanticStreamsCannotEscapeToTheClient() throws {
        for data in [[0], [0,0,0,0,0], [0,1,1,0,0], [0,2,9,0,0], [0,2,2,99,0], [0,2,2,0,2], [0,2,2,0,0,0,0,1,0,0], [Int.max,0,1,0,0]] {
            #expect(throws: (any Error).self) {
                try LSPLanguageFeatures.semanticTokens(.init(resultID: "bad", data: data), source: "😀word")
            }
        }
    }
    @Test func sharedProviderMappingRetainsExistingEmbeddedAliases() {
        for (name, index) in [("code", 2), ("identifier", 5), ("attributeName", 9), ("tag", 8), ("heading", 8), ("listMarker", 4)] {
            let result = SemanticTokenEncoder.encode([.init(range: .init(location: 0, length: 1), classification: name)], source: "x", resultID: "1")
            #expect(result.data == [0,0,1,index,0])
        }
    }
    @Test func multilineProviderTokensSplitWithoutCRLFOrSurrogateLoss() throws {
        let result = SemanticTokenEncoder.encode([.init(range: .init(location: 0, length: 7), classification: "comment")],
                                                source: "😀a\r\nbc", resultID: "1")
        #expect(result.data == [0,0,3,3,0,1,0,2,3,0])
        _ = try LSPLanguageFeatures.semanticTokens(result, source: "😀a\r\nbc")
    }
}
private struct FeatureProvider: LanguageToolingProvider {
    var descriptor: LanguageProviderDescriptor { .init(id: "features", displayName: "Features", fileExtensions: [], distribution: .hostDefined, capabilities: []) }
    func makeToolingSession() -> any LanguageToolingSession { FeatureSession() }
}
private actor FeatureSession: LanguageToolingSession {
    func analyze(_ snapshot: SourceSnapshot, change: SourceChange?) async throws -> LanguageProviderAnalysis {
        .init(languageID: "features", revision: snapshot.revision)
    }
    func completions(at position: ToolingPosition) async throws -> [ToolingCompletionItem] {
        [.init(label: "word", kind: .variable, detail: "variable word", insertText: "word", replacementRange: .init(start: .init(line: 0, character: 2), end: .init(line: 0, character: 6)))]
    }
    func hover(at position: ToolingPosition) async throws -> ToolingHover? {
        .init(contents: "<untrusted>", range: .init(start: .init(line: 0, character: 2), end: .init(line: 0, character: 6)))
    }
    func semanticTokens() async throws -> ToolingSemanticTokensResult { .init(resultID: "v1", data: [0,2,4,5,1]) }
}
