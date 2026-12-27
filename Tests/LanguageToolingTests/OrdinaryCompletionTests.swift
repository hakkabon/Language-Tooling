import LanguageTooling
import Testing

@Test func ordinaryCompletionsPreserveKindsDetailsAndFirstCandidate() {
    let parameter = OrdinaryCompletions.symbol(.init(
        id: .init("parameter"), name: "Value", kind: .parameter,
        declarationRange: .init(location: 0, length: 5), scopeID: .init("inner")))
    let shadowed = OrdinaryCompletions.symbol(.init(
        id: .init("outer-variable"), name: "value", kind: .variable,
        declarationRange: .init(location: 10, length: 5), scopeID: .init("outer"),
        detail: "outer variable"))
    let type = OrdinaryCompletions.symbol(.init(
        id: .init("record"), name: "anEntry", kind: .type,
        declarationRange: .init(location: 20, length: 7), scopeID: .init("outer"),
        detail: "record type"))
    let keyword = OrdinaryCompletions.keyword("VALUE", detail: "keyword")
    #expect(OrdinaryCompletions.finalize([keyword, parameter, shadowed, type]) == [
        .init(label: "anEntry", kind: .type, detail: "record type", insertText: "anEntry"),
        .init(label: "VALUE", kind: .keyword, detail: "keyword", insertText: "VALUE"),
        .init(label: "Value", kind: .variable, detail: "parameter", insertText: "Value"),
    ])
}
