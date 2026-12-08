import IncrementalParsing

/// Consumer-side document lifecycle shared by editors, REPLs, workbenches,
/// and language-server transports. The language provider continues to own all
/// mutable analysis state; consumers only retain the accepted source snapshot
/// and its portable analysis.
public actor LanguageToolingDocument {
    public nonisolated let descriptor: LanguageProviderDescriptor

    private let session: any LanguageToolingSession
    private var updating = false
    public private(set) var snapshot: SourceSnapshot?
    public private(set) var analysis: LanguageProviderAnalysis?

    public init(
        provider: any LanguageToolingProvider,
        documentURI: String? = nil
    ) {
        descriptor = provider.descriptor
        session = documentURI.map(provider.makeToolingSession(documentURI:))
            ?? provider.makeToolingSession()
    }

    @discardableResult
    public func open(_ snapshot: SourceSnapshot) async throws
        -> LanguageProviderAnalysis {
        try await update(snapshot)
    }

    @discardableResult
    public func update(
        _ snapshot: SourceSnapshot,
        change: SourceChange? = nil
    ) async throws -> LanguageProviderAnalysis {
        guard !updating else { throw LanguageToolingError.documentUpdateInProgress }
        try validateRevision(of: snapshot)
        if let change {
            guard self.snapshot == change.before, change.after == snapshot else {
                throw LanguageProviderError.inconsistentChange
            }
        }
        updating = true
        defer { updating = false }
        let result = try await session.analyze(snapshot, change: change)
        guard result.revision == snapshot.revision, result.languageID == descriptor.id else {
            throw LanguageToolingError.mismatchedAnalysis
        }
        self.snapshot = snapshot
        analysis = result
        return result
    }

    @discardableResult
    public func apply(_ edit: SourceEdit) async throws
        -> LanguageProviderAnalysis {
        guard let snapshot else { throw LanguageToolingError.documentNotAnalyzed }
        return try await apply(edit.applying(to: snapshot))
    }

    @discardableResult
    public func apply(_ batch: SourceEditBatch) async throws
        -> LanguageProviderAnalysis {
        guard let snapshot else { throw LanguageToolingError.documentNotAnalyzed }
        return try await apply(batch.applying(to: snapshot))
    }

    @discardableResult
    public func apply(_ change: SourceChange) async throws
        -> LanguageProviderAnalysis {
        try await update(change.after, change: change)
    }

    public func completions(at position: ToolingPosition) async throws
        -> [ToolingCompletionItem] {
        try requireDocument()
        return try await session.completions(at: position)
    }

    public func definition(at position: ToolingPosition) async throws
        -> ToolingLocation? {
        try requireDocument()
        return try await session.definition(at: position)
    }

    public func hover(at position: ToolingPosition) async throws
        -> ToolingHover? {
        try requireDocument()
        return try await session.hover(at: position)
    }

    public func references(at position: ToolingPosition) async throws
        -> [ToolingLocation] {
        try requireDocument()
        return try await session.references(at: position)
    }

    public func references(at position: ToolingPosition, includeDeclaration: Bool) async throws -> [ToolingLocation] {
        try requireDocument()
        return try await session.references(at: position, includeDeclaration: includeDeclaration)
    }

    public func prepareRename(at position: ToolingPosition) async throws -> ToolingRenameTarget? {
        try requireDocument()
        return try await session.prepareRename(at: position)
    }

    public func rename(at position: ToolingPosition, to newName: String) async throws -> [ToolingTextEdit] {
        try requireDocument()
        return try await session.rename(at: position, to: newName)
    }

    public func semanticTokens() async throws -> ToolingSemanticTokensResult {
        try requireDocument()
        return try await session.semanticTokens()
    }

    public func format() async throws -> String {
        try requireDocument()
        guard let snapshot else { throw LanguageToolingError.documentNotAnalyzed }
        return try await session.format(snapshot)
    }

    public func previewHTML() async throws -> String? {
        try requireDocument()
        guard let snapshot else { throw LanguageToolingError.documentNotAnalyzed }
        return try await session.previewHTML(snapshot)
    }

    private func requireDocument() throws {
        guard !updating else { throw LanguageToolingError.documentUpdateInProgress }
        guard snapshot != nil else { throw LanguageToolingError.documentNotAnalyzed }
    }

    private func validateRevision(of proposed: SourceSnapshot) throws {
        guard let current = snapshot else { return }
        guard proposed.revision > current.revision else {
            throw SourceEditError.nonIncreasingRevision(
                base: current.revision,
                proposed: proposed.revision
            )
        }
    }
}
