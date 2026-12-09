import Foundation
import IncrementalParsing
@testable import LanguageTooling
import Testing

@Suite("Embedded language provider")
struct EmbeddedLanguageProviderTests {
    @Test func relocatesChildProductsAndRetainsRegionSession() async throws {
        let provider = EmbeddedLanguageProvider(
            host: MockProvider(id: "html", classification: "tag"),
            embedded: [MockProvider(id: "css", classification: "identifier")],
            resolver: MarkerResolver())
        let session = provider.makeToolingSession()
        #expect(provider.descriptor.capabilities.contains(.embeddedLanguages))
        let first = SourceSnapshot(
            text: "<style>bad</style>", revision: .init(1))
        let initial = try await session.analyze(first, change: nil)

        #expect(initial.embeddedRegions == [
            .init(id: "css.0", languageID: "css",
                  range: .init(location: 7, length: 3)),
        ])
        #expect(initial.tokens.contains {
            $0.range == .init(location: 7, length: 3)
                && $0.modifiers.contains("embedded.css")
        })
        #expect(initial.diagnostics.first?.range == .init(location: 7, length: 1))
        #expect(initial.diagnostics.first?.id == "embedded.css.0.css.sample")
        #expect(initial.recoveryEdits.first?.action == .delete(
            terminal: "bad", range: .init(location: 7, length: 1)))
        #expect(initial.recoveryEdits.first?.diagnosticID
            == "embedded.css.0.css.sample")

        let change = try SourceEdit(
            baseRevision: first.revision,
            range: .init(location: 9, length: 1), replacement: "d!")
            .applying(to: first)
        let updated = try await session.analyze(change.after, change: change)
        #expect(updated.evidence(for: "embedding")?.strategy == .incremental)
        #expect(updated.evidence(for: "embedded.css.0.analysis")?.strategy
            == .incremental)
    }
}

private struct MarkerResolver: EmbeddedLanguageRegionResolver {
    func regions(in snapshot: SourceSnapshot) -> [EmbeddedLanguageRegion] {
        let source = snapshot.text as NSString
        let open = source.range(of: "<style>")
        let close = source.range(of: "</style>")
        guard open.location != NSNotFound, close.location != NSNotFound else {
            return []
        }
        let start = NSMaxRange(open)
        return [.init(
            id: "css.0", languageID: "css",
            range: .init(location: start, length: close.location - start))]
    }
}

private struct MockProvider: LanguageToolingProvider {
    let descriptor: LanguageProviderDescriptor
    let classification: String

    init(id: String, classification: String) {
        descriptor = .init(
            id: id, displayName: id, fileExtensions: [],
            distribution: .hostDefined,
            capabilities: [
                .syntaxHighlighting, .incrementalAnalysis, .diagnostics, .recovery,
            ])
        self.classification = classification
    }

    func makeToolingSession() -> any LanguageToolingSession {
        MockSession(id: descriptor.id, classification: classification)
    }
}

private actor MockSession: LanguageToolingSession {
    let id: String
    let classification: String

    init(id: String, classification: String) {
        self.id = id
        self.classification = classification
    }

    func analyze(_ snapshot: SourceSnapshot, change: SourceChange?) async throws
        -> LanguageProviderAnalysis {
        let length = snapshot.utf16Count
        return .init(
            languageID: id, revision: snapshot.revision,
            tokens: length == 0 ? [] : [.init(
                range: .init(location: 0, length: length),
                classification: classification)],
            diagnostics: id == "css" && length > 0 ? [.init(
                id: "css.sample", severity: .error, message: "sample",
                range: .init(location: 0, length: 1))] : [],
            recoveryEdits: id == "css" && length > 0 ? [.init(
                action: .delete(
                    terminal: "bad", range: .init(location: 0, length: 1)),
                diagnosticID: "css.sample")] : [],
            operations: [.init(operation: "analysis", evidence: .init(
                strategy: change == nil ? .full : .incremental,
                measurements: [.init(
                    dimension: .tokens, reused: change == nil ? 0 : 1,
                    rebuilt: change == nil ? 1 : 0)]))])
    }
}

