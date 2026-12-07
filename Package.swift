// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Language-Tooling",
    platforms: [.macOS(.v13), .iOS(.v14)],
    products: [
        .library(name: "LanguageTooling", targets: ["LanguageTooling"]),
        .library(name: "LanguageToolingLSP", targets: ["LanguageToolingLSP"]),
        .library(
            name: "LanguageToolingFormatting",
            targets: ["LanguageToolingFormatting"]),
        .library(
            name: "LanguageToolingTesting",
            targets: ["LanguageToolingTesting"]),
        .library(
            name: "LanguageExperimentProtocol",
            targets: ["LanguageExperimentProtocol"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hakkabon/Incremental-Parsing.git", .upToNextMinor(from: "0.33.0")),
    ],
    targets: [
        .target(name: "LanguageToolingLSP", dependencies: ["LanguageTooling",
            .product(name: "IncrementalParsing", package: "Incremental-Parsing")]),
        .testTarget(name: "LanguageToolingLSPTests", dependencies: ["LanguageToolingLSP", "LanguageTooling",
            .product(name: "IncrementalParsing", package: "Incremental-Parsing")]),
        .target(
            name: "LanguageTooling",
            dependencies: [
                .product(
                    name: "IncrementalParsing",
                    package: "Incremental-Parsing"),
            ]),
        .target(
            name: "LanguageToolingFormatting",
            dependencies: ["LanguageTooling"]),
        .target(
            name: "LanguageToolingTesting",
            dependencies: ["LanguageTooling"]),
        .target(name: "LanguageExperimentProtocol"),
        .testTarget(
            name: "LanguageToolingTests",
            dependencies: [
                "LanguageTooling",
                "LanguageToolingFormatting",
                "LanguageToolingTesting",
                .product(
                    name: "IncrementalParsing",
                    package: "Incremental-Parsing"),
            ]),
        .testTarget(
            name: "LanguageExperimentProtocolTests",
            dependencies: ["LanguageExperimentProtocol"]),
    ])
