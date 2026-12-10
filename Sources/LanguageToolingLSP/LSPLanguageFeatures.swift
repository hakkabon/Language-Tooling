import Foundation
import LanguageTooling

/// Explicit server opt-in: an unsupported provider default must never become
/// an advertised capability. Wire conversion is shared by project servers too.
public struct LSPLanguageFeatures: Sendable {
    public let completion: Bool
    public let hover: Bool
    public let semanticTokens: Bool
    public let completionTriggerCharacters: [String]
    public init(completion: Bool = false, hover: Bool = false, semanticTokens: Bool = false, completionTriggerCharacters: [String] = []) {
        precondition(completionTriggerCharacters.allSatisfy { $0.count == 1 })
        self.completionTriggerCharacters = completionTriggerCharacters
        self.completion = completion; self.hover = hover; self.semanticTokens = semanticTokens
    }
    // Map portable provider categories to standard LSP names. Constants are
    // readonly variables; clients need no custom "constant" or "field" theme.
    private static let tokenTypes = ["keyword", "number", "string", "comment", "operator", "variable", "function", "type", "property", "parameter", "namespace"]
    public var capabilities: [String: Any] {
        var result: [String: Any] = [:]
        if completion { result["completionProvider"] = ["resolveProvider": false, "triggerCharacters": completionTriggerCharacters] }
        if hover { result["hoverProvider"] = true }
        if semanticTokens {
            result["semanticTokensProvider"] = [
                "legend": ["tokenTypes": Self.tokenTypes, "tokenModifiers": ["declaration", "readonly"]],
                "full": true, "range": false]
        }
        return result
    }
    public func supports(_ method: String) -> Bool {
        switch method {
        case "textDocument/completion": completion
        case "textDocument/hover": hover
        case "textDocument/semanticTokens/full": semanticTokens
        default: false
        }
    }
    public static func completion(_ items: [ToolingCompletionItem], source: String) throws -> Data {
        let kinds: [ToolingCompletionKind: Int] = [.keyword: 14, .constant: 21, .variable: 6, .function: 3, .type: 7, .field: 5, .module: 9]
        let map = SourceLineMap(source), units = Array(source.utf16)
        let result = try items.map { item -> [String: Any] in
            var row: [String: Any] = ["label": item.label, "kind": kinds[item.kind]!, "detail": item.detail,
                                      "insertTextFormat": 1]
            if let range = item.replacementRange {
                try validate(range, map: map, units: units)
                row["textEdit"] = ["range": wire(range), "newText": item.insertText]
            } else { row["insertText"] = item.insertText }
            return row
        }
        return try data(["isIncomplete": false, "items": result])
    }
    public static func hover(_ hover: ToolingHover?, source: String) throws -> Data {
        guard let hover else { return Data("null".utf8) }
        try validate(hover.range, map: SourceLineMap(source), units: Array(source.utf16))
        // Provider strings are descriptions, not trusted Markdown or HTML.
        return try data(["contents": ["kind": "plaintext", "value": hover.contents], "range": wire(hover.range)])
    }
    public static func semanticTokens(_ tokens: ToolingSemanticTokensResult, source: String) throws -> Data {
        guard tokens.data.count.isMultiple(of: 5) else { throw LanguageToolingError.mismatchedAnalysis }
        let map = SourceLineMap(source), units = Array(source.utf16)
        var line = 0, character = 0, previousEnd = 0
        var wireData = tokens.data
        for i in stride(from: 0, to: tokens.data.count, by: 5) {
            let a = tokens.data[i], b = tokens.data[i + 1], length = tokens.data[i + 2]
            guard a >= 0, b >= 0, length > 0, a <= map.lineCount - line,
                  b <= map.utf16Length, length <= map.utf16Length,
                  tokens.data[i + 3] >= 0, tokens.data[i + 3] < ToolingSemanticTokenType.allCases.count,
                  (0...1).contains(tokens.data[i + 4]) else { throw LanguageToolingError.mismatchedAnalysis }
            line += a
            character = a == 0 ? character + b : b
            guard character <= map.utf16Length, length <= map.utf16Length - character else { throw LanguageToolingError.mismatchedAnalysis }
            let range = ToolingRange(start: .init(line: line, character: character), end: .init(line: line, character: character + length))
            try validate(range, map: map, units: units)
            guard let offsets = map.sourceRange(range), offsets.location >= previousEnd else { throw LanguageToolingError.mismatchedAnalysis }
            previousEnd = offsets.upperBound
            let category = ToolingSemanticTokenType.allCases[tokens.data[i + 3]]
            let name: String
            switch category {
            case .constant: name = "variable"; wireData[i + 4] |= 2
            case .field: name = "property"
            case .module: name = "namespace"
            default: name = category.rawValue
            }
            wireData[i + 3] = tokenTypes.firstIndex(of: name)!
        }
        return try data(["resultId": tokens.resultID, "data": wireData])
    }
    private static func validate(_ range: ToolingRange, map: SourceLineMap, units: [UInt16]) throws {
        guard let offsets = map.sourceRange(range) else { throw LanguageToolingError.mismatchedAnalysis }
        for offset in [offsets.location, offsets.upperBound] where offset > 0 && offset < units.count {
            if (0xD800...0xDBFF).contains(units[offset - 1]), (0xDC00...0xDFFF).contains(units[offset]) {
                throw LanguageToolingError.mismatchedAnalysis
            }
        }
    }
    private static func wire(_ range: ToolingRange) -> [String: Any] {
        ["start": ["line": range.start.line, "character": range.start.character],
         "end": ["line": range.end.line, "character": range.end.character]]
    }
    private static func data(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
