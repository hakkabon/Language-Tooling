import Foundation
import CoreFoundation
import IncrementalParsing
import LanguageTooling

/// Minimal provider-driven LSP endpoint. Language policy and recovery spelling
/// stay in the provider; this adapter owns wire values, versions and buffers.
/// Dispatch process() serially (as LanguageServerStdio does). Analysis completes
/// before accepting the next edit or emitting its diagnostics.
public actor ProviderLanguageServer {
    public typealias RecoveryReplacement = @Sendable (LanguageProviderRecoveryAction) -> String?
    private enum State { case new, running, shutdown }
    private struct Document {
        let uri: String
        let tooling: LanguageToolingDocument
        let snapshot: SourceSnapshot
        let analysis: LanguageProviderAnalysis
        let version: Int
    }
    private let provider: any LanguageToolingProvider
    private let name: String
    private let supportsDefinitions: Bool
    private let supportsReferences: Bool
    private let supportsRename: Bool
    private let features: LSPLanguageFeatures
    private var renameEnabled = false
    private let replacement: RecoveryReplacement?
    private var quickFixesEnabled = false
    private var state = State.new
    private var documents: [String: Document] = [:]
    public private(set) var terminationStatus: Int32?
    public init(provider: any LanguageToolingProvider, name: String, supportsDefinitions: Bool = false,
                recoveryReplacement: RecoveryReplacement? = nil,
                supportsReferences: Bool = false, supportsRename: Bool = false,
                features: LSPLanguageFeatures = .init()) {
        self.features = features
        self.provider = provider; self.name = name; self.supportsDefinitions = supportsDefinitions
        replacement = recoveryReplacement
        self.supportsReferences = supportsReferences
        self.supportsRename = supportsRename
    }

    public func process(_ body: Data) async -> [Data] {
        let value: Any
        do {
            guard String(data: body, encoding: .utf8) != nil else { throw Invalid.params }
            value = try JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])
        } catch { return encode([failure(NSNull(), -32700, "Parse error")]) }
        guard let message = value as? [String: Any], message["jsonrpc"] as? String == "2.0",
              let method = message["method"] as? String, message["id"].map(validID) ?? true else {
            return encode([failure(NSNull(), -32600, "Invalid request")])
        }
        let id = message["id"]
        if method == "exit" {
            if let id { return encode([failure(id, -32600, "exit is a notification")]) }
            terminationStatus = state == .shutdown ? 0 : 1
            return []
        }
        if method == "initialize" {
            guard let id else { return [] }
            guard state == .new else { return encode([failure(id, -32600, "Already initialized")]) }
            guard let parameters = (message["params"] ?? [:]) as? [String: Any] else {
                return encode([failure(id, -32602, "Invalid initialize parameters")])
            }
            var capabilities: [String: Any] = ["positionEncoding": "utf-16",
                "textDocumentSync": ["openClose": true, "change": 2]]
            capabilities["definitionProvider"] = supportsDefinitions
            let client = parameters["capabilities"] as? [String: Any] ?? [:]
            renameEnabled = supportsRename && LSPCodeActions.supportsVersionedEdits(client)
            capabilities["referencesProvider"] = supportsReferences
            if renameEnabled { capabilities["renameProvider"] = ["prepareProvider": true] }
            quickFixesEnabled = replacement != nil && LSPCodeActions.supportsQuickFixes(client)
            if quickFixesEnabled { capabilities["codeActionProvider"] = ["codeActionKinds": ["quickfix"]] }
            capabilities.merge(features.capabilities) { _, new in new }
            state = .running
            return encode([success(id, ["capabilities": capabilities, "serverInfo": ["name": name]])])
        }
        guard state == .running else {
            return id.map { encode([failure($0, state == .new ? -32002 : -32600, "Server is not running")]) } ?? []
        }
        if method == "shutdown" {
            guard let id else { return [] }
            state = .shutdown
            return encode([success(id, NSNull())])
        }
        let notifications = ["initialized", "textDocument/didOpen", "textDocument/didChange", "textDocument/didClose", "$/cancelRequest"]
        if let id, notifications.contains(method) { return encode([failure(id, -32600, "This method is a notification")]) }
        do {
            let params = try object(message["params"] ?? [:])
            switch method {
            case "initialized", "$/cancelRequest": return []
            case "textDocument/didOpen":
                let item = try object(params["textDocument"])
                let uri = try documentURI(item["uri"])
                guard documents[uri] == nil, item["languageId"] as? String == provider.descriptor.id,
                      let text = item["text"] as? String, text.utf16.count <= LSPFrameDecoder.maximumBodyLength,
                      let version = integer(item["version"]) else { throw Invalid.params }
                let tooling = LanguageToolingDocument(provider: provider, documentURI: uri)
                let snapshot = SourceSnapshot(text: text, revision: .init(1))
                let analysis = try await tooling.open(snapshot)
                let document = Document(uri: uri, tooling: tooling, snapshot: snapshot, analysis: analysis, version: version)
                documents[uri] = document
                return encode([diagnostics(document)])
            case "textDocument/didChange":
                let item = try object(params["textDocument"])
                let uri = try documentURI(item["uri"])
                guard let previous = documents[uri], let version = integer(item["version"]), version > previous.version,
                      let changes = params["contentChanges"] as? [[String: Any]], !changes.isEmpty else { throw Invalid.params }
                var text = previous.snapshot.text
                var singleRange: SourceRange?
                var singleText: String?
                // LSP ranges are sequential. Validate the complete batch against
                // temporary text before committing either its version or analysis.
                for change in changes {
                    guard let inserted = change["text"] as? String else { throw Invalid.params }
                    let range = try change["range"].map { try sourceRange($0, text: text) }
                        ?? SourceRange(location: 0, length: text.utf16.count)
                    if let length = change["rangeLength"], integer(length) != range.length { throw Invalid.params }
                    text = (text as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length), with: inserted)
                    guard text.utf16.count <= LSPFrameDecoder.maximumBodyLength else { throw Invalid.params }
                    if changes.count == 1 { singleRange = range; singleText = inserted }
                }
                let change = try SourceEdit(baseRevision: previous.snapshot.revision,
                    range: singleRange ?? .init(location: 0, length: previous.snapshot.utf16Count),
                    replacement: singleText ?? text).applying(to: previous.snapshot)
                let analysis: LanguageProviderAnalysis
                do { analysis = try await previous.tooling.update(change.after, change: change) }
                catch {
                    // Provider internals may have advanced before throwing. A
                    // fresh session restores the last accepted revision, avoiding
                    // mixed-revision queries after a failed update.
                    let restored = LanguageToolingDocument(provider: provider, documentURI: uri)
                    if let old = try? await restored.open(previous.snapshot) {
                        documents[uri] = .init(uri: uri, tooling: restored, snapshot: previous.snapshot, analysis: old, version: previous.version)
                    } else { documents.removeValue(forKey: uri) }
                    throw error
                }
                let current = Document(uri: uri, tooling: previous.tooling, snapshot: change.after, analysis: analysis, version: version)
                documents[uri] = current
                return encode([diagnostics(current)])
            case "textDocument/didClose":
                let uri = try documentURI(object(params["textDocument"])["uri"])
                guard documents.removeValue(forKey: uri) != nil else { throw Invalid.params }
                return encode([["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics",
                                "params": ["uri": uri, "diagnostics": []]]])
            case "textDocument/completion", "textDocument/hover", "textDocument/semanticTokens/full":
                guard let id else { return [] }
                guard features.supports(method) else { return encode([failure(id, -32601, "Feature is not supported")]) }
                let doc = try document(params)
                let result: Data
                if method == "textDocument/semanticTokens/full" {
                    result = try LSPLanguageFeatures.semanticTokens(await doc.tooling.semanticTokens(), source: doc.snapshot.text)
                } else {
                    let point = try position(params["position"], text: doc.snapshot.text)
                    if method == "textDocument/completion" {
                        result = try LSPLanguageFeatures.completion(await doc.tooling.completions(at: point), source: doc.snapshot.text)
                    } else {
                        result = try LSPLanguageFeatures.hover(await doc.tooling.hover(at: point), source: doc.snapshot.text)
                    }
                }
                try Task.checkCancellation()
                let value = try JSONSerialization.jsonObject(with: result, options: [.fragmentsAllowed])
                return encode([success(id, value)])
            case "textDocument/definition":
                guard let id else { return [] }
                guard supportsDefinitions else { return encode([failure(id, -32601, "Definition is not supported")]) }
                let doc = try document(params)
                let point = try position(params["position"], text: doc.snapshot.text)
                let target = try await doc.tooling.definition(at: point)
                let result: Any
                if let target { result = ["uri": target.uri, "range": wire(target.range)] }
                else { result = NSNull() }
                return encode([success(id, result)])
            case "textDocument/references":
                guard let id else { return [] }
                guard supportsReferences else { return encode([failure(id, -32601, "References are not supported")]) }
                let doc = try document(params)
                let point = try position(params["position"], text: doc.snapshot.text)
                let context = try object(params["context"])
                guard let flag = context["includeDeclaration"] as? NSNumber,
                      CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw Invalid.params }
                let locations = try await doc.tooling.references(at: point, includeDeclaration: flag.boolValue)
                return encode([success(id, locations.map { ["uri": $0.uri, "range": wire($0.range)] })])
            case "textDocument/prepareRename":
                guard let id else { return [] }
                guard renameEnabled else { return encode([failure(id, -32601, "Versioned rename is not supported")]) }
                let doc = try document(params)
                let point = try position(params["position"], text: doc.snapshot.text)
                let target = try await doc.tooling.prepareRename(at: point)
                let result: Any = target.map { ["range": wire($0.range), "placeholder": $0.placeholder] as Any } ?? NSNull()
                return encode([success(id, result)])
            case "textDocument/rename":
                guard let id else { return [] }
                guard renameEnabled else { return encode([failure(id, -32601, "Versioned rename is not supported")]) }
                let doc = try document(params)
                let point = try position(params["position"], text: doc.snapshot.text)
                guard let name = params["newName"] as? String else { throw Invalid.params }
                let edits = try await doc.tooling.rename(at: point, to: name)
                var previousEnd = 0
                for edit in edits.sorted(by: { $0.range.location < $1.range.location }) {
                    guard edit.range.location >= previousEnd, edit.range.upperBound <= doc.snapshot.utf16Count,
                          Range(NSRange(location: edit.range.location, length: edit.range.length), in: doc.snapshot.text) != nil else {
                        throw LanguageToolingError.mismatchedAnalysis
                    }
                    previousEnd = edit.range.upperBound
                }
                let map = SourceLineMap(doc.snapshot.text)
                // A document provider cannot edit another document implicitly.
                // Project providers use their own workspace binding closure.
                let changes: [[String: Any]] = edits.map {
                    ["range": wire(map.toolingRange($0.range)), "newText": $0.replacement]
                }
                return encode([success(id, ["documentChanges": [[
                    "textDocument": ["uri": doc.uri, "version": doc.version], "edits": changes]]])])
            case "textDocument/codeAction":
                guard let id else { return [] }
                let doc = try document(params)
                let range = try sourceRange(params["range"], text: doc.snapshot.text)
                let context = try object(params["context"])
                guard context["diagnostics"] is [[String: Any]] else { throw Invalid.params }
                if let raw = context["only"] {
                    guard let only = raw as? [String] else { throw Invalid.params }
                    if !only.contains(where: { $0.isEmpty || $0 == "quickfix" || "quickfix".hasPrefix($0 + ".") }) {
                        return encode([success(id, [])])
                    }
                }
                return encode([success(id, actions(doc, requested: range))])
            default: return id.map { encode([failure($0, -32601, "Method not found: \(method)")]) } ?? []
            }
        } catch is CancellationError {
            return id.map { encode([failure($0, -32800, "Request cancelled")]) } ?? []
        } catch let error as ToolingRenameError {
            return reject(id, method: method, code: -32803, message: error.reason)
        } catch Invalid.params {
            return reject(id, method: method, code: -32602, message: "Invalid parameters or stale document version")
        } catch {
            return reject(id, method: method, code: -32603, message: "Provider operation failed")
        }
    }

    private func diagnostics(_ doc: Document) -> [String: Any] {
        ["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": [
            "uri": doc.uri, "version": doc.version,
            "diagnostics": doc.analysis.diagnostics.map { diagnostic($0, text: doc.snapshot.text) }]]
    }
    private func diagnostic(_ item: LanguageProviderDiagnostic, text: String) -> [String: Any] {
        LSPCodeActions.diagnostic(item, source: text, name: provider.descriptor.id)
    }
    private func actions(_ doc: Document, requested: SourceRange) -> [[String: Any]] {
        guard quickFixesEnabled, let replacement else { return [] }
        return LSPCodeActions.quickFixes(uri: doc.uri, version: doc.version, source: doc.snapshot.text,
            diagnostics: doc.analysis.diagnostics, repairs: doc.analysis.recoveryEdits,
            requested: requested, diagnosticSource: provider.descriptor.id, replacement: replacement)
    }
    private enum Invalid: Error { case params }
    private func document(_ params: [String: Any]) throws -> Document {
        let uri = try documentURI(object(params["textDocument"])["uri"])
        guard let doc = documents[uri] else { throw Invalid.params }
        return doc
    }
    private func documentURI(_ value: Any?) throws -> String {
        guard let value = value as? String, let url = URL(string: value), url.scheme != nil else { throw Invalid.params }
        return value
    }
    private func object(_ value: Any?) throws -> [String: Any] {
        guard let value = value as? [String: Any] else { throw Invalid.params }; return value
    }
    private func integer(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue.rounded() == value.doubleValue,
              value.doubleValue >= Double(Int.min), value.doubleValue < Double(Int.max) else { return nil }
        return value.intValue
    }
    private func validID(_ value: Any) -> Bool { value is String || value is NSNull || integer(value) != nil }
    private func position(_ value: Any?, text: String) throws -> ToolingPosition {
        let item = try object(value)
        guard let line = integer(item["line"]), line >= 0, let column = integer(item["character"]), column >= 0 else { throw Invalid.params }
        let map = SourceLineMap(text)
        // LSP positions beyond a line/document end clamp to its end. The
        // shared SourceLineMap stays strict for parser/editor callers.
        if line >= map.lineCount { return map.position(of: map.utf16Length) }
        let start = map.offset(of: .init(line: line, character: 0))!
        var end = line + 1 < map.lineCount ? map.offset(of: .init(line: line + 1, character: 0))! : map.utf16Length
        let units = Array(text.utf16)
        while end > start, units[end - 1] == 10 || units[end - 1] == 13 { end -= 1 }
        let character = min(column, end - start)
        let offset = start + character
        if offset > 0 && offset < units.count && (0xD800...0xDBFF).contains(units[offset - 1]) && (0xDC00...0xDFFF).contains(units[offset]) { throw Invalid.params }
        return .init(line: line, character: character)
    }
    private func sourceRange(_ value: Any?, text: String) throws -> SourceRange {
        let item = try object(value)
        let start = try position(item["start"], text: text), end = try position(item["end"], text: text)
        guard let range = SourceLineMap(text).sourceRange(.init(start: start, end: end)) else { throw Invalid.params }
        return range
    }
    private func wire(_ range: ToolingRange) -> [String: Any] {
        ["start": ["line": range.start.line, "character": range.start.character],
         "end": ["line": range.end.line, "character": range.end.character]]
    }
    private func success(_ id: Any, _ result: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
    private func failure(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }
    private func reject(_ id: Any?, method: String, code: Int, message: String) -> [Data] {
        id.map { encode([failure($0, code, message)]) } ?? encode([["jsonrpc": "2.0", "method": "window/logMessage", "params": ["type": 2, "message": "Rejected \(method): \(message)"]]])
    }
    private func encode(_ messages: [[String: Any]]) -> [Data] {
        messages.compactMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
    }
}
