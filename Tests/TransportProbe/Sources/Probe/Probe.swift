import Foundation
import LanguageTooling
import LanguageToolingLSP
import IncrementalParsing
import Darwin

@main struct Probe {
    static func main() async {
        let server = ProviderLanguageServer(provider: ProbeProvider(), name: "probe", features: .init(hover: true))
        exit(await LanguageServerStdio.run(process: { await server.process($0) }, terminationStatus: { await server.terminationStatus }))
    }
}
private struct ProbeProvider: LanguageToolingProvider {
    var descriptor: LanguageProviderDescriptor {
        .init(id: "probe", displayName: "Probe", fileExtensions: [], distribution: .hostDefined, capabilities: [])
    }
    func makeToolingSession() -> any LanguageToolingSession { ProbeSession() }
}
private actor ProbeSession: LanguageToolingSession {
    func analyze(_ snapshot: SourceSnapshot, change: SourceChange?) async throws -> LanguageProviderAnalysis {
        .init(languageID: "probe", revision: snapshot.revision)
    }
    func hover(at position: ToolingPosition) async throws -> ToolingHover? {
        // A stderr barrier makes the client cancel an actually running query,
        // rather than racing a fast response and accepting an accidental pass.
        FileHandle.standardError.write(Data("hover-started\n".utf8))
        try await Task.sleep(for: .seconds(30))
        return nil
    }
}
