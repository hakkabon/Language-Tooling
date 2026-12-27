import Foundation

/// Builds and orders completion items after the language has selected candidates.
public enum OrdinaryCompletions {
    public static func keyword(_ spelling: String, detail: String) -> ToolingCompletionItem {
        .init(label: spelling, kind: .keyword, detail: detail, insertText: spelling)
    }

    public static func symbol(_ symbol: ToolingSymbol) -> ToolingCompletionItem {
        let kind: ToolingCompletionKind
        switch symbol.kind {
        case .constant: kind = .constant
        case .function: kind = .function
        case .type: kind = .type
        case .field: kind = .field
        case .module: kind = .module
        default: kind = .variable
        }
        return .init(label: symbol.name, kind: kind,
                     detail: symbol.detail ?? symbol.kind.rawValue, insertText: symbol.name)
    }

    /// Keep the first candidate for each kind and case-insensitive label.
    public static func finalize(_ items: [ToolingCompletionItem]) -> [ToolingCompletionItem] {
        items.toolingUniquedByID().sorted {
            $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }
    }
}