extension EmbeddedLanguageProviderTests {
    @Test func hostDefinitionsPreserveDocumentURIAndDoNotCaptureIslands() async throws {
        let provider = EmbeddedLanguageProvider(host: DefinitionHost(), embedded: [MockProvider(id: "css", classification: "identifier")], resolver: MarkerResolver())
        let session = provider.makeToolingSession(documentURI: "file:///workspace/example.md")
        _ = try await session.analyze(.init(text: "outside <style>code</style>", revision: .init(1)), change: nil)
        let result = try await session.definition(at: .init(line: 0, character: 0))
        #expect(result?.uri == "file:///workspace/example.md")
        #expect(result?.range.start == .init(line: 0, character: 0))
        #expect(try await session.definition(at: .init(line: 0, character: 16)) == nil)
    }
    @Test func hostDefinitionsRejectMissingAnalysisAndInvalidPositions() async throws {
        let session = EmbeddedLanguageProvider(host: DefinitionHost(), embedded: [], resolver: MarkerResolver()).makeToolingSession()
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) {
            try await session.definition(at: .init(line: 0, character: 0))
        }
        _ = try await session.analyze(.init(text: "body", revision: .init(1)), change: nil)
        await #expect(throws: LanguageToolingError.invalidPosition(.init(line: 3, character: 0))) {
            try await session.definition(at: .init(line: 3, character: 0))
        }
    }
}

private struct DefinitionHost: LanguageToolingProvider {
    let gate: DefinitionQueryGate?
    init(gate: DefinitionQueryGate? = nil) { self.gate = gate }
    var descriptor: LanguageProviderDescriptor {
        .init(id: "host", displayName: "Host", fileExtensions: [], distribution: .hostDefined, capabilities: [.semantics])
    }
    func makeToolingSession() -> any LanguageToolingSession { DefinitionHostSession(uri: "default://host", gate: gate) }
    func makeToolingSession(documentURI: String) -> any LanguageToolingSession { DefinitionHostSession(uri: documentURI, gate: gate) }
}
private actor DefinitionHostSession: LanguageToolingSession {
    let uri: String
    let gate: DefinitionQueryGate?
    init(uri: String, gate: DefinitionQueryGate?) { self.uri = uri; self.gate = gate }
    func analyze(_ snapshot: SourceSnapshot, change: SourceChange?) async throws -> LanguageProviderAnalysis {
        if snapshot.text == "fail" { throw LanguageToolingError.mismatchedAnalysis }
        return .init(languageID: "host", revision: snapshot.revision)
    }
    func definition(at position: ToolingPosition) async throws -> ToolingLocation? {
        if let gate { await gate.pause() }
        return .init(uri: uri, range: .init(start: .init(line: 0, character: 0), end: .init(line: 0, character: 1)))
    }
}

private actor DefinitionQueryGate {
    var started = false
    var paused: CheckedContinuation<Void, Never>?
    var waiter: CheckedContinuation<Void, Never>?
    func pause() async {
        started = true
        waiter?.resume(); waiter = nil
        await withCheckedContinuation { paused = $0 }
    }
    func waitUntilStarted() async {
        if !started { await withCheckedContinuation { waiter = $0 } }
    }
    func release() { paused?.resume(); paused = nil }
}
extension EmbeddedLanguageProviderTests {
    @Test func hostQueryIsRejectedIfAnEditCompletesWhileItAwaits() async throws {
        let gate = DefinitionQueryGate()
        let session = EmbeddedLanguageProvider(host: DefinitionHost(gate: gate), embedded: [], resolver: MarkerResolver()).makeToolingSession()
        _ = try await session.analyze(.init(text: "body", revision: .init(1)), change: nil)
        let query = Task { try await session.definition(at: .init(line: 0, character: 0)) }
        await gate.waitUntilStarted()
        _ = try await session.analyze(.init(text: "next", revision: .init(2)), change: nil)
        await gate.release()
        await #expect(throws: LanguageToolingError.documentUpdateInProgress) { try await query.value }
    }
    @Test func failedUpdateCannotExposeHostStateFromAnotherRevision() async throws {
        let session = EmbeddedLanguageProvider(host: DefinitionHost(), embedded: [], resolver: MarkerResolver()).makeToolingSession()
        _ = try await session.analyze(.init(text: "body", revision: .init(1)), change: nil)
        await #expect(throws: LanguageToolingError.mismatchedAnalysis) {
            try await session.analyze(.init(text: "fail", revision: .init(2)), change: nil)
        }
        await #expect(throws: LanguageToolingError.documentNotAnalyzed) {
            try await session.definition(at: .init(line: 0, character: 0))
        }
    }
}


