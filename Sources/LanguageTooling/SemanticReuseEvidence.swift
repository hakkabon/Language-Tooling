import IncrementalParsing

public enum SemanticReuseEvidence {
    /// Report aggregate semantic work while leaving binding reuse and
    /// invalidation decisions to the language's analyzer.
    public static func project(
        incremental: Bool,
        reusedSymbols: Int, rebuiltSymbols: Int,
        reusedReferences: Int, rebuiltReferences: Int,
        invalidated: Int = 0, strategy: String
    ) -> IncrementalExecutionEvidence {
        .init(strategy: incremental ? .incremental : .full, measurements: [
            .init(dimension: .semanticNodes,
                  reused: reusedSymbols + reusedReferences,
                  rebuilt: rebuiltSymbols + rebuiltReferences,
                  removed: invalidated,
                  strategy: strategy),
        ])
    }
}
