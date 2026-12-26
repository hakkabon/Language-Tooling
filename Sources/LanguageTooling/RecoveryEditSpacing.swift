/// Adds spacing to a concrete repair spelling at caller-validated boundaries.
public enum RecoveryEditSpacing {
    public static func hasWordEdge(_ spelling: String) -> Bool {
        isWord(spelling.first) || isWord(spelling.last)
    }

    /// Grouped insertions can request padding even if the original neighbors
    /// are whitespace, since another repair may share the same offset.
    public static func padded(_ spelling: String, left: Character?, right: Character?,
                              padWordEdges: Bool = false) -> String {
        let leading = isWord(spelling.first) && (padWordEdges || isWord(left))
        let trailing = isWord(spelling.last) && (padWordEdges || isWord(right))
        return (leading ? " " : "") + spelling + (trailing ? " " : "")
    }

    private static func isWord(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }
}