extension EmbeddedLanguageProviderTests {
    @Test func compositionPreservesHostReferenceAndRenameQueries() async throws {
        let session = EmbeddedLanguageProvider(host: QueryHost(), embedded: [MockProvider(id: "css", classification: "identifier")],
            resolver: MarkerResolver()).makeToolingSession()
        _ = try await session.analyze(.init(text: "<style>bad</style>", revision: .init(1)), change: nil)
        #expect(try await session.references(at: .init(line: 0, character: 0), includeDeclaration: false).count == 1)
        #expect(try await session.prepareRename(at: .init(line: 0, character: 0))?.placeholder == "host")
        #expect(try await session.rename(at: .init(line: 0, character: 0), to: "next").count == 1)
        #expect(try await session.references(at: .init(line: 0, character: 8)).isEmpty)
        #expect(try await session.prepareRename(at: .init(line: 0, character: 8)) == nil)
        await #expect(throws: ToolingRenameError.self) {
            _ = try await session.rename(at: .init(line: 0, character: 8), to: "next")
        }
    }
}
private struct QueryHost: LanguageToolingProvider {
    let descriptor = LanguageProviderDescriptor(id: "html", displayName: "Host", fileExtensions: [], distribution: .hostDefined, capabilities: [.semantics])
    func makeToolingSession() -> any LanguageToolingSession { QueryHostSession() }
}
private actor QueryHostSession: LanguageToolingSession {
    func analyze(_ snapshot: SourceSnapshot, change: SourceChange?) async throws -> LanguageProviderAnalysis {
        .init(languageID: "html", revision: snapshot.revision)
    }
    func references(at position: ToolingPosition, includeDeclaration: Bool) async throws -> [ToolingLocation] {
        [.init(uri: "test:host", range: .init(start: .init(line: 0, character: 0), end: .init(line: 0, character: 1)))]
    }
    func prepareRename(at position: ToolingPosition) async throws -> ToolingRenameTarget? {
        .init(range: .init(start: .init(line: 0, character: 0), end: .init(line: 0, character: 1)), placeholder: "host")
    }
    func rename(at position: ToolingPosition, to newName: String) async throws -> [ToolingTextEdit] {
        [.init(range: .init(location: 0, length: 1), replacement: newName)]
    }
}

extension EmbeddedLanguageProviderTests {
    @Test func childTransitionsRespectUnicodeAndCRLFBoundaries() async throws {
        for (beforeText, afterText) in [("😀", "😃"), ("\u{10000}", "\u{20000}"), ("x\r\ny", "x\ny"), ("e\u{0301}", "e\u{0302}")] {
            let session = EmbeddedLanguageProvider(host: MockProvider(id: "html", classification: "tag"),
                embedded: [MockProvider(id: "css", classification: "identifier")], resolver: MarkerResolver()).makeToolingSession()
            let before = SourceSnapshot(text: "<style>" + beforeText + "</style>", revision: .init(1))
            _ = try await session.analyze(before, change: nil)
            let change = try SourceEdit(baseRevision: before.revision, range: .init(location: 7, length: beforeText.utf16.count), replacement: afterText).applying(to: before)
            let result = try await session.analyze(change.after, change: change)
            #expect(result.evidence(for: "embedding")?.strategy == .incremental)
            #expect(result.tokens.contains { $0.range == .init(location: 7, length: afterText.utf16.count) })
        }
    }
}
