// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DDReader",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "DDReader"),
        .executableTarget(name: "ColumnSamples", path: "Scripts/ColumnSamples"),
        .testTarget(name: "DDReaderTests", dependencies: ["DDReader", "ColumnSamples"])
    ]
)
