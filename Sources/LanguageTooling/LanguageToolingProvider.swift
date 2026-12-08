import IncrementalParsing

public protocol LanguageToolingProvider: LanguageProvider {
    func makeToolingSession() -> any LanguageToolingSession
    func makeToolingSession(documentURI: String) -> any LanguageToolingSession
}

public extension LanguageToolingProvider {
    func makeSession() -> any LanguageProviderSession { makeToolingSession() }

    /// Document-aware factory used by project hosts. Existing providers remain
    /// source compatible; providers that emit locations should override it.
    func makeToolingSession(documentURI: String) -> any LanguageToolingSession {
        makeToolingSession()
    }
}

public protocol LanguageToolingSession: LanguageProviderSession {
    func completions(at position: ToolingPosition) async throws
        -> [ToolingCompletionItem]
    func definition(at position: ToolingPosition) async throws
        -> ToolingLocation?
    func hover(at position: ToolingPosition) async throws -> ToolingHover?
    func references(at position: ToolingPosition) async throws
        -> [ToolingLocation]
    func references(at position: ToolingPosition, includeDeclaration: Bool) async throws
        -> [ToolingLocation]
    func prepareRename(at position: ToolingPosition) async throws -> ToolingRenameTarget?
    /// Edits are in the current analyzed source revision. Validation, including
    /// collision/capture policy, belongs to the language session, not the host.
    func rename(at position: ToolingPosition, to newName: String) async throws -> [ToolingTextEdit]
    func semanticTokens() async throws -> ToolingSemanticTokensResult
}

public enum LanguageToolingError: Error, Hashable, Sendable {
    case documentUpdateInProgress
    case mismatchedAnalysis
    case documentNotAnalyzed
    case invalidPosition(ToolingPosition)
    case unsupportedOperation(String)
}

public extension LanguageToolingSession {
    func completions(at position: ToolingPosition) async throws
        -> [ToolingCompletionItem] {
        throw LanguageToolingError.unsupportedOperation("completion")
    }

    func definition(at position: ToolingPosition) async throws
        -> ToolingLocation? {
        throw LanguageToolingError.unsupportedOperation("definition")
    }

    func hover(at position: ToolingPosition) async throws -> ToolingHover? {
        throw LanguageToolingError.unsupportedOperation("hover")
    }

    func references(at position: ToolingPosition) async throws
        -> [ToolingLocation] {
        throw LanguageToolingError.unsupportedOperation("references")
    }

    func references(at position: ToolingPosition, includeDeclaration: Bool) async throws -> [ToolingLocation] {
        let locations = try await references(at: position)
        guard !includeDeclaration, let declaration = try await definition(at: position) else { return locations }
        return locations.filter { $0 != declaration }
    }

    func prepareRename(at position: ToolingPosition) async throws -> ToolingRenameTarget? {
        throw LanguageToolingError.unsupportedOperation("prepareRename")
    }

    func rename(at position: ToolingPosition, to newName: String) async throws -> [ToolingTextEdit] {
        throw LanguageToolingError.unsupportedOperation("rename")
    }

    func semanticTokens() async throws -> ToolingSemanticTokensResult {
        throw LanguageToolingError.unsupportedOperation("semanticTokens")
    }
}
