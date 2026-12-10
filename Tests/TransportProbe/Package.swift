// swift-tools-version: 6.1
import PackageDescription

// Test fixture only: no probe code or local dependency enters shipping targets.
let package = Package(name: "LSPTransportProbe", platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../.."),
        .package(url: "https://github.com/hakkabon/Incremental-Parsing.git", .upToNextMinor(from: "0.33.0"))],
    targets: [.executableTarget(name: "Probe", dependencies: [
        .product(name: "LanguageToolingLSP", package: "Language-Tooling"),
        .product(name: "LanguageTooling", package: "Language-Tooling"),
        .product(name: "IncrementalParsing", package: "Incremental-Parsing")])])
