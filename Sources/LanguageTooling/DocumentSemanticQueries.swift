import IncrementalParsing
/// Navigation within one analyzed document. Supply the source and index from
/// the same revision so that UTF-16 offsets refer to the indexed text.
public struct DocumentSemanticQueries {
    private let index: ToolingSemanticIndex
    private let map: SourceLineMap
    private let uri: String

    public init(index: ToolingSemanticIndex, source: String, uri: String) {
        self.index = index
        map = SourceLineMap(source)
        self.uri = uri
    }

    public func definition(at position: ToolingPosition) throws -> ToolingLocation? {
        guard let symbol = index.symbol(at: try offset(of: position)) else { return nil }
        return location(symbol.declarationRange)
    }

    public func hover(at position: ToolingPosition,
                      preferReferenceRange: Bool) throws -> ToolingHover? {
        let offset = try offset(of: position)
        guard let symbol = index.symbol(at: offset) else { return nil }
        var range = symbol.declarationRange
        if preferReferenceRange {
            // Symbol lookup includes the trailing caret boundary. Hover uses
            // the occurrence only while the caret is inside its half-open span.
            range = index.references(to: symbol.id).first {
                offset >= $0.location && offset < $0.upperBound
            } ?? range
        }
        return .init(contents: symbol.detail ?? "\(symbol.kind.rawValue) \(symbol.name)",
                     range: map.toolingRange(range))
    }

    public func references(at position: ToolingPosition,
                           includeDeclaration: Bool = true) throws -> [ToolingLocation] {
        guard let symbol = index.symbol(at: try offset(of: position)) else { return [] }
        return index.references(to: symbol.id, includeDeclaration: includeDeclaration).map(location)
    }

    private func offset(of position: ToolingPosition) throws -> Int {
        guard let offset = map.offset(of: position) else {
            throw LanguageToolingError.invalidPosition(position)
        }
        return offset
    }

    private func location(_ range: SourceRange) -> ToolingLocation {
        .init(uri: uri, range: map.toolingRange(range))
    }
}
