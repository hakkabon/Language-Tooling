import Foundation
import CoreFoundation
import IncrementalParsing
import LanguageTooling

/// Shared wire policy for editor-authored recovery edits. Insertion spelling
/// remains a language-kit decision; transport never guesses a terminal's text.
public enum LSPCodeActions {
    public static func supportsVersionedEdits(_ capabilities: [String: Any]) -> Bool {
        let workspace = capabilities["workspace"] as? [String: Any] ?? [:]
        let edits = workspace["workspaceEdit"] as? [String: Any] ?? [:]
        guard let flag = edits["documentChanges"] as? NSNumber else { return false }
        return CFGetTypeID(flag) == CFBooleanGetTypeID() && flag.boolValue
    }

    public static func supportsQuickFixes(_ capabilities: [String: Any]) -> Bool {
        let document = capabilities["textDocument"] as? [String: Any] ?? [:]
        let actions = document["codeAction"] as? [String: Any] ?? [:]
        let literals = actions["codeActionLiteralSupport"] as? [String: Any] ?? [:]
        let kinds = (literals["codeActionKind"] as? [String: Any])?["valueSet"] as? [String] ?? []
        return supportsVersionedEdits(capabilities)
            && kinds.contains { $0.isEmpty || $0 == "quickfix" || "quickfix".hasPrefix($0 + ".") }
    }

    /// Only fresh, diagnostic-linked repairs are offered. The client version in
    /// documentChanges lets the client reject a cached action after more typing.
    public static func quickFixes(uri: String, version: Int, source: String,
        diagnostics: [LanguageProviderDiagnostic], repairs: [LanguageProviderRecoveryEdit],
        requested: SourceRange, diagnosticSource: String,
        replacement: (LanguageProviderRecoveryAction) -> String?) -> [[String: Any]] {
        let map = SourceLineMap(source)
        return repairs.compactMap { fix in
            guard let id = fix.diagnosticID, let issue = diagnostics.first(where: { $0.id == id }),
                  issue.range.location <= requested.upperBound && requested.location <= issue.range.upperBound,
                  let text = replacement(fix.action),
                  fix.range.location >= 0, fix.range.upperBound <= source.utf16.count,
                  Range(NSRange(location: fix.range.location, length: fix.range.length), in: source) != nil else { return nil }
            let range = wire(map.toolingRange(fix.range))
            return ["title": text.isEmpty ? "Remove unexpected text" : "Insert or replace with ‘\(text)’",
                "kind": "quickfix", "diagnostics": [diagnostic(issue, source: source, name: diagnosticSource)],
                "edit": ["documentChanges": [["textDocument": ["uri": uri, "version": version],
                    "edits": [["range": range, "newText": text]]]]]]
        }
    }

    public static func diagnostic(_ item: LanguageProviderDiagnostic, source: String, name: String) -> [String: Any] {
        let severity: Int = switch item.severity { case .error: 1; case .warning: 2; case .information: 3 }
        return ["range": wire(SourceLineMap(source).toolingRange(item.range)), "severity": severity,
                "code": item.id, "source": name, "message": item.message]
    }
    private static func wire(_ range: ToolingRange) -> [String: Any] {
        ["start": ["line": range.start.line, "character": range.start.character],
         "end": ["line": range.end.line, "character": range.end.character]]
    }
}
