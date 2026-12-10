import Foundation
import IncrementalParsing

public extension SemanticTokenEncoder {
    /// Providers use absolute UTF-16 ranges; LSP's portable baseline is sorted,
    /// non-overlapping, single-line tokens. Preserve CRLF and surrogate widths
    /// when splitting a protected string/comment spanning multiple lines.
    static func encode(_ tokens: [LanguageProviderToken], source: String, resultID: String) -> ToolingSemanticTokensResult {
        let map = SourceLineMap(source), text = source as NSString
        let pieces = tokens.flatMap { token -> [ToolingSemanticToken] in
            let aliases: [String: ToolingSemanticTokenType] = [
                "code": .string, "identifier": .variable, "attributeName": .field,
                "tag": .type, "heading": .type, "listMarker": .operatorToken]
            guard token.range.upperBound <= text.length,
                  let type = ToolingSemanticTokenType(rawValue: token.classification) ?? aliases[token.classification] else { return [] }
            var result: [ToolingSemanticToken] = []
            var start = token.range.location
            while start < token.range.upperBound {
                var end = start
                while end < token.range.upperBound, text.character(at: end) != 10, text.character(at: end) != 13 { end += 1 }
                if end > start { result.append(.init(range: map.toolingRange(.init(start, end)), type: type,
                                                     isDeclaration: token.modifiers.contains("declaration"))) }
                start = end
                while start < token.range.upperBound, text.character(at: start) == 10 || text.character(at: start) == 13 { start += 1 }
            }
            return result
        }
        return encode(pieces, resultID: resultID)
    }
}
