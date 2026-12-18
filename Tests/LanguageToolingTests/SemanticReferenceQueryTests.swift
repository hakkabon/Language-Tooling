import IncrementalParsing
import LanguageTooling
import Testing

@Suite("Reference-only semantic queries")
struct SemanticReferenceQueryTests {
    @Test func declarationSitesAndInclusiveReferenceBoundariesStayDistinct() {
        let symbol = ToolingSymbol(id: .init("x"), name: "x", kind: .variable,
            declarationRange: .init(location: 1, length: 1), scopeID: .init("root"))
        let reference = ToolingReference(symbolID: symbol.id, range: .init(location: 10, length: 2))
        let index = ToolingSemanticIndex(symbols: [symbol], references: [reference], scopes: [])
        #expect(index.symbol(at: 1) == symbol)
        #expect(index.reference(at: 1) == nil)
        for offset in [10, 11, 12] {
            #expect(index.reference(at: offset) == reference)
            #expect(index.symbol(at: offset) == symbol)
        }
        for offset in [-1, 9, 13] { #expect(index.reference(at: offset) == nil) }
    }

    @Test func anUnresolvedReferenceDoesNotFallThroughToAnOverlappingDeclaration() {
        // Preserve symbol(at:)'s existing reference precedence, even for an
        // incomplete externally supplied index. The query does not invent a binding.
        let symbol = ToolingSymbol(id: .init("x"), name: "x", kind: .variable,
            declarationRange: .init(location: 1, length: 1), scopeID: .init("root"))
        let reference = ToolingReference(symbolID: .init("unknown"), range: symbol.declarationRange)
        let index = ToolingSemanticIndex(symbols: [symbol], references: [reference], scopes: [])
        #expect(index.reference(at: 1) == reference)
        #expect(index.symbol(at: 1) == nil)
    }
}
